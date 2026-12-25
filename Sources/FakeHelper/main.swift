import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import VideoToolbox
import CoreMedia
import RemoteCore
import HelperCore

// A scripted Mac helper for the iPhone app's UI tests. Listens on 127.0.0.1:47801, approves every pairing,
// and writes a fresh pairing link to /tmp/tether-uitest.url after each one.

final class FakeAgent: AgentBackend, @unchecked Sendable {
    let kind: Backend
    private let lock = NSLock()
    private var answers: [String: CheckedContinuation<String, Never>] = [:]
    private var stopped: Set<UUID> = []
    init(kind: Backend) { self.kind = kind }
    func isAvailable() async -> Bool { true }
    func run(_ r: AgentRequest) -> AsyncThrowingStream<AgentEvent, Error> {
        AsyncThrowingStream { c in
            Task {
                let text = r.text.lowercased()
                if text.contains("long job") {
                    c.yield(.step("Reading the project"))
                    let end = Date().addingTimeInterval(30)
                    while Date() < end, !self.lock.withLock({ self.stopped.contains(r.id) }) { try? await Task.sleep(for: .milliseconds(100)) }
                    c.yield(self.lock.withLock { self.stopped.contains(r.id) } ? .finished(text: "Cancelled", status: .cancelled) : .finished(text: "Long job done.", status: .done)); c.finish(); return
                }
                if text.contains("left") && text.contains("notes") {
                    DemoDesk.current = "split"
                    for st in ["Found Safari and Notes", "Arranging two windows"] { c.yield(.step(st)); try? await Task.sleep(for: .milliseconds(250)) }
                    c.yield(.finished(text: "Safari is on the left, Notes is on the right.", status: .done)); c.finish(); return
                }
                if text.contains("tests") {
                    DemoDesk.current = "code"
                    c.yield(.step("Read: checkout.ts")); c.yield(.step("Edit: checkout.ts"))
                    let q = UUID().uuidString
                    let v = await withCheckedContinuation { a in
                        self.lock.withLock { self.answers[q] = a }
                        c.yield(.question(id: q, kind: .confirm, text: "Run this command?", detail: "npm test", options: []))
                    }
                    c.yield(.questionClosed(id: q, outcome: v == "y" ? "Allowed" : "Denied"))
                    c.yield(.step("Bash: npm test"))
                    c.yield(.finished(text: "Fixed. The discount was applied after tax instead of before. All 42 tests pass now.", status: .done)); c.finish(); return
                }
                c.yield(.step(self.kind == .mac ? "Opening Spotify" : "Read: README.md"))
                try? await Task.sleep(for: .milliseconds(300))
                if text.contains("trash") {
                    let q = UUID().uuidString
                    Task {   // like the real agents: no answer in 15 s means no
                        try? await Task.sleep(for: .seconds(15))
                        await self.answer(id: r.id, questionId: q, value: "timeout")
                    }
                    let v = await withCheckedContinuation { a in
                        self.lock.withLock { self.answers[q] = a }
                        let detail = text.contains("long") ? (1...12).map { "rm ~/Desktop/old-notes-\($0).txt" }.joined(separator: "\n") : "mv ~/Desktop/notes.txt ~/.Trash"
                        c.yield(.question(id: q, kind: .confirm, text: "Move notes.txt to the Trash?", detail: detail, options: []))
                    }
                    c.yield(.questionClosed(id: q, outcome: v == "y" ? "Allowed" : v == "timeout" ? "No answer in time" : "Denied"))
                    c.yield(v == "y" ? .finished(text: "Moved notes.txt to the Trash.", status: .done) : .finished(text: "The user said no.", status: .cancelled))
                } else if text.contains("code") {
                    c.yield(.finished(text: "Edit __init__.py like this:\n```\nprint('hi')\n```\nThat's **all**.", status: .done))
                } else {
                    c.yield(.finished(text: self.kind == .mac ? "Done. Spotify is playing." : "This repo is a demo project.", status: .done))
                }
                c.finish()
            }
        }
    }
    func answer(id: UUID, questionId: String, value: String) async { lock.withLock { answers.removeValue(forKey: questionId) }?.resume(returning: value) }
    func cancel(id: UUID) async { lock.withLock { _ = stopped.insert(id) } }
}

/// Sample desktop pictures (demo/*.jpg), so screenshots and the live view look like a real Mac.
enum DemoDesk {
    nonisolated(unsafe) static var current = "split"
    static func jpeg() throws -> Data { try Data(contentsOf: URL(fileURLWithPath: "demo/\(current).jpg")) }
}

struct FakeShots: Screenshotting {
    func captureMainDisplayJPEG(width: Int, quality: Double) async throws -> Data { try DemoDesk.jpeg() }
}

/// Streams the sample desktop as real H.264, so the phone's decoder is exercised too.
actor FakeScreen: ScreenService {
    private var task: Task<Void, Never>?
    let display = DisplayInfo(id: 1, name: "Built-in Display", frame: CGRect(x: 0, y: 0, width: 1600, height: 1000), scale: 2, isMain: true)
    func displays() async -> [DisplayInfo] { [display] }
    func stop() async { task?.cancel(); task = nil }
    func ack(_ seq: UInt32) async {}
    var isViewing: Bool { task != nil }
    var viewedDisplay: DisplayInfo? { task != nil ? display : nil }

    func start(displayId: UInt32?, maxWidth: Int, send: @escaping @Sendable (Frame) async -> Void, format: @escaping @Sendable (ServerMessage) async -> Void) async throws {
        await stop()
        guard let (sets, data) = try await Self.encode() else { throw CocoaError(.featureUnsupported) }
        task = Task {
            await format(.videoFormat(width: 1600, height: 1000, parameterSets: sets))
            var seq: UInt32 = 0
            while !Task.isCancelled {
                seq += 1
                await send(.video(VideoFrame(seq: seq, isKeyframe: true, ptsMicros: UInt64(seq) * 500_000, data: data)))
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    static func encode() async throws -> ([Data], Data)? {
        guard let src = CGImageSourceCreateWithData(try DemoDesk.jpeg() as CFData, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, 1600, 1000, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
        guard let pb else { return nil }
        CVPixelBufferLockBaseAddress(pb, [])
        CGContext(data: CVPixelBufferGetBaseAddress(pb), width: 1600, height: 1000, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)?
            .draw(img, in: CGRect(x: 0, y: 0, width: 1600, height: 1000))
        CVPixelBufferUnlockBaseAddress(pb, [])
        var vt: VTCompressionSession?
        VTCompressionSessionCreate(allocator: nil, width: 1600, height: 1000, codecType: kCMVideoCodecType_H264, encoderSpecification: nil, imageBufferAttributes: nil,
                                   compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &vt)
        guard let vt else { return nil }
        VTSessionSetProperty(vt, key: kVTCompressionPropertyKey_AverageBitRate, value: 20_000_000 as CFNumber)
        final class Out: @unchecked Sendable { var v: ([Data], Data)? }
        let out = Out()
        VTCompressionSessionEncodeFrame(vt, imageBuffer: pb, presentationTimeStamp: CMTime(value: 1, timescale: 30), duration: .invalid, frameProperties: nil, infoFlagsOut: nil) { _, _, sb in
            guard let sb, let d = try? sb.dataBuffer?.dataBytes(), let desc = sb.formatDescription else { return }
            var sets: [Data] = []
            for i in 0..<2 {
                var p: UnsafePointer<UInt8>?, n = 0
                if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(desc, parameterSetIndex: i, parameterSetPointerOut: &p, parameterSetSizeOut: &n,
                                                                      parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let p { sets.append(Data(bytes: p, count: n)) }
            }
            out.v = (sets, d)
        }
        VTCompressionSessionCompleteFrames(vt, untilPresentationTimeStamp: .invalid)
        return out.v
    }
}

actor PrintingInjector: InputInjecting {
    func inject(_ e: InputEvent, display: DisplayInfo) async { print("input: \(e)") }
    func releaseAll() async { print("input: release all") }
}

setvbuf(stdout, nil, _IONBF, 0)
let urlFile = URL(fileURLWithPath: "/tmp/tether-uitest.url")
let support = FileManager.default.temporaryDirectory.appendingPathComponent("fakehelper-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
let project = support.appendingPathComponent("demo-project")
try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
let identity = IdentityKey.generate()
let devices = PairedDeviceStore(url: support.appendingPathComponent("devices.json"))
let folders = FolderAllowlist(url: support.appendingPathComponent("folders.json"))
try folders.add(project.path)
let backends: [Backend: any AgentBackend] = [.mac: FakeAgent(kind: .mac), .claudeCode: FakeAgent(kind: .claudeCode), .codex: FakeAgent(kind: .codex)]
let usage = UsageLog(url: support.appendingPathComponent("usage.json"))
let memory = MemoryStore(url: support.appendingPathComponent("memory.json"))
memory.clear()
/// A phone sees only what it asked to remember, so each newly paired phone gets two.
func seedMemories() {
    for d in devices.all() where !memory.facts.contains(where: { $0.owner == d.publicKey }) {
        memory.add("My sister is called Mei", owner: d.publicKey)
        memory.add("I like my coffee with oat milk", owner: d.publicKey)
    }
}
seedMemories()
let coordinator = RequestCoordinator(backends: backends, screenshots: FakeShots(), folders: folders, usage: usage)

let screen = FakeScreen()
final class Pick: @unchecked Sendable { var value = Brain.claude }
let brain = Pick()
let port: UInt16 = 47801
final class Holder: @unchecked Sendable { var items: [AnyObject] = [] }
let keepAlive = Holder()   // the server must outlive the setup task

@MainActor func writePairingLink(_ pairing: PairingController) {
    let p = pairing.open(macName: "MacBook Pro", host: "127.0.0.1", port: port, macKey: identity.publicKeyData)
    try? p.url.absoluteString.write(to: urlFile, atomically: true, encoding: .utf8)
    print("pair: \(p.url.absoluteString)")
}

Task { @MainActor in
    var pairingRef: PairingController?
    let pairing = PairingController(store: devices) { name in
        print("paired: \(name)")
        Task { @MainActor in try? await Task.sleep(for: .milliseconds(200)); seedMemories(); if let p = pairingRef { writePairingLink(p) } }
        return true
    }
    pairingRef = pairing
    let server = HelperServer(identity: identity, macName: "MacBook Pro", coordinator: coordinator, devices: devices, pairing: pairing,
                              screen: screen, injector: PrintingInjector(),
                              statusProvider: {
                                  HelperStatus(macName: "MacBook Pro", macReady: true,
                                               availableBackends: [.mac, .claudeCode, .codex], folders: folders.paths, busyRequestId: nil,
                                               displays: await screen.displays(), viewing: false, controlling: false, brain: brain.value, brains: [.claude, .chatgpt, .other], otherName: "qwen3:8b")
                              }, usage: usage, setBrain: { brain.value = $0 }, memory: memory)
    keepAlive.items = [server, pairing]
    do {
        _ = try await server.start(port: port, advertise: false)
        writePairingLink(pairing)
        print("FakeHelper listening on 127.0.0.1:\(port)")
    } catch {
        print("FakeHelper failed: \(error)"); exit(1)
    }
}
dispatchMain()
