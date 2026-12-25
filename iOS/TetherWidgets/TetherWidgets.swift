import AppIntents
import SwiftUI
import WidgetKit

@main
struct TetherWidgets: WidgetBundle {
    var body: some Widget {
        LaunchWidget()
        TalkControl()
        JobsWidget()
    }
}

private struct LaunchEntry: TimelineEntry {
    let date = Date()
    let destination: TetherDestination
    var snapshot: WidgetSnapshot? = nil
}

private struct ConfigureLaunch: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Choose a Tether action"
    @Parameter(title: "Primary action", default: .talk) var destination: TetherDestination
}

private struct LaunchProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> LaunchEntry { .init(destination: .talk) }
    func snapshot(for configuration: ConfigureLaunch, in context: Context) async -> LaunchEntry {
        .init(destination: configuration.destination)
    }
    func timeline(for configuration: ConfigureLaunch, in context: Context) async -> Timeline<LaunchEntry> {
        Timeline(entries: [.init(destination: configuration.destination, snapshot: WidgetSnapshot.read())], policy: .after(Date().addingTimeInterval(900)))
    }
}

private struct LaunchWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "TetherLaunch", intent: ConfigureLaunch.self, provider: LaunchProvider()) { entry in
            LaunchView(primary: entry.destination, snapshot: entry.snapshot)
                .containerBackground(.black, for: .widget)
        }
        .configurationDisplayName("Tether shortcuts")
        .description("Choose Talk, Screen, Activity or Mac status.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
    }
}

private struct LaunchView: View {
    let primary: TetherDestination
    let snapshot: WidgetSnapshot?
    @Environment(\.widgetFamily) private var family
    var body: some View {
        if family == .accessoryCircular || family == .accessoryRectangular {
            Button(intent: ShowTetherIntent(primary)) {
                if family == .accessoryCircular {
                    Image(systemName: primary.symbol).font(.title3).frame(maxWidth: .infinity, maxHeight: .infinity).background(AccessoryWidgetBackground())
                } else {
                    Label("Tether · " + primary.title, systemImage: primary.symbol).font(.headline)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Tether " + primary.title)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    Image("TetherMark").resizable().scaledToFit().frame(width: 30, height: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        if let snapshot {
                            Text(snapshot.summary).font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.7)
                            Text("As of \(snapshot.checked, style: .time)").font(.caption2).foregroundStyle(.secondary)
                        } else { Text("Tether").font(.headline) }
                    }.privacySensitive()
                }
                Spacer(minLength: 0)
                HStack(spacing: 8) {
                    action(primary, primary: true)
                    if family == .systemMedium {
                        ForEach(TetherDestination.allCases.filter { $0 != primary }, id: \.self) { action($0, primary: false) }
                    }
                }
            }
            .foregroundStyle(.white)
        }
    }

    private func action(_ target: TetherDestination, primary: Bool) -> some View {
        Button(intent: ShowTetherIntent(target)) {
            VStack(spacing: 6) {
                Image(systemName: target.symbol).font(.title3)
                Text(target.title).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity, minHeight: 54)
            .foregroundStyle(primary ? .black : .white)
            .background(primary ? Color.white : Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 18))
        }.buttonStyle(.plain)
    }
}

private struct TalkControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "TetherTalkControl") {
            ControlWidgetButton(action: ShowTetherIntent(.talk)) {
                Label("Talk to Tether", systemImage: "waveform")
            }
        }
        .displayName("Talk to Tether")
        .description("Open Tether for hands-free voice control.")
    }
}
