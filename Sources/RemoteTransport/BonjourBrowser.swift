import Foundation
@preconcurrency import Network

public struct DiscoveredMac: Sendable, Hashable {
    public var name: String
    public var endpoint: NWEndpoint
}

/// Finds Macs running the helper on the local network.
public final class BonjourBrowser: @unchecked Sendable {
    private let browser = NWBrowser(for: .bonjour(type: bonjourServiceType, domain: nil), using: .tcp)
    public let results: AsyncStream<[DiscoveredMac]>
    private let continuation: AsyncStream<[DiscoveredMac]>.Continuation

    public init() {
        (results, continuation) = AsyncStream.makeStream(of: [DiscoveredMac].self, bufferingPolicy: .bufferingNewest(1))
        let cont = continuation
        browser.browseResultsChangedHandler = { results, _ in
            cont.yield(results.compactMap { r in
                if case .service(let name, _, _, _) = r.endpoint { return DiscoveredMac(name: name, endpoint: r.endpoint) }
                return nil
            })
        }
    }

    public func start() { browser.start(queue: .main) }
    public func stop() { browser.cancel(); continuation.finish() }
}
