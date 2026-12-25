import ActivityKit
import SwiftUI
import WidgetKit

struct JobsWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: JobActivity.self) { context in
            HStack(spacing: 12) {
                logo
                VStack(alignment: .leading, spacing: 4) {
                    Text(heading(context)).font(.headline)
                    Text(context.state.detail).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                if context.state.count == 1, !context.isStale {
                    stop(context.state.request)
                } else { Image(systemName: "chevron.right").foregroundStyle(.secondary) }
            }
            .padding(18)
            .foregroundStyle(.white)
            .activityBackgroundTint(.black)
            .widgetURL(context.state.url)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { logo }
                DynamicIslandExpandedRegion(.trailing) {
                    if context.state.count == 1, !context.isStale { stop(context.state.request) }
                    else { indicator(context) }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading) {
                        Text(heading(context)).font(.headline)
                        Text(context.state.detail).font(.subheadline).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            } compactLeading: {
                logo
            } compactTrailing: {
                indicator(context)
            } minimal: {
                indicator(context)
            }
            .widgetURL(context.state.url)
            .keylineTint(.white)
        }
    }
    private func stop(_ id: UUID) -> some View {
        Button(intent: StopTetherTask(id)) {
            Label("Stop task", systemImage: "stop.fill").labelStyle(.iconOnly)
        }.buttonStyle(.bordered).tint(.white)
    }

    private var logo: some View {
        Image("TetherMark").resizable().scaledToFit().frame(maxWidth: 36, maxHeight: 36).accessibilityLabel("Tether")
    }
    private func heading(_ context: ActivityViewContext<JobActivity>) -> String {
        context.isStale ? "Open Tether to refresh" : context.state.heading
    }
    @ViewBuilder private func indicator(_ context: ActivityViewContext<JobActivity>) -> some View {
        if context.isStale { Image(systemName: "arrow.clockwise") }
        else {
            switch context.state.phase {
            case .waiting: Image(systemName: "questionmark.circle.fill")
            case .running: Text("\(context.state.count)").font(.caption.bold()).monospacedDigit()
            case .done: Image(systemName: "checkmark.circle.fill")
            case .failed: Image(systemName: "exclamationmark.circle.fill")
            case .stopped: Image(systemName: "stop.circle")
            }
        }
    }
}
