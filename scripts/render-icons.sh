#!/bin/sh
# Render the native mark at each resolution, including the optically adjusted small sizes.
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cat Sources/RemoteClient/OrbitMark.swift - > "$work/main.swift" <<'SWIFT'
import AppKit

func render(_ size: Int, mac: Bool, to path: String) throws {
    let alpha: CGImageAlphaInfo = mac ? .premultipliedLast : .noneSkipLast
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: alpha.rawValue)!
    let width = CGFloat(size)
    ctx.translateBy(x: 0, y: width)
    ctx.scaleBy(x: 1, y: -1)
    let bounds = CGRect(x: 0, y: 0, width: width, height: width)
    let margin = mac ? (width * 0.10).rounded() : 0
    let tile = bounds.insetBy(dx: margin, dy: margin)
    let radius = mac ? tile.width * 0.223 : 0
    ctx.setFillColor(CGColor(gray: 0, alpha: 1))
    ctx.addPath(CGPath(roundedRect: tile, cornerWidth: radius, cornerHeight: radius, transform: nil))
    ctx.fillPath()
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    let inset = tile.width * (size <= 32 ? 0.08 : 0.135)
    OrbitMark.draw(in: ctx, rect: tile.insetBy(dx: inset, dy: inset), compact: size <= 64)
    try NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path), options: .atomic)
}

let assets = "iOS/Tether/Assets.xcassets"
try render(1024, mac: false, to: "\(assets)/AppIcon.appiconset/icon-1024.png")
for scale in 1...3 {
    try render(128 * scale, mac: false, to: "\(assets)/TetherMark.imageset/mark-\(scale)x.png")
}
// ICNS uses planar ARGB for the two smallest 1x images and PNG for the rest.
func chunk(_ tag: String, _ payload: Data) -> Data {
    var length = UInt32(payload.count + 8).bigEndian
    return Data(tag.utf8) + withUnsafeBytes(of: &length) { Data($0) } + payload
}

func argb(_ url: URL, _ n: Int) throws -> Data {
    let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
    let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
    precondition(image.bitsPerPixel == 32 && image.bytesPerRow == 4 * n)
    let bytes = image.dataProvider!.data! as Data
    var data = Data("ARGB".utf8)
    for channel in [3, 0, 1, 2] {
        for row in 0..<n {
            data.append(UInt8(n - 1)) // literal run
            for col in 0..<n { data.append(bytes[(row * n + col) * 4 + channel]) }
        }
    }
    return data
}

var entries = Data()
for (side, tags) in [(16, ["ic04","ic11"]), (32, ["ic05","ic12"]), (128, ["ic07","ic13"]),
                     (256, ["ic08","ic14"]), (512, ["ic09","ic10"])] {
    for (index, tag) in tags.enumerated() {
        let url = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent(tag + ".png")
        try render(side * (index + 1), mac: true, to: url.path)
        let bytes = try index == 0 && side <= 32 ? argb(url, side) : Data(contentsOf: url)
        entries.append(chunk(tag, bytes))
    }
}
try chunk("icns", entries).write(to: URL(fileURLWithPath: "Sources/TetherHelper/AppIcon.icns"), options: .atomic)
SWIFT
xcrun swift "$work/main.swift" "$work"
