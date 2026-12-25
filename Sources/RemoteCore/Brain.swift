import Foundation

/// Who does the thinking for everyday requests.
public enum Brain: String, Codable, Sendable, CaseIterable {
    case claude, chatgpt, other
    /// Freefall (github.com/walidboulanouar/freefall), when it's installed on the Mac.
    case freefall

    public var title: String {
        switch self { case .claude: "Claude"; case .chatgpt: "ChatGPT"; case .other: "Another AI"; case .freefall: "Freefall" }
    }
}

/// Another AI, reached the way most of them can be (OpenAI-style chat completions).
public struct OtherAI: Codable, Sendable, Equatable {
    public var address: String, model: String
    public init(address: String, model: String) { self.address = address; self.model = model }

    /// Where requests go; nil if it isn't safe to send a key and your words there.
    public var endpoint: URL? {
        guard let c = URLComponents(string: address.trimmingCharacters(in: .whitespaces)), let host = c.host?.lowercased(), !host.isEmpty, c.user == nil, c.query == nil, c.fragment == nil, let url = c.url,
              c.scheme == "https" || (c.scheme == "http" && ["localhost", "127.0.0.1"].contains(host)) else { return nil }
        return url.appendingPathComponent("chat/completions")
    }
    public var isOnThisMac: Bool { ["localhost", "127.0.0.1"].contains(URLComponents(string: address)?.host ?? "") }
    public var isReady: Bool { endpoint != nil && !model.trimmingCharacters(in: .whitespaces).isEmpty }
}

/// What `tether-brain` is given on stdin. The key is never in arguments or the environment, where other programs could see it.
public struct BrainJob: Codable, Sendable {
    public var ai: OtherAI, key: String?, system: String, prompt: String
    /// The conversation so far is kept here.
    public var session: URL?
    public init(ai: OtherAI, key: String?, system: String, prompt: String, session: URL?) { self.ai = ai; self.key = key; self.system = system; self.prompt = prompt; self.session = session }
}
