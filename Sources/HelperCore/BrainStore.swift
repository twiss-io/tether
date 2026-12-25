import Foundation
import RemoteCore
import Security

/// Which brain is in use, and how to reach it. The key stays in the Keychain.
public final class BrainStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let secret: any SecretStoring
    private let find: @Sendable (String) -> URL?
    private let freefallInstalled: @Sendable () -> Bool
    public init(defaults: UserDefaults = .standard, service: String = "io.tethermac.brain", find: @escaping @Sendable (String) -> URL? = ToolLocator.find,
                freefallInstalled: (@Sendable () -> Bool)? = nil, secret: (any SecretStoring)? = nil) {
        self.defaults = defaults; self.secret = secret ?? KeychainSecret(service: service, account: "key"); self.find = find
        self.freefallInstalled = freefallInstalled ?? { find("freefall") != nil || FreefallInstall.find() != nil }
    }

    /// What the person picked; until they pick, Claude if it's there, else whichever one works.
    public var current: Brain {
        get {
            if let b = defaults.string(forKey: "brain").flatMap(Brain.init) { return b }
            let a = available
            return a.contains(.claude) ? .claude : a.first ?? .claude
        }
        set { defaults.set(newValue.rawValue, forKey: "brain") }
    }

    public var other: OtherAI {
        get { defaults.data(forKey: "otherAI").flatMap { try? JSONDecoder().decode(OtherAI.self, from: $0) } ?? OtherAI(address: "", model: "") }
        set {
            // A key belongs to the place it was made for: it's never sent to a new one.
            if URLComponents(string: newValue.address)?.host != URLComponents(string: other.address)?.host { key = nil }
            defaults.set(try? JSONEncoder().encode(newValue), forKey: "otherAI")
        }
    }

    public var key: String? {
        get { secret.value }
        set {
            let value = newValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            secret.value = value?.isEmpty == true ? nil : value
        }
    }

    /// The ones that could be used right now.
    public var available: [Brain] {
        Brain.allCases.filter { b in
            switch b {
            case .claude: find("claude") != nil
            case .chatgpt: find("codex") != nil
            case .other: other.isReady
            case .freefall: freefallInstalled()
            }
        }
    }

    public var problem: String? {
        guard !available.contains(current) else { return nil }
        return switch current {
        case .claude: "Claude Code isn't installed on your Mac, so only simple requests work."
        case .chatgpt: "Codex isn't installed on your Mac, so only simple requests work."
        case .other: "The other AI isn't set up. Choose Brain in Tether's menu on your Mac."
        case .freefall: "Freefall isn't installed on your Mac, so only simple requests work."
        }
    }
}
