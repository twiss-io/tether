import Foundation
import RemoteCore

/// Tether for Chrome, connected through `tether-chrome` over a socket only this user can reach.
public actor ChromeBridge {
    public nonisolated let socketURL: URL
    private var source: DispatchSourceRead?
    private var client: Int32 = -1
    private var generation = 0
    private var waiting: [Int: CheckedContinuation<String?, Never>] = [:]
    private var next = 1
    private static let io = DispatchQueue(label: "chrome.io", attributes: .concurrent)

    public init(socketURL: URL = ChromeLink.socketURL) { self.socketURL = socketURL }

    public var isConnected: Bool { client >= 0 }

    public func start() throws {
        unlink(socketURL.path)
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0 else { throw POSIXError(.EMFILE) }
        let old = umask(0o077)
        let ok = UnixSocket.bind(s, path: socketURL.path)
        umask(old)
        guard ok, listen(s, 4) == 0 else { close(s); throw POSIXError(.EADDRINUSE) }
        chmod(socketURL.path, 0o600)
        let src = DispatchSource.makeReadSource(fileDescriptor: s, queue: Self.io)
        src.setEventHandler { [weak self] in
            let c = accept(s, nil, nil)
            guard c >= 0 else { return }
            var on: Int32 = 1
            setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            guard UnixSocket.peerIsSameUser(c), let self else { close(c); return }
            Task { await self.adopt(c) }
        }
        src.setCancelHandler { close(s) }
        source = src
        src.resume()
    }

    public func stop() {
        source?.cancel(); source = nil
        drop()
        unlink(socketURL.path)
    }

    /// The newest connection is the one in use (Chrome was restarted, say).
    private func adopt(_ c: Int32) {
        drop()
        client = c
        generation += 1
        let mine = generation
        Thread.detachNewThread { [weak self] in
            while let line = UnixSocket.readLine(c) { if let self { Task { await self.heard(line) } } }
            if let self { Task { await self.lost(mine) } }
            close(c)            // only the reader closes it, so the number can't be reused under it
        }
    }

    private func drop() {
        if client >= 0 { shutdown(client, SHUT_RDWR); client = -1 }
        let w = waiting; waiting = [:]
        w.values.forEach { $0.resume(returning: nil) }
    }

    private func lost(_ g: Int) { if g == generation { client = -1; drop() } }

    private func heard(_ line: Data) {
        guard let j = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let id = j["id"] as? Int else { return }
        waiting.removeValue(forKey: id)?.resume(returning: String(decoding: line, as: UTF8.self))
    }

    /// Sends one command and waits for the reply (both JSON). Nil: not connected, or no answer.
    public func send(_ command: String, timeout: Double = 40) async -> String? {
        guard client >= 0, var j = try? JSONSerialization.jsonObject(with: Data(command.utf8)) as? [String: Any] else { return nil }
        let id = next
        next += 1
        j["id"] = id
        guard var d = try? JSONSerialization.data(withJSONObject: j), d.count < 60_000 else { return nil }
        d.append(10)
        Task { try? await Task.sleep(for: .seconds(timeout)); self.giveUp(id) }
        return await withCheckedContinuation { c in
            waiting[id] = c
            if !UnixSocket.writeAll(client, d) { giveUp(id) }
        }
    }

    private func giveUp(_ id: Int) { waiting.removeValue(forKey: id)?.resume(returning: nil) }

    // MARK: Setting up

    /// Tells Chrome where `tether-chrome` is. Chrome starts it only for Tether's own extension.
    public nonisolated static func install(host: URL, chromeFolder: URL? = nil) throws {
        let chrome = chromeFolder ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Google/Chrome")
        guard FileManager.default.fileExists(atPath: chrome.path) else { return }
        let dir = chrome.appendingPathComponent("NativeMessagingHosts")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let manifest: [String: Any] = ["name": ChromeLink.hostName, "description": "Tether", "path": host.path, "type": "stdio", "allowed_origins": [ChromeLink.origin]]
        try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .withoutEscapingSlashes]).write(to: dir.appendingPathComponent(ChromeLink.hostName + ".json"), options: .atomic)
    }
}
