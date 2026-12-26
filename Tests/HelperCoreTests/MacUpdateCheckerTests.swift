import Foundation
import Testing
@testable import HelperCore

private func metadata(_ tag: String, appcast: Bool = true, draft: Bool = false, preview: Bool = false,
                      installer: String = "Tether.dmg", repo: String = "twiss-io/tether", size: Int = 128) throws -> Data {
    let assets: [[String: Any]] = ([installer] + (appcast ? ["appcast.xml"] : [])).map { name in
        ["name": name, "size": size, "state": "uploaded",
         "browser_download_url": "https://github.com/\(repo)/releases/download/\(tag)/\(name)"]
    }
    return try JSONSerialization.data(withJSONObject: [
        "draft": draft, "prerelease": preview, "tag_name": tag, "assets": assets
    ])
}

@Test func macVersionsCompareNumerically() throws {
    let offer = try #require(try MacRelease.newer(in: metadata("v1.10.0"), than: "1.9.12"))
    #expect(offer.version == "1.10.0")
    #expect(offer.hasAppcast)
    #expect(offer.notesURL.absoluteString == "https://github.com/twiss-io/tether/releases/tag/v1.10.0")
    #expect(try MacRelease.newer(in: metadata("v1.10.0"), than: "1.10.0") == nil)
    #expect(try MacRelease.newer(in: metadata("v1.9.99"), than: "1.10.0") == nil)
    let legacy = try #require(try MacRelease.newer(in: metadata("v1.0.1", appcast: false), than: "1.0.0"))
    #expect(!legacy.hasAppcast)
    #expect(legacy.installerURL.absoluteString == "https://github.com/twiss-io/tether/releases/download/v1.0.1/Tether.dmg")
}

@Test func rejectInvalidMacReleases() throws {
    let invalid = try [metadata("v3.0.0", draft: true), metadata("v3.0.0", preview: true),
                       metadata("v3.0.0", repo: "other/tether"), metadata("v3.0.0", size: 0),
                       metadata("v3.0.0", installer: "preview.dmg"), Data("{}".utf8)]
    for data in invalid {
        #expect(throws: (any Error).self) { try MacRelease.newer(in: data, than: "1.0.0") }
    }
    for tag in ["v2.1.3-rc.1", "v9999999999999999999999.0.0", "v2.0.0/other", "v2.0", "v2..2", "v2.+1.0", "2.0.0"] {
        #expect(throws: (any Error).self) { try MacRelease.newer(in: metadata(tag), than: "1.0.0") }
    }
}

private actor Feed {
    var count = 0
    func get() throws -> Data {
        count += 1
        switch count {
        case 1: return try metadata("v1.0.1")
        case 2: throw URLError(.timedOut)
        default: return try metadata("v1.0.0")
        }
    }
}

@MainActor @Test func macCheckIsThrottledAndKeepsOfferWhenOffline() async throws {
    let name = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let feed = Feed()
    let checker = MacUpdateChecker(installed: "1.0.0", defaults: defaults, fetch: { try await feed.get() })
    #expect(checker.check(manual: true) == nil)
    checker.setPaused(false)
    let initial = checker.check()
    await checker.check(manual: true)?.value
    await initial?.value
    #expect(await feed.count == 1)
    #expect(checker.available?.version == "1.0.1")
    let last = try #require(checker.lastChecked)
    #expect(checker.check(now: last.addingTimeInterval(21599)) == nil)
    await checker.check(now: last.addingTimeInterval(21600))?.value
    #expect(checker.failed)
    #expect(checker.lastChecked == last)
    #expect(checker.available?.version == "1.0.1")
    #expect(checker.check(now: last.addingTimeInterval(25199)) == nil)
    await checker.check(now: last.addingTimeInterval(25200))?.value
    #expect(!checker.failed && checker.available == nil)
    #expect(await feed.count == 3)
}

@MainActor @Test func privateModeCancelsAndManualCheckWorksAfterOptOut() async throws {
    let name = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let feed = Feed()
    let checker = MacUpdateChecker(installed: "1.0.0", defaults: defaults, fetch: { try await feed.get() })
    checker.setPaused(false)
    let pending = checker.check()
    checker.setPaused(true)
    await pending?.value
    #expect(!checker.checking && checker.available == nil && !checker.failed)
    #expect(checker.check(manual: true) == nil)
    checker.automatic = false
    checker.setPaused(false)
    #expect(checker.check() == nil)
    let reopened = MacUpdateChecker(installed: "1.0.0", defaults: defaults, fetch: { try await feed.get() })
    reopened.setPaused(false)
    #expect(!reopened.automatic && !reopened.checking)
    await reopened.check(manual: true)?.value
    #expect(await feed.count == 1)
    #expect(reopened.available?.version == "1.0.1")
}
