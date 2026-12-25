import Foundation
import Darwin

/// The process groups that are running or still shutting down, so quitting can make sure none is left behind.
public final class ProcessRegistry: @unchecked Sendable {
    public static let shared = ProcessRegistry()
    private let lock = NSLock()
    private var live: Set<pid_t> = []

    public init() {}

    var groups: Set<pid_t> { lock.withLock { live } }
    func add(_ p: pid_t) { lock.withLock { _ = live.insert(p) } }
    func remove(_ p: pid_t) { lock.withLock { _ = live.remove(p) } }

    /// Asks every group to stop, waits up to `grace` seconds, then kills what's left. Returns at once if nothing is running.
    public func stopAll(grace: Double) async {
        let deadline = Date().addingTimeInterval(grace)
        var asked: Set<pid_t> = []
        while Date() < deadline {
            let alive = groups.filter { killpg($0, 0) == 0 }
            if alive.isEmpty { return }
            for p in alive where asked.insert(p).inserted { killpg(p, SIGTERM) }
            try? await Task.sleep(for: .milliseconds(50))
        }
        for p in groups { killpg(p, SIGKILL) }
    }
}

/// Runs a program in its own process group, streams stdout lines, and can stop the whole group.
public final class ProcessRunner: @unchecked Sendable {
    private let executable: URL, arguments: [String], environment: [String: String], currentDirectory: URL?
    private var pid: pid_t = 0
    private let lock = NSLock()
    public let lines: AsyncStream<String>
    private let linesCont: AsyncStream<String>.Continuation
    private var exitWaiters: [CheckedContinuation<Int32, Never>] = []
    private var exitStatus: Int32?
    private var stopping = false
    private let registry: ProcessRegistry
    /// The process's input, while it's still waiting for it.
    private var input: Int32?

    public init(executable: URL, arguments: [String], environment: [String: String], currentDirectory: URL?, registry: ProcessRegistry = .shared) {
        self.executable = executable; self.arguments = arguments; self.environment = environment
        self.currentDirectory = currentDirectory; self.registry = registry
        (lines, linesCont) = AsyncStream.makeStream(of: String.self)
    }

    /// Gives a process started with `waits` its input, once. False: it's gone, or already had it.
    func give(_ data: Data) -> Bool {
        guard let fd = lock.withLock({ () -> Int32? in let f = exitStatus == nil ? input : nil; if f != nil { input = nil }; return f }) else { return false }
        defer { close(fd) }
        return Self.writeAll(data, to: fd)
    }

    private static func writeAll(_ data: Data, to fd: Int32) -> Bool {
        data.withUnsafeBytes { p in
            var sent = 0
            while sent < p.count {
                let n = write(fd, p.baseAddress! + sent, p.count - sent)
                if n < 0, errno == EINTR { continue }
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
    }

    /// `waits`: leaves the input open for `give`.
    public func start(stdin: Data?, waits: Bool = false) throws {
        var inPipe: [Int32] = [0, 0], outPipe: [Int32] = [0, 0]
        guard pipe(&inPipe) == 0 else { throw POSIXError(.EMFILE) }
        guard pipe(&outPipe) == 0 else {
            close(inPipe[0]); close(inPipe[1])
            throw POSIXError(.EMFILE)
        }
        var fa: posix_spawn_file_actions_t? = nil
        posix_spawn_file_actions_init(&fa)
        defer { posix_spawn_file_actions_destroy(&fa) }
        posix_spawn_file_actions_adddup2(&fa, inPipe[0], 0)
        posix_spawn_file_actions_adddup2(&fa, outPipe[1], 1)
        posix_spawn_file_actions_addopen(&fa, 2, "/dev/null", O_WRONLY, 0)
        for fd in [inPipe[0], inPipe[1], outPipe[0], outPipe[1]] { posix_spawn_file_actions_addclose(&fa, fd) }
        if let dir = currentDirectory {
            let change = posix_spawn_file_actions_addchdir(&fa, dir.path)
            guard change == 0 else {
                for fd in inPipe + outPipe { close(fd) }
                throw POSIXError(POSIXErrorCode(rawValue: change) ?? .EINVAL)
            }
        }
        var attr: posix_spawnattr_t? = nil
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        // Start with normal signals: worker threads block SIGTERM and we ignore SIGPIPE, and a child would inherit both.
        var mask = sigset_t(), defaults = sigset_t()
        sigemptyset(&mask); sigemptyset(&defaults)
        for s in [SIGTERM, SIGINT, SIGHUP, SIGPIPE] { sigaddset(&defaults, s) }
        posix_spawnattr_setsigmask(&attr, &mask)
        posix_spawnattr_setsigdefault(&attr, &defaults)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawnattr_setpgroup(&attr, 0)
        let argv = ([executable.path] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
        var child: pid_t = 0
        let rc = posix_spawn(&child, executable.path, &fa, &attr, argv, envp)
        close(inPipe[0]); close(outPipe[1])
        guard rc == 0 else { close(inPipe[1]); close(outPipe[0]); throw POSIXError(POSIXErrorCode(rawValue: rc) ?? .EINVAL) }
        lock.lock(); pid = child; lock.unlock()
        registry.add(child)
        let writeFD = inPipe[1]
        signal(SIGPIPE, SIG_IGN)
        if waits {
            _ = fcntl(writeFD, F_SETFD, FD_CLOEXEC)        // or another program started meanwhile would hold it open
            lock.withLock { input = writeFD }
        } else {
            if let stdin { _ = Self.writeAll(stdin, to: writeFD) }
            close(writeFD)
        }
        let readFD = outPipe[0], cont = linesCont, registry = registry, leader = child
        Thread.detachNewThread { [weak self] in
            var buffer = Data(), chunk = [UInt8](repeating: 0, count: 65536)
            while true {
                let n = read(readFD, &chunk, chunk.count)
                if n <= 0 { break }
                buffer.append(contentsOf: chunk[0..<n])
                while let i = buffer.firstIndex(of: 10) {
                    cont.yield(String(decoding: buffer[buffer.startIndex..<i], as: UTF8.self))
                    buffer.removeSubrange(buffer.startIndex...i)
                }
            }
            if !buffer.isEmpty { cont.yield(String(decoding: buffer, as: UTF8.self)) }
            close(readFD)
            var status: Int32 = 0
            waitpid(leader, &status, 0)
            // Keep a group that's being stopped until its last member goes. Anything else is done, and its id may be reused.
            let leftover = (self?.lock.withLock { self?.stopping ?? false } ?? false) && killpg(leader, 0) == 0
            if !leftover { registry.remove(leader) }
            let code = (status & 0x7f) == 0 ? (status >> 8) & 0xff : -(status & 0x7f)
            cont.finish()
            self?.finish(code)
        }
    }

    private func finish(_ code: Int32) {
        lock.lock(); exitStatus = code; let w = exitWaiters; exitWaiters = []; let left = input; input = nil; lock.unlock()
        if let left { close(left) }
        w.forEach { $0.resume(returning: code) }
    }

    public var exitCode: Int32 {
        get async {
            await withCheckedContinuation { c in
                let done: Int32? = lock.withLock {
                    if let s = exitStatus { return s }
                    exitWaiters.append(c); return nil
                }
                if let done { c.resume(returning: done) }
            }
        }
    }

    var isRunning: Bool { lock.withLock { pid > 0 && exitStatus == nil } }

    /// SIGTERM to the whole process group, SIGKILL after 3 s if anything is left.
    public func terminate() {
        lock.lock(); let p = pid; let done = exitStatus != nil; if !done { stopping = true }; lock.unlock()
        let registry = registry
        guard p > 0, !done else { return }
        killpg(p, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { killpg(p, SIGKILL); registry.remove(p) }
    }
}
