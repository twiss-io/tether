import Foundation
import RemoteCore

/// Listens on a Unix socket (owner-only) for `remote-hook` approval questions.
public actor HookServer {
    public nonisolated let socketURL: URL
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?
    private var handler: (@Sendable (HookQuestion) async -> HookAnswer)?

    public init(socketURL: URL) { self.socketURL = socketURL }

    public var isListening: Bool { fd >= 0 }

    public func setHandler(_ h: @escaping @Sendable (HookQuestion) async -> Bool) { handler = { HookAnswer(allow: await h($0)) } }
    public func setAnswerer(_ h: @escaping @Sendable (HookQuestion) async -> HookAnswer) { handler = h }

    public func start() throws {
        unlink(socketURL.path)
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0 else { throw POSIXError(.EMFILE) }
        let old = umask(0o077)
        let ok = UnixSocket.bind(s, path: socketURL.path)
        umask(old)
        guard ok, listen(s, 16) == 0 else { close(s); throw POSIXError(.EADDRINUSE) }
        chmod(socketURL.path, 0o600)
        fd = s
        // A read source owns the listening socket and closes it only after it is cancelled, so a stopped
        // server can never accept on a descriptor number that has since been reused.
        let src = DispatchSource.makeReadSource(fileDescriptor: s, queue: Self.io)
        src.setEventHandler { [weak self] in
            let c = accept(s, nil, nil)
            guard c >= 0 else { return }
            var noSigPipe: Int32 = 1
            setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            guard UnixSocket.peerIsSameUser(c), let self else { close(c); return }
            Task { await self.serve(c) }
        }
        src.setCancelHandler { close(s) }
        source = src
        src.resume()
    }

    /// Blocking socket reads run on their own queue, never on Swift's shared task threads.
    private static let io = DispatchQueue(label: "hook.io", attributes: .concurrent)

    private func serve(_ c: Int32) async {
        let h = handler
        let line = await withCheckedContinuation { (k: CheckedContinuation<Data?, Never>) in
            Self.io.async { k.resume(returning: UnixSocket.readLine(c)) }
        }
        var answer = HookAnswer(allow: false)
        if let line, let q = try? JSONDecoder().decode(HookQuestion.self, from: line), let h { answer = await h(q) }
        if var reply = try? JSONEncoder().encode(answer) {
            reply.append(10)
            _ = UnixSocket.writeAll(c, reply)
        }
        close(c)
    }

    public func stop() {
        source?.cancel(); source = nil   // the cancel handler closes the socket
        fd = -1
        unlink(socketURL.path)
    }
}

