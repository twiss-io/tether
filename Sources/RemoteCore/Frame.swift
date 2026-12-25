import Foundation

public struct VideoFrame: Sendable, Equatable {
    public var seq: UInt32
    public var isKeyframe: Bool
    public var ptsMicros: UInt64
    public var data: Data

    public init(seq: UInt32, isKeyframe: Bool, ptsMicros: UInt64, data: Data) {
        self.seq = seq; self.isKeyframe = isKeyframe; self.ptsMicros = ptsMicros; self.data = data
    }
}

public enum FrameError: Error, Equatable {
    case empty, unknownKind(UInt8), truncated
}

/// One unit on the wire (before encryption): a JSON message or a binary video frame.
public enum Frame: Sendable, Equatable {
    case json(Data)
    case video(VideoFrame)

    static let videoHeaderSize = 4 + 1 + 8

    public func encode() -> Data {
        switch self {
        case .json(let d):
            var out = Data([0]); out.append(d); return out
        case .video(let v):
            var out = Data([1])
            out.append(contentsOf: withUnsafeBytes(of: v.seq.bigEndian, Array.init))
            out.append(v.isKeyframe ? 1 : 0)
            out.append(contentsOf: withUnsafeBytes(of: v.ptsMicros.bigEndian, Array.init))
            out.append(v.data)
            return out
        }
    }

    public static func decode(_ data: Data) throws -> Frame {
        let bytes = [UInt8](data)
        guard let kind = bytes.first else { throw FrameError.empty }
        switch kind {
        case 0:
            return .json(Data(bytes[1...]))
        case 1:
            guard bytes.count >= 1 + videoHeaderSize else { throw FrameError.truncated }
            let seq = bytes[1..<5].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            let key = bytes[5] != 0
            let pts = bytes[6..<14].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            return .video(VideoFrame(seq: seq, isKeyframe: key, ptsMicros: pts, data: Data(bytes[14...])))
        default:
            throw FrameError.unknownKind(kind)
        }
    }
}
