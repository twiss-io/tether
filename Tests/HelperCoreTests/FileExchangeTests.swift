import Foundation
import Testing
import RemoteCore
@testable import HelperCore

private func rejected(_ response: ExchangeResult) -> Bool {
    if case .failure = response { return true }
    return false
}

@Test func fileExchangeBoundaries() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let phone = Data(UUID().uuidString.utf8)
    defer { SharedAccess.clear(phone) }
    var service = FileExchange()
    let session = UUID(), token = UUID()
    func call(_ r: Exchange) -> ExchangeResult { service.handle(r, phone: phone, session: session, token: token) }
    #expect(rejected(call(.list([]))))
    var grant = SharedAccess()
    try grant.select(root)
    grant.save(phone)
    let bytes = Data([42, 43])
    let send = Exchange.upload(["doc"], offset: 0, total: 2, data: bytes)
    #expect(rejected(call(send)))
    grant.uploads = true; grant.save(phone)
    try fm.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: root.deletingLastPathComponent())
    for name in ["link", "..", ".hidden", "/tmp", "a/b", "bad\0name"] {
        #expect(rejected(call(.list([name]))))
        #expect(rejected(call(.upload([name,"out"], offset: 0, total: 2, data: bytes))))
    }
    #expect(call(send) == .received(2))
    #expect(rejected(call(send)))
    #expect(call(.download(["doc"], offset: 0)) == .part(bytes, total: 2))
    #expect(call(.list([])) == .entries(root.lastPathComponent, [.init("doc", folder: false, bytes: 2)], writable: true, truncated: false))
    let wire = ClientMessage.exchange(token, send)
    #expect(try WireCodec.decode(ClientMessage.self, from: WireCodec.encode(wire)) == wire)
}

@Test func fileExchangeChunks() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let phone = Data(UUID().uuidString.utf8)
    defer { SharedAccess.clear(phone) }
    var grant = SharedAccess()
    try grant.select(root)
    grant.uploads = true; grant.save(phone)
    var service = FileExchange()
    let session = UUID(), token = UUID(), size = Exchange.chunk
    let bytes = Data(repeating: 9, count: size)
    let first = Exchange.upload(["large"], offset: 0, total: size+1, data: bytes)
    let last = Exchange.upload(["large"], offset: size, total: size+1, data: Data([0]))
    func call(_ r: Exchange) -> ExchangeResult { service.handle(r, phone: phone, session: session, token: token) }
    #expect(call(first) == .received(size))
    #expect(!fm.fileExists(atPath: root.appendingPathComponent("large").path))
    #expect(rejected(service.handle(last, phone: phone, session: UUID(), token: token)))
    #expect(call(first) == .received(size))
    #expect(call(last) == .received(size+1))
    #expect(call(.download(["large"], offset: 0)) == .part(bytes, total: size+1))
    #expect(call(.download(["large"], offset: size)) == .part(Data([0]), total: size+1))
    #expect(call(first) == .received(size))
    SharedAccess.clear(phone)
    #expect(rejected(call(last)))
}
