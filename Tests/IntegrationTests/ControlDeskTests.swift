import Foundation
import Testing
import RemoteCore
import RemoteClient
import HelperCore

@MainActor @Test(.timeLimit(.minutes(1))) func deskUsesPairedIdentityAndSeparatePermission() async throws {
    let backend = E2EBackend()
    let (server, payload) = try await makeHelper(backend)
    let identity = IdentityKey.generate()
    let store = ConversationStore()
    let client = ClientSession(identity: identity, macs: PairedMacStore(defaults: UserDefaults(suiteName: UUID().uuidString)!), store: store)
    let rule = UUID()
    await server.setDesk { key, request in
        guard key == identity.publicKeyData else { return nil }
        let visible = SharedAccess.load(key).manageRules == true
        let item = DeskRule(id: rule, title: "Mac wakes", detail: "Notify", enabled: request != .toggle(rule, false), lastFire: nil)
        return DeskSnapshot(rules: visible ? [item] : nil, problem: nil, jobs: [rule: .codex], waiting: [rule])
    }
    try #require(try await client.pair(with: payload, deviceName: "Desk"))
    defer { client.disconnect(); SharedAccess.clear(identity.publicKeyData) }
    try #require(await eventually { client.status != nil })
    let token = UUID()
    var snapshot: DeskSnapshot?
    client.onMessage = { message in
        if case .desk(let id, let response) = message, id == token { snapshot = response }
    }
    await client.send(.desk(token, .refresh))
    try #require(await eventually { snapshot?.jobs[rule] == .codex })
    #expect(snapshot?.rules == nil)
    var grant = SharedAccess()
    grant.manageRules = true
    grant.save(identity.publicKeyData)
    await client.send(.desk(token, .create(.wake)))
    try #require(await eventually { snapshot?.rules?.first?.enabled == true })
    await client.send(.desk(token, .toggle(rule, false)))
    try #require(await eventually { snapshot?.rules?.first?.enabled == false })
    SharedAccess.clear(identity.publicKeyData)
    await client.send(.desk(token, .refresh))
    #expect(await eventually { snapshot?.rules == nil })
    #expect(store.cards.isEmpty)
    #expect(backend.runs == 0)
    client.disconnect()
    await server.stop()
}
