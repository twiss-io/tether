import Foundation
import CoreGraphics
import Testing
import RemoteCore
@testable import HelperCore

private let external = DisplayInfo(id: 2, name: "External", frame: CGRect(x: -1920, y: -603, width: 1920, height: 1080), scale: 1, isMain: false)
private let laptop = DisplayInfo(id: 1, name: "Built-in", frame: CGRect(x: 0, y: 0, width: 1800, height: 1169), scale: 2, isMain: true)

@Test func centreOfNegativeOriginDisplay() {
    #expect(DisplayMapper.globalPoint(normalizedX: 0.5, normalizedY: 0.5, display: external) == CGPoint(x: -960, y: -63))
    #expect(DisplayMapper.globalPoint(normalizedX: 0, normalizedY: 0, display: external) == CGPoint(x: -1920, y: -603))
}

@Test func clampsOutside() {
    #expect(DisplayMapper.globalPoint(normalizedX: 1.4, normalizedY: -0.2, display: laptop) == CGPoint(x: 1799, y: 0))
    #expect(DisplayMapper.globalPoint(normalizedX: .nan, normalizedY: 0.5, display: laptop) == CGPoint(x: 0, y: 584.5))
}

@Test func relativeMovesStayOnTheDisplay() {
    #expect(DisplayMapper.moved(from: CGPoint(x: -10, y: 5), dx: -100, dy: -100, display: external) == CGPoint(x: -110, y: -95))
    #expect(DisplayMapper.moved(from: CGPoint(x: -10, y: 5), dx: 500, dy: 0, display: external) == CGPoint(x: -1, y: 5))
}

@Test func hugeScrollValuesCannotCrash() {
    #expect(InputInjector.wheelDelta(1e300) == 10_000)
    #expect(InputInjector.wheelDelta(-1e300) == -10_000)
    #expect(InputInjector.wheelDelta(.nan) == 0)
    #expect(InputInjector.wheelDelta(.infinity) == 0)
    #expect(InputInjector.wheelDelta(-5.7) == -5)
}
