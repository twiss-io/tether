import Foundation
import Observation

/// GitHub advertises versions. Only the signed Sparkle feed can authorize an in-place install.
public struct MacRelease: Equatable, Sendable {
    public let version: String
    public let hasAppcast: Bool

    public var notesURL: URL { URL(string: "https://github.com/twiss-io/tether/releases/tag/v\(version)")! }
    public var installerURL: URL { URL(string: "https://github.com/twiss-io/tether/releases/download/v\(version)/Tether.dmg")! }

    private struct Release: Decodable {
        struct Asset: Decodable {
            let name, state, browser_download_url: String
            let size: Int
        }
        let draft, prerelease: Bool
        let tag_name: String
        let assets: [Asset]
    }

    private static func components(_ version: String) throws -> [Int] {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { throw URLError(.cannotParseResponse) }
        return try parts.map { part in
            guard part.utf8.allSatisfy({ (48...57).contains($0) }), let number = Int(part),
                  String(number) == part else { throw URLError(.cannotParseResponse) }
            return number
        }
    }

    static func newer(in data: Data, than installed: String) throws -> MacRelease? {
        let release = try JSONDecoder().decode(Release.self, from: data)
        guard !release.draft, !release.prerelease, release.tag_name.first == "v" else {
            throw URLError(.cannotParseResponse)
        }
        let version = String(release.tag_name.dropFirst())
        guard try components(installed).lexicographicallyPrecedes(components(version)) else { return nil }
        func published(_ name: String) -> Bool {
            release.assets.contains {
                $0.name == name && $0.state == "uploaded" && $0.size > 0 &&
                $0.browser_download_url == "https://github.com/twiss-io/tether/releases/download/v\(version)/\(name)"
            }
        }
        guard published("Tether.dmg") else { throw URLError(.resourceUnavailable) }
        return MacRelease(version: version, hasAppcast: published("appcast.xml"))
    }

    static func fetch() async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 25
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/twiss-io/tether/releases/latest")!)
        request.setValue("Tether-Mac", forHTTPHeaderField: "User-Agent")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == request.url else {
            throw URLError(.badServerResponse)
        }
        return data
    }
}

@MainActor @Observable
public final class MacUpdateChecker {
    public let installed: String
    public private(set) var available: MacRelease?
    public private(set) var checking = false
    public private(set) var lastChecked: Date?
    public private(set) var failed = false
    public var automatic: Bool {
        didSet {
            defaults.set(automatic, forKey: Self.preference)
            if automatic { check() }
            else if !userInitiated { cancel() }
        }
    }

    private static let preference = "checkMacUpdatesAutomatically"
    private let defaults: UserDefaults
    private let fetch: @Sendable () async throws -> Data
    private var paused = true
    private var userInitiated = false
    private var nextCheck = Date.distantPast
    @ObservationIgnored private var task: Task<Void, Never>?

    public convenience init() {
        self.init(installed: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
                  defaults: .standard, fetch: { try await MacRelease.fetch() })
    }

    init(installed: String, defaults: UserDefaults, fetch: @escaping @Sendable () async throws -> Data) {
        self.installed = installed
        self.defaults = defaults
        self.fetch = fetch
        automatic = defaults.object(forKey: Self.preference) as? Bool ?? true
    }

    public func setPaused(_ value: Bool) {
        paused = value
        if value { cancel() } else { check() }
    }

    private func cancel() {
        task?.cancel()
        task = nil
        checking = false
    }

    /// Called on launch, on resume and from the helper's existing timer. A manual check ignores the schedule.
    @discardableResult
    public func check(manual: Bool = false, now: Date = Date()) -> Task<Void, Never>? {
        guard !paused else { return nil }
        if let task {
            if manual { userInitiated = true }
            return task
        }
        guard manual || (automatic && now >= nextCheck) else { return nil }
        userInitiated = manual
        checking = true
        task = Task { [weak self, fetch, installed] in
            do {
                try Task.checkCancellation()
                let data = try await fetch()
                let result = try MacRelease.newer(in: data, than: installed)
                guard let self, !Task.isCancelled else { return }
                available = result
                lastChecked = now
                failed = false
                nextCheck = now.addingTimeInterval(6 * 3600)
            } catch {
                guard let self, !Task.isCancelled else { return }
                // Keep any known good offer during a temporary outage.
                failed = true
                nextCheck = now.addingTimeInterval(3600)
            }
            self?.checking = false
            self?.task = nil
        }
        return task
    }
}
