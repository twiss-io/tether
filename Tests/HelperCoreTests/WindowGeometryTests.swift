import Foundation
import Testing
@testable import HelperCore

struct WindowGeometryTests {
    let visible = CGRect(x: 0, y: 65, width: 1800, height: 1030)

    @Test func recoversOversizedSavedWindow() {
        let saved = CGRect(x: 704, y: -174, width: 835, height: 1304)
        let result = WindowGeometry.fit(saved, in: visible)
        #expect(visible.contains(result))
        #expect(result.width == 835)
        #expect(result.height == 700)
    }

    @Test func keepsUserSizeOnSecondDisplay() {
        let screen = CGRect(x: -1440, y: 60, width: 1440, height: 810)
        let saved = CGRect(x: -1200, y: 80, width: 900, height: 430)
        #expect(WindowGeometry.fit(saved, in: screen) == saved)
    }

    @Test func movesOffscreenWindowAboveDock() {
        let saved = CGRect(x: 800, y: -80, width: 900, height: 550)
        let result = WindowGeometry.fit(saved, in: visible)
        #expect(result.minY == visible.minY)
        #expect(result.size == saved.size)
    }

    @Test func smallScreenWinsOverMinimum() {
        let screen = CGRect(x: 50, y: 25, width: 720, height: 380)
        #expect(WindowGeometry.fit(.zero, in: screen) == screen)
    }
}
