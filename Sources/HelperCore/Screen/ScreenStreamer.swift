import Foundation
import AppKit
import ScreenCaptureKit
import VideoToolbox
import CoreMedia
import RemoteCore

/// Live H.264 stream of one display. Frames the phone can't keep up with are skipped before encoding
/// (never mid-stream), and the next frame sent is forced to be a keyframe, so the phone never sees a broken frame.
public final class ScreenStreamer: NSObject, ScreenService, SCStreamOutput, @unchecked Sendable {
    private let lock = NSLock()
    private var stream: SCStream?
    private var session: VTCompressionSession?
    private var flow = VideoFlowControl()
    private var seq: UInt32 = 0
    private var forceKey = true
    private var bitrate = 6_000_000
    private var size = CGSize.zero
    private var lastFormat: [Data] = []
    private var current: DisplayInfo?
    private var outbox: AsyncStream<Outgoing>.Continuation?
    private let queue = DispatchQueue(label: "screen.capture")
    /// Bumped by every stop; a start that was overtaken by a stop cleans itself up.
    private var generation = 0

    enum Outgoing { case frame(Frame), message(ServerMessage) }

    public override init() {}

    public func displays() async -> [DisplayInfo] { Self.currentDisplays() }

    static func currentDisplays() -> [DisplayInfo] {
        NSScreen.screens.compactMap { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return nil }
            return DisplayInfo(id: id, name: screen.localizedName, frame: CGDisplayBounds(id),
                               scale: Double(screen.backingScaleFactor), isMain: CGDisplayIsMain(id) != 0)
        }
    }

    public var isViewing: Bool { lock.withLock { stream != nil } }
    public var viewedDisplay: DisplayInfo? { lock.withLock { stream != nil ? current : nil } }

    public func start(displayId: UInt32?, maxWidth: Int, send: @escaping @Sendable (Frame) async -> Void,
                      format: @escaping @Sendable (ServerMessage) async -> Void) async throws {
        await stop()
        let gen = lock.withLock { generation }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let wanted = displayId ?? CGMainDisplayID()
        guard let display = content.displays.first(where: { $0.displayID == wanted }) ?? content.displays.first else {
            throw CocoaError(.featureUnsupported)
        }
        let info = Self.currentDisplays().first { $0.id == display.displayID }
            ?? DisplayInfo(id: display.displayID, name: "Display", frame: CGDisplayBounds(display.displayID), scale: 1, isMain: false)
        let target = StreamGeometry.size(display: CGSize(width: display.width, height: display.height) , maxWidth: maxWidth)

        // One ordered pipeline to the phone.
        let (pipe, cont) = AsyncStream.makeStream(of: Outgoing.self, bufferingPolicy: .bufferingNewest(16))
        Task {
            for await o in pipe {
                switch o {
                case .frame(let f): await send(f)
                case .message(let m): await format(m)
                }
            }
        }

        var vt: VTCompressionSession?
        let status = VTCompressionSessionCreate(allocator: nil, width: Int32(target.width), height: Int32(target.height),
                                                codecType: kCMVideoCodecType_H264, encoderSpecification: nil, imageBufferAttributes: nil,
                                                compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &vt)
        guard status == noErr, let vt else { cont.finish(); throw CocoaError(.featureUnsupported) }
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_Main_AutoLevel)
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: 2 as CFNumber)
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: 30 as CFNumber)
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_AverageBitRate, value: 6_000_000 as CFNumber)
        VTCompressionSessionPrepareToEncodeFrames(vt)

        let config = SCStreamConfiguration()
        config.width = Int(target.width); config.height = Int(target.height)
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.showsCursor = true
        config.queueDepth = 4
        let s = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: config, delegate: nil)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        let installed = lock.withLock { () -> Bool in
            guard generation == gen else { return false }
            stream = s; session = vt; flow = VideoFlowControl(); seq = 0; forceKey = true; bitrate = 6_000_000
            size = target; lastFormat = []; current = info; outbox = cont
            return true
        }
        guard installed else { VTCompressionSessionInvalidate(vt); cont.finish(); throw CancellationError() }
        do { try await s.startCapture() } catch { await stop(); throw error }
        if lock.withLock({ generation != gen }) { try? await s.stopCapture(); throw CancellationError() }
    }

    public func stop() async {
        let (s, vt, out) = lock.withLock { () -> (SCStream?, VTCompressionSession?, AsyncStream<Outgoing>.Continuation?) in
            generation += 1
            let r = (stream, session, outbox); stream = nil; session = nil; outbox = nil; current = nil; return r
        }
        try? await s?.stopCapture()
        if let vt { VTCompressionSessionInvalidate(vt) }
        out?.finish()
    }

    public func ack(_ seq: UInt32) async { lock.withLock { flow.didAck(seq: seq) } }

    // MARK: Capture → encode

    public func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid, let pixels = sample.imageBuffer,
              lock.withLock({ self.stream === stream }) else { return }   // ignore a stream that was stopped
        // ScreenCaptureKit also delivers "idle" buffers; only complete frames carry new content.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let raw = attachments.first?[.status] as? Int, raw != SCFrameStatus.complete.rawValue { return }
        let (vt, keyNow, lower, raise): (VTCompressionSession?, Bool, Bool, Bool) = lock.withLock {
            guard session != nil else { return (nil, false, false, false) }
            let now = Date()
            if !flow.canSend(now: now) { forceKey = true; return (nil, false, flow.shouldLowerQuality(now: now), false) }
            let k = forceKey; forceKey = false
            let up = bitrate < Self.maxBitrate && flow.shouldRaiseQuality(now: now)
            if up { flow.didRaiseQuality(now: now) }
            return (session, k, false, up)
        }
        if lower { lowerBitrate() }
        if raise { raiseBitrate() }
        guard let vt else { return }
        let pts = sample.presentationTimeStamp
        let props: CFDictionary? = keyNow ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        VTCompressionSessionEncodeFrame(vt, imageBuffer: pixels, presentationTimeStamp: pts, duration: .invalid,
                                        frameProperties: props, infoFlagsOut: nil) { [weak self] status, _, encoded in
            guard status == noErr, let encoded, let self else { return }
            self.deliver(encoded)
        }
    }

    static let maxBitrate = 6_000_000

    private func raiseBitrate() {
        lock.withLock {
            bitrate = min(Self.maxBitrate, bitrate * 3 / 2)
            if let session { VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: bitrate as CFNumber) }
        }
    }

    private func lowerBitrate() {
        lock.withLock {
            bitrate = max(500_000, bitrate / 2)
            if let session { VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: bitrate as CFNumber) }
        }
    }

    private func deliver(_ sample: CMSampleBuffer) {
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
        let isKey = !(attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
        guard let block = sample.dataBuffer, let data = try? block.dataBytes() else { return }
        var paramSets: [Data] = []
        if isKey, let desc = sample.formatDescription {
            var count = 0
            CMVideoFormatDescriptionGetH264ParameterSetAtIndex(desc, parameterSetIndex: 0, parameterSetPointerOut: nil,
                                                               parameterSetSizeOut: nil, parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
            for i in 0..<count {
                var ptr: UnsafePointer<UInt8>?, len = 0
                if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(desc, parameterSetIndex: i, parameterSetPointerOut: &ptr,
                                                                      parameterSetSizeOut: &len, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr,
                   let ptr { paramSets.append(Data(bytes: ptr, count: len)) }
            }
        }
        let pts = UInt64(max(0, sample.presentationTimeStamp.seconds) * 1_000_000)
        lock.withLock {
            guard let out = outbox else { return }
            if !paramSets.isEmpty, paramSets != lastFormat {
                lastFormat = paramSets
                out.yield(.message(.videoFormat(width: Int(size.width), height: Int(size.height), parameterSets: paramSets)))
            }
            seq &+= 1
            flow.didSend(seq: seq)
            out.yield(.frame(.video(VideoFrame(seq: seq, isKeyframe: isKey, ptsMicros: pts, data: data))))
        }
    }
}
