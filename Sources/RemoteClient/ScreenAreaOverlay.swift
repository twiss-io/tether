import SwiftUI
import RemoteCore

extension ViewportTransform {
    public func area(from a: CGPoint, to b: CGPoint, in size: CGSize, display: DisplayInfo) -> ScreenArea? {
        guard size.width > 0, size.height > 0, scale > 0 else { return nil }
        let rect = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
            .standardized.intersection(CGRect(origin: .zero, size: size))
        guard !rect.isNull, rect.width >= 8, rect.height >= 8 else { return nil }
        let start = normalized(rect.origin, in: size)
        let end = normalized(CGPoint(x: rect.maxX, y: rect.maxY), in: size)
        let width = display.frame.width, height = display.frame.height
        let x = ceil(width * start.0), y = ceil(height * start.1)
        let area = CGRect(x: x, y: y, width: floor(width * end.0) - x, height: floor(height * end.1) - y)
        return ScreenArea(displayID: display.id, size: display.frame.size, local: area)
    }
}

/// Selection is a separate gesture surface. Selecting never forwards a mouse drag.
public struct ScreenAreaOverlay: View {
    let display: DisplayInfo
    let zoom: ViewportTransform
    let select: (ScreenArea) -> Void
    @GestureState private var drag: CGRect?
    @State private var tooSmall = false

    public init(display: DisplayInfo, zoom: ViewportTransform = .identity, select: @escaping (ScreenArea) -> Void) {
        self.display = display
        self.zoom = zoom
        self.select = select
    }

    public var body: some View {
        GeometryReader { geo in
            let bounds = CGRect(origin: .zero, size: geo.size)
            ZStack {
                Path { path in
                    path.addRect(bounds)
                    if let drag { path.addRect(drag.intersection(bounds)) }
                }.fill(.black.opacity(0.48), style: FillStyle(eoFill: true))
                if let drag {
                    Path(drag.intersection(bounds)).stroke(.white, lineWidth: 2)
                } else {
                    Label(tooSmall ? "Drag a larger box" : "Drag around an area", systemImage: "viewfinder")
                        .font(.callout.weight(.medium)).foregroundStyle(.white)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(.black.opacity(0.75), in: Capsule())
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1)
                .updating($drag) { value, rect, _ in
                    rect = CGRect(origin: value.startLocation, size: value.translation).standardized
                }.onEnded { value in
                    guard let area = zoom.area(from: value.startLocation, to: value.location, in: geo.size, display: display) else {
                        tooSmall = true
                        return
                    }
                    select(area)
                })
        }
    }
}
