import SwiftUI
import UIKit
import RemoteCore
import RemoteClient

/// Turns touches on the live picture into mouse input (only shown while Control is on).
/// UIKit recognizers, because SwiftUI's long press doesn't report where the finger is.
struct ControlOverlay: UIViewRepresentable {
    let size: CGSize
    let mode: TouchMode
    let zoom: ViewportTransform
    let send: ([InputEvent]) -> Void

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .clear
        v.accessibilityIdentifier = "controlOverlay"
        let c = context.coordinator
        let double = UITapGestureRecognizer(target: c, action: #selector(Coordinator.doubleTap(_:)))
        double.numberOfTapsRequired = 2
        let single = UITapGestureRecognizer(target: c, action: #selector(Coordinator.tap(_:)))
        single.require(toFail: double)
        let long = UILongPressGestureRecognizer(target: c, action: #selector(Coordinator.longPress(_:)))
        long.minimumPressDuration = 0.5
        let drag = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.drag(_:)))
        drag.maximumNumberOfTouches = 1
        let scroll = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.scroll(_:)))
        scroll.minimumNumberOfTouches = 2; scroll.maximumNumberOfTouches = 2
        [double, single, long, drag, scroll].forEach(v.addGestureRecognizer)
        return v
    }

    func updateUIView(_ v: UIView, context: Context) { context.coordinator.parent = self }
    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    @MainActor final class Coordinator: NSObject {
        var parent: ControlOverlay
        private var last: CGPoint?
        init(parent: ControlOverlay) { self.parent = parent }

        private var mapper: GestureMapper { GestureMapper(mode: parent.mode) }

        @objc func tap(_ g: UITapGestureRecognizer) {
            Haptics.tap()
            parent.send(mapper.tap(at: g.location(in: g.view), in: parent.size, zoom: parent.zoom))
        }
        @objc func doubleTap(_ g: UITapGestureRecognizer) {
            parent.send(mapper.doubleTap(at: g.location(in: g.view), in: parent.size, zoom: parent.zoom))
        }
        @objc func longPress(_ g: UILongPressGestureRecognizer) {
            guard g.state == .began else { return }
            Haptics.press()
            parent.send(mapper.longPress(at: g.location(in: g.view), in: parent.size, zoom: parent.zoom))
        }
        @objc func drag(_ g: UIPanGestureRecognizer) {
            let p = g.location(in: g.view)
            switch g.state {
            case .began:
                let start = CGPoint(x: p.x - g.translation(in: g.view).x, y: p.y - g.translation(in: g.view).y)
                parent.send(mapper.drag(from: start, to: p, phase: .began, in: parent.size, zoom: parent.zoom))
                last = p
            case .changed:
                parent.send(mapper.drag(from: last ?? p, to: p, phase: .changed, in: parent.size, zoom: parent.zoom))
                last = p
            case .ended, .cancelled, .failed:
                parent.send(mapper.drag(from: last ?? p, to: p, phase: .ended, in: parent.size, zoom: parent.zoom))
                last = nil
            default: break
            }
        }
        @objc func scroll(_ g: UIPanGestureRecognizer) {
            let t = g.translation(in: g.view)
            parent.send(mapper.twoFingerPan(dx: Double(t.x), dy: Double(t.y)))
            g.setTranslation(.zero, in: g.view)
        }
    }
}
