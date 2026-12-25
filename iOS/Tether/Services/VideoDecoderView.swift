import SwiftUI
import AVFoundation
import CoreMedia
import RemoteCore
import RemoteClient

/// Plays the Mac's H.264 stream with hardware decoding and acknowledges every frame (the Mac's flow control).
@MainActor @Observable
final class VideoPlayer {
    let layer = AVSampleBufferDisplayLayer()
    private(set) var hasPicture = false
    private(set) var videoSize = CGSize(width: 16, height: 10)
    private var format: CMVideoFormatDescription?
    private var receiver = VideoReceiver()
    private var task: Task<Void, Never>?

    init() { layer.videoGravity = .resizeAspect }

    func start(session: ClientSession) {
        task?.cancel()
        receiver.reset()
        let stream = session.makeVideoStream()
        task = Task { [weak self] in
            for await frame in stream {
                guard let self, !Task.isCancelled else { return }
                switch frame {
                case .json(let d):
                    if case .videoFormat(let w, let h, let sets) = try? WireCodec.decode(ServerMessage.self, from: d) {
                        self.setFormat(sets, size: CGSize(width: w, height: h))
                        self.receiver.reset()   // a new stream (e.g. after a reconnect) starts over at a keyframe
                    }
                case .video(let v):
                    let (deliver, ack) = self.receiver.accept(v)
                    await session.send(.videoAck(seq: ack))
                    if deliver { self.enqueue(v) }
                }
            }
        }
    }

    func stop() { task?.cancel(); task = nil; layer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil); hasPicture = false }

    private func setFormat(_ sets: [Data], size: CGSize) {
        guard sets.count >= 2 else { return }
        var desc: CMFormatDescription?
        let status = sets[0].withUnsafeBytes { sps in
            sets[1].withUnsafeBytes { pps in
                let pointers = [sps.baseAddress!.assumingMemoryBound(to: UInt8.self), pps.baseAddress!.assumingMemoryBound(to: UInt8.self)]
                let sizes = [sets[0].count, sets[1].count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: 2, parameterSetPointers: pointers,
                                                                           parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &desc)
            }
        }
        if status == noErr { format = desc; videoSize = size }
    }

    private func enqueue(_ v: VideoFrame) {
        guard let format else { return }
        var block: CMBlockBuffer?
        let length = v.data.count
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: length, blockAllocator: nil, customBlockSource: nil,
                                                 offsetToData: 0, dataLength: length, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block) == noErr,
              let block else { return }
        v.data.withUnsafeBytes { _ = CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: length) }
        var sample: CMSampleBuffer?
        var sizeArray = [length]
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMTime(value: CMTimeValue(v.ptsMicros), timescale: 1_000_000), decodeTimeStamp: .invalid)
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 1,
                                        sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &sizeArray, sampleBufferOut: &sample) == noErr,
              let sample else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] {
            attachments.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        let renderer = layer.sampleBufferRenderer
        if renderer.status == .failed { renderer.flush() }
        renderer.enqueue(sample)
        hasPicture = true
    }
}

struct VideoLayerView: UIViewRepresentable {
    let player: VideoPlayer

    func makeUIView(context: Context) -> LayerHost { LayerHost(layer: player.layer) }
    func updateUIView(_ view: LayerHost, context: Context) {}

    final class LayerHost: UIView {
        let videoLayer: AVSampleBufferDisplayLayer
        init(layer: AVSampleBufferDisplayLayer) {
            videoLayer = layer
            super.init(frame: .zero)
            self.layer.addSublayer(layer)
            backgroundColor = .black
        }
        required init?(coder: NSCoder) { fatalError() }
        override func layoutSubviews() { super.layoutSubviews(); videoLayer.frame = bounds }
    }
}
