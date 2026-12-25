import Foundation
import CoreGraphics
import Testing
@testable import RemoteCore

private func roundTrip<T: Codable & Equatable>(_ value: T) throws {
    let data = try WireCodec.encode(value)
    let back = try WireCodec.decode(T.self, from: data)
    #expect(back == value)
}

@Test func roundTripsEveryClientMessage() throws {
    let id = UUID()
    let all: [ClientMessage] = [
        .ask(id: id, text: "open spotify", backend: .mac, folder: nil),
        .ask(id: id, text: "open notes", backend: .mac, folder: nil, spoken: true),
        .ask(id: id, text: "fix it", backend: .claudeCode, folder: "/tmp/x"),
        .cancel(id: id),
        .answer(id: id, questionId: "q1", value: "y"),
        .resume(id: id, afterSeq: 4),
        .pairRequest(deviceName: "Phone", code: "abc"),
        .screenStart(displayId: 2, maxWidth: 1600),
        .screenStart(displayId: nil, maxWidth: 1200),
        .screenStop,
        .videoAck(seq: 9),
        .control(enabled: true),
        .input(.moveTo(x: 0.5, y: 0.25)),
        .input(.moveBy(dx: 3, dy: -2)),
        .input(.button(.left, down: true)),
        .input(.click(.right, count: 2)),
        .input(.scroll(dx: 0, dy: -10)),
        .input(.key(code: 36, modifiers: [.command, .shift], down: true)),
        .input(.text("héllo 👋")),
        .ping,
    ]
    for m in all { try roundTrip(m) }
}

@Test func roundTripsEveryServerMessage() throws {
    let id = UUID()
    let displays = [
        DisplayInfo(id: 1, name: "Built-in", frame: CGRect(x: 0, y: 0, width: 1800, height: 1169), scale: 2, isMain: true),
        DisplayInfo(id: 2, name: "External", frame: CGRect(x: -1920, y: -603, width: 1920, height: 1080), scale: 1, isMain: false),
    ]
    let status = HelperStatus(macName: "Mac", macReady: true,
                              availableBackends: [.mac, .codex], folders: ["/tmp"], busyRequestId: id,
                              displays: displays, viewing: false, controlling: false)
    let all: [ServerMessage] = [
        .step(id: id, seq: 1, text: "Opening"),
        .partial(id: id, seq: 2, text: "par"),
        .answer(id: id, seq: 3, text: "Done", status: .done),
        .question(id: id, seq: 4, questionId: "q", kind: .confirm, text: "Allow?", detail: "rm x", options: []),
        .question(id: id, seq: 5, questionId: "p", kind: .pick, text: "Which?", detail: nil, options: ["a", "b"]),
        .questionClosed(id: id, seq: 6, questionId: "q", outcome: "Allowed"),
        .screenshot(id: id, seq: 7, jpeg: Data([1, 2, 3])),
        .status(status),
        .pairResult(accepted: true, macName: "Mac"),
        .videoFormat(width: 1920, height: 1080, parameterSets: [Data([0x67]), Data([0x68])]),
        .error(message: "Busy"),
        .pong,
    ]
    for m in all { try roundTrip(m) }
}

@Test func videoFrameRoundTrips() throws {
    let frame = Frame.video(VideoFrame(seq: 7, isKeyframe: true, ptsMicros: 123_456, data: Data([0, 0, 0, 1, 0x65])))
    #expect(try Frame.decode(frame.encode()) == frame)
    let json = Frame.json(Data("{}".utf8))
    #expect(try Frame.decode(json.encode()) == json)
    #expect(throws: (any Error).self) { try Frame.decode(Data([9])) }
    #expect(throws: (any Error).self) { try Frame.decode(Data()) }
    #expect(throws: (any Error).self) { try Frame.decode(Data([1, 0, 0])) }
}

@Test func answerKeepsLineBreaksAndEmoji() throws {
    let text = "Done ✅\n```\nls\n```"
    let m = ServerMessage.answer(id: UUID(), seq: 1, text: text, status: .done)
    let back = try WireCodec.decode(ServerMessage.self, from: WireCodec.encode(m))
    guard case .answer(_, _, let t, _) = back else { Issue.record("wrong case"); return }
    #expect(t == text)
}
