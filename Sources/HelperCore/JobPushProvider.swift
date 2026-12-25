import Foundation
import CryptoKit
import RemoteCore

struct JobAlertDestination: Equatable, Sendable {
    let token: String
    let sandbox: Bool
    init?(token: String, sandbox: Bool) {
        guard (2...512).contains(token.utf8.count), token.utf8.count.isMultiple(of: 2),
              token.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        self.token = token
        self.sandbox = sandbox
    }
}

/// Strip all chat content before crossing the APNs boundary.
struct JobPushEvent: Sendable {
    let id: UUID
    let title: String
    init?(_ message: ServerMessage) {
        switch message {
        case .question(let id, _, _, _, _, _, _):
            self.id = id
            title = "Your Mac needs you"
        case .answer(let id, _, _, let status) where status != .cancelled:
            self.id = id
            title = status == .done ? "Tether finished a task" : "Tether needs attention"
        default: return nil
        }
    }
}

/// Optional provider for a developer's own Mac. Never bundle or distribute a provider key.
actor JobPushProvider {
    private let team: String
    private let topic: String
    private let keyID: String
    private let signingKey: P256.Signing.PrivateKey
    private var cached: (at: Date, value: String)?
    private let session = URLSession(configuration: .ephemeral)

    init(team: String, keyID: String, signingKey: P256.Signing.PrivateKey, topic: String = "io.tethermac.app") {
        self.topic = topic
        self.team = team
        self.keyID = keyID
        self.signingKey = signingKey
    }

    static func configured() -> JobPushProvider? {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["TETHER_APNS_KEY_FILE"], let id = env["TETHER_APNS_KEY_ID"],
              let team = env["TETHER_APNS_TEAM_ID"],
              let pem = try? String(contentsOfFile: path, encoding: .utf8),
              let key = try? P256.Signing.PrivateKey(pemRepresentation: pem) else { return nil }
        let topic = env["TETHER_APNS_TOPIC"] ?? "io.tethermac.app"
        guard validTopic(topic) else { return nil }
        return .init(team: team, keyID: id, signingKey: key, topic: topic)
    }

    // A fork must use its own app identifier, never a topic sent by the phone.
    static func validTopic(_ topic: String) -> Bool {
        !topic.isEmpty && topic.utf8.count <= 255 &&
        topic.split(separator: ".", omittingEmptySubsequences: false).allSatisfy {
            !$0.isEmpty && $0.utf8.allSatisfy { byte in
                (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte) || byte == 45
            }
        }
    }

    private func bearer(now: Date) throws -> String {
        if let cached, (0..<3000).contains(now.timeIntervalSince(cached.at)) { return cached.value }
        func encode(_ data: Data) -> String {
            data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        }
        let header = try encode(JSONSerialization.data(withJSONObject: ["alg": "ES256", "kid": keyID]))
        let claims = try encode(JSONSerialization.data(withJSONObject: ["iss": team, "iat": Int(now.timeIntervalSince1970)]))
        let input = header + "." + claims
        let value = try input + "." + encode(signingKey.signature(for: Data(input.utf8)).rawRepresentation)
        cached = (now, value)
        return value
    }

    func request(_ event: JobPushEvent, to device: JobAlertDestination, now: Date) throws -> URLRequest {
        let host = device.sandbox ? "api.sandbox.push.apple.com" : "api.push.apple.com"
        let id = event.id.uuidString
        var request = URLRequest(url: URL(string: "https://\(host)/3/device/\(device.token)")!, timeoutInterval: 12)
        request.httpMethod = "POST"
        request.setValue("bearer " + (try bearer(now: now)), forHTTPHeaderField: "authorization")
        request.setValue(topic, forHTTPHeaderField: "apns-topic")
        request.setValue("alert", forHTTPHeaderField: "apns-push-type")
        request.setValue(id, forHTTPHeaderField: "apns-collapse-id")
        request.setValue("0", forHTTPHeaderField: "apns-expiration")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "aps": ["alert": ["title": event.title, "body": "Open Tether to review this request."],
                    "thread-id": "tether-jobs", "sound": "default"], "request": id
        ])
        return request
    }

    func deliver(_ event: JobPushEvent, to device: JobAlertDestination) async -> Bool {
        do {
            let (_, response) = try await session.data(for: request(event, to: device, now: Date()))
            return (response as? HTTPURLResponse)?.statusCode == 200
        } catch { return false }
    }
}
