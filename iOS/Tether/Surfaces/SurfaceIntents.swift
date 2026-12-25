import AppIntents
import Foundation

enum TetherDestination: String, AppEnum {
    case talk, screen, jobs, status
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Tether destination"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .talk: "Talk hands-free", .screen: "View Mac screen", .jobs: "Activity", .status: "Mac status"
    ]
    var title: String { switch self {
    case .talk: "Talk"
    case .screen: "Screen"
    case .jobs: "Activity"
    case .status: "Status"
    }}
    var symbol: String { switch self {
    case .talk: "waveform"
    case .screen: "macbook"
    case .jobs: "clock.arrow.circlepath"
    case .status: "antenna.radiowaves.left.and.right"
    }}
}

/// Only authenticated, foreground intents can start a voice session or open the screen.
/// The app and extension both register the action. Its work runs in the app process.
struct ShowTetherIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Tether"
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static var supportedModes: IntentModes { .foreground(.immediate) }
    @Parameter(title: "Destination", default: .talk) var destination: TetherDestination
    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$destination) in Tether") }
    init() {}
    init(_ screen: TetherDestination) { destination = screen }

    @MainActor func perform() async throws -> some IntentResult {
        #if !TETHER_WIDGETS
        SurfaceLaunch.shared.open(destination)
        #endif
        return .result()
    }
}

/// Cancellation is constrained to the exact active request. Never fall back
/// to cancelling another job if the UI is out of date.
struct StopTetherTask: LiveActivityIntent {
    static let title: LocalizedStringResource = "Stop Tether task"
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static let isDiscoverable = false
    @Parameter(title: "Request identifier") var requestID: String
    init() {}
    init(_ request: UUID) { requestID = request.uuidString }

    @MainActor func perform() async throws -> some IntentResult {
        #if !TETHER_WIDGETS
        let model = AppModel.shared
        if let id = UUID(uuidString: requestID), model.store.running.contains(id),
           await model.waitUntilConnected(), model.store.running.contains(id) {
            await model.session.cancel(id)
        }
        #endif
        return .result()
    }
}
