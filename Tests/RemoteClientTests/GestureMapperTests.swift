import Foundation
import CoreGraphics
import Testing
import RemoteCore
@testable import RemoteClient

private let view = CGSize(width: 400, height: 250)

@Test func tapDirectIsMoveThenClick() {
    let g = GestureMapper(mode: .direct)
    #expect(g.tap(at: CGPoint(x: 200, y: 125), in: view, zoom: .identity) == [.moveTo(x: 0.5, y: 0.5), .click(.left, count: 1)])
}

@Test func tapRespectsZoom() {
    let g = GestureMapper(mode: .direct)
    let zoomedTopLeft = ViewportTransform(scale: 2, offset: .zero)
    #expect(g.tap(at: CGPoint(x: 200, y: 125), in: view, zoom: zoomedTopLeft) == [.moveTo(x: 0.25, y: 0.25), .click(.left, count: 1)])
}

@Test func trackpadTapClicksWhereTheCursorIs() {
    let g = GestureMapper(mode: .trackpad)
    #expect(g.tap(at: CGPoint(x: 10, y: 10), in: view, zoom: .identity) == [.click(.left, count: 1)])
    #expect(g.doubleTap(at: CGPoint(x: 10, y: 10), in: view, zoom: .identity) == [.click(.left, count: 2)])
}

@Test func trackpadDragMovesBy() {
    let g = GestureMapper(mode: .trackpad)
    #expect(g.drag(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 10, y: 5), phase: .changed, in: view, zoom: .identity) == [.moveBy(dx: 15, dy: 7.5)])
}

@Test func directDragHoldsTheButton() {
    let g = GestureMapper(mode: .direct)
    #expect(g.drag(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 40, y: 25), phase: .began, in: view, zoom: .identity)
            == [.moveTo(x: 0, y: 0), .button(.left, down: true), .moveTo(x: 0.1, y: 0.1)])
    #expect(g.drag(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 80, y: 50), phase: .changed, in: view, zoom: .identity) == [.moveTo(x: 0.2, y: 0.2)])
    #expect(g.drag(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 80, y: 50), phase: .ended, in: view, zoom: .identity)
            == [.moveTo(x: 0.2, y: 0.2), .button(.left, down: false)])
}

@Test func longPressIsRightClick() {
    #expect(GestureMapper(mode: .direct).longPress(at: CGPoint(x: 0, y: 0), in: view, zoom: .identity) == [.moveTo(x: 0, y: 0), .click(.right, count: 1)])
    #expect(GestureMapper(mode: .trackpad).longPress(at: CGPoint(x: 0, y: 0), in: view, zoom: .identity) == [.click(.right, count: 1)])
}

@Test func twoFingerPanScrolls() {
    #expect(GestureMapper(mode: .direct).twoFingerPan(dx: 3, dy: -12) == [.scroll(dx: 3, dy: -12)])
}
