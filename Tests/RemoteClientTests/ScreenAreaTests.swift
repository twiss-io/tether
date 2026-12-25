import Foundation
import Testing
import RemoteCore
import RemoteClient

struct ScreenAreaTests {
    let size = CGSize(width: 400, height: 250)
    let display = DisplayInfo(id: 42, name: "Side", frame: CGRect(x: -1600, y: 120, width: 1600, height: 1000), scale: 2, isMain: false)

    @Test func mapsReverseDragOnZoomedSecondaryScreenAndHidesMetadata() throws {
        let zoom = ViewportTransform(scale: 2, offset: CGPoint(x: -100, y: -50))
        let area = try #require(zoom.area(from: CGPoint(x: 300, y: 200), to: CGPoint(x: 100, y: 75), in: size, display: display))
        let request = area.request("  What is this?  ")
        #expect(ScreenArea.visibleText(request) == "What is this?")
        #expect(ScreenArea(request: request) == area)
        #expect(area.rect(on: display.id, frame: display.frame) == CGRect(x: -1200, y: 370, width: 400, height: 250))
        #expect(area.rect(on: 77, frame: display.frame) == nil)
        #expect(area.rect(on: display.id, frame: CGRect(x: 0, y: 0, width: 1280, height: 720)) == nil)
    }

    @Test func clipsAtViewportBoundaryAndRejectsTinyOrMalformedSelections() throws {
        let zoom = ViewportTransform.identity
        let area = try #require(zoom.area(from: CGPoint(x: -8, y: 25), to: CGPoint(x: 500, y: 50), in: size, display: display))
        #expect(area.rect(on: display.id, frame: display.frame) == CGRect(x: -1600, y: 220, width: 1600, height: 100))
        #expect(zoom.area(from: .zero, to: CGPoint(x: 200, y: 1), in: size, display: display) == nil)
        #expect(zoom.area(from: .zero, to: CGPoint(x: 200, y: 10), in: .zero, display: display) == nil)
        for bad in ["hello", "Question\n[Tether area 42 1600 1000 -1 0 400 250]", "Question\n[Tether area 42 1600 1000 0 0 1700 250]", "Question\n[Tether area 42 1600 1000 NaN 0 400 250]"] {
            #expect(ScreenArea(request: bad) == nil)
            #expect(ScreenArea.visibleText(bad) == bad)
        }
    }
}
