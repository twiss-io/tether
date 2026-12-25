#if DEBUG
import Foundation
import RemoteCore
import HelperCore

/// `--stream-test <file>`: records ~3 s of the live H.264 stream as an Annex B file (playable with ffplay/QuickTime).
enum StreamTest {
    static func run(output: URL) async {
        final class Sink: @unchecked Sendable {
            let lock = NSLock(); var data = Data(); var frames = 0; var keyframes = 0
        }
        let sink = Sink()
        let streamer = ScreenStreamer()
        let startCode = Data([0, 0, 0, 1])
        do {
            try await streamer.start(displayId: nil, maxWidth: 1600, send: { frame in
                guard case .video(let v) = frame else { return }
                var annexB = Data(), i = 0
                let bytes = [UInt8](v.data)
                while i + 4 <= bytes.count {   // AVCC length-prefixed NALs → start codes
                    let len = Int(bytes[i]) << 24 | Int(bytes[i+1]) << 16 | Int(bytes[i+2]) << 8 | Int(bytes[i+3])
                    i += 4
                    guard i + len <= bytes.count else { break }
                    annexB += startCode + Data(bytes[i..<i+len]); i += len
                }
                sink.lock.withLock { sink.data += annexB; sink.frames += 1; if v.isKeyframe { sink.keyframes += 1 } }
                await streamer.ack(v.seq)
            }, format: { msg in
                guard case .videoFormat(_, _, let sets) = msg else { return }
                sink.lock.withLock { for s in sets { sink.data += startCode + s } }
            })
            try await Task.sleep(for: .seconds(3))
            await streamer.stop()
            let (d, f, k) = sink.lock.withLock { (sink.data, sink.frames, sink.keyframes) }
            try d.write(to: output)
            print("frames=\(f) keyframes=\(k) bytes=\(d.count) → \(output.path)")
        } catch {
            print("stream test failed: \(error)")
        }
    }
}
#endif
