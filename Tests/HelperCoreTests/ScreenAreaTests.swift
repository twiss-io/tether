import Foundation
import Testing
import RemoteCore
@testable import HelperCore

struct RegionPrivacyTests {
    @Test func cropDoesNotAppendAFullScreenReceipt() async throws {
        let backend = ScriptedBackend([.event(.finished(text: "Done", status: .done))])
        let coordinator = RequestCoordinator(backends: [.mac: backend], screenshots: FakeScreenshots(),
                                             folders: FolderAllowlist(url: tempFile("folders")))
        let out = Outbox()
        await coordinator.setSink { await out.add($0) }
        let id = UUID()
        await coordinator.setOnIdleChange {
            if await coordinator.busyRequestId == nil { await out.add(.pong) }
        }
        let area = try #require(ScreenArea(displayID: 77, size: CGSize(width: 100, height: 100),
                                           local: CGRect(x: 0, y: 0, width: 30, height: 30)))
        try await coordinator.start(id: id, text: area.request("Explain"), backend: .mac, folder: nil)
        #expect(await out.waitFor { $0.contains(.pong) })
        #expect(await out.messages == [.answer(id: id, seq: 1, text: "Done", status: .done), .pong])
    }

    @Test func areaRequestsTurnOffBrowserTools() {
        let args = MacBackend.arguments(prompt: "Explain", tools: "/tools", hook: "/hook",
                                        env: ["TETHER_AREA_ONLY": "1"], claudeInChrome: true, resumeToken: nil)
        #expect(args.contains("--no-chrome"))
        #expect(!args.contains("WebSearch"))
        let codex = MacBackend.codexArguments(prompt: "Explain", tools: "/tools", env: ["TETHER_AREA_ONLY": "1"],
                                              folder: URL(filePath: "/tmp"), resumeToken: nil)
        #expect(codex.contains("web_search=\"disabled\""))
    }
}
