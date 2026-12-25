import Testing
import Foundation
import CryptoKit
import RemoteCore
@testable import HelperCore

@Test func jobPushFiltersContent() async throws {
    let id = UUID()
    #expect(JobPushEvent(.answer(id: id, seq: 1, text: "x", status: .cancelled)) == nil)
    #expect(JobPushEvent(.partial(id: id, seq: 2, text: "private")) == nil)
    #expect(JobAlertDestination(token: "00/../", sandbox: true) == nil)
    let destination = try #require(JobAlertDestination(token: "aa86", sandbox: true))
    let event = try #require(JobPushEvent(.question(id: id, seq: 3, questionId: "private", kind: .confirm, text: "private", detail: "private", options: [])))
    let provider = JobPushProvider(team: "TEAM", keyID: "KEY", signingKey: .init())
    let req = try await provider.request(event, to: destination, now: Date())
    #expect(req.value(forHTTPHeaderField: "apns-topic") == "io.tethermac.app")
    #expect(req.url?.host == "api.sandbox.push.apple.com")
    #expect(req.value(forHTTPHeaderField: "apns-collapse-id") == id.uuidString)
    let body = String(decoding: try #require(req.httpBody), as: UTF8.self)
    #expect(body.contains(id.uuidString))
    #expect(!body.contains("private"))
}

@Test func jobPushUsesLocalBundleID() async throws {
    let topic = "com.example.demo-app"
    #expect(JobPushProvider.validTopic(topic))
    for invalid in ["", ".example", "com..app", "com.app.", "app\r\nother", "app/sub"] {
        #expect(!JobPushProvider.validTopic(invalid))
    }
    let provider = JobPushProvider(team: "TEAM", keyID: "KEY", signingKey: .init(), topic: topic)
    let destination = try #require(JobAlertDestination(token: "aa86", sandbox: false))
    let event = try #require(JobPushEvent(.answer(id: UUID(), seq: 1, text: "private", status: .done)))
    let req = try await provider.request(event, to: destination, now: Date())
    #expect(req.value(forHTTPHeaderField: "apns-topic") == topic)
    #expect(req.url?.host == "api.push.apple.com")
}
