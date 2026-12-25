import Foundation
import RemoteCore

// Chrome starts this to let Tether for Chrome talk to the Tether app: Chrome's messages (4-byte length, JSON)
// on one side, Tether's socket (one JSON message per line) on the other. Ends when either side goes away.

signal(SIGPIPE, SIG_IGN)
guard CommandLine.arguments.dropFirst().contains(ChromeLink.origin) else { exit(1) }
let fd = socket(AF_UNIX, SOCK_STREAM, 0)
guard fd >= 0, UnixSocket.connect(fd, path: ChromeLink.socketURL.path), UnixSocket.peerIsSameUser(fd) else { exit(2) }

Thread.detachNewThread {
    while let line = UnixSocket.readLine(fd) {
        var n = UInt32(line.count).littleEndian
        let head = Data(bytes: &n, count: 4)
        guard UnixSocket.writeAll(1, head + line) else { break }
    }
    exit(0)
}

func readExactly(_ n: Int) -> Data? {
    var out = Data(), buf = [UInt8](repeating: 0, count: 65536)
    while out.count < n {
        let r = read(0, &buf, min(buf.count, n - out.count))
        guard r > 0 else { return nil }
        out.append(contentsOf: buf[0..<r])
    }
    return out
}
while let head = readExactly(4) {
    let n = Int(head.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.littleEndian)
    guard n > 0, n < 60_000, var body = readExactly(n) else { break }
    body.append(10)
    guard UnixSocket.writeAll(fd, body) else { break }
}
