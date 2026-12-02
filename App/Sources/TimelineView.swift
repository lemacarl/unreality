import SwiftUI
import UnrealityCore

/// The day timeline window: stored sessions of one local day and the gaps
/// between them. All logic lives in `TimelineModel`; this view only renders
/// its state. It shows only what is already stored (excluded apps never
/// are) and records nothing.
struct TimelineView: View {
    static let windowID = "timeline"
    let model: TimelineModel

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(12)
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 420, minHeight: 360)
        .task { await model.showToday().value }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            model.clockDidChange()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
            model.clockDidChange()
        }
    }

    private var header: some View {
        HStack {
            Button { model.showPreviousDay() } label: { Image(systemName: "chevron.left") }
                .accessibilityLabel("Previous day")
            Text(model.selectedDay.start, format: .dateTime.weekday(.wide).day().month(.wide).year())
                .font(.headline)
            Button { model.showNextDay() } label: { Image(systemName: "chevron.right") }
                .accessibilityLabel("Next day")
                .disabled(!model.canShowNextDay)
            Spacer()
            Button("Today") { model.showToday() }
                .disabled(model.isToday)
            Button { model.reload() } label: { Image(systemName: "arrow.clockwise") }
                .accessibilityLabel("Reload")
        }
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .loading:
            ProgressView()
        case .failed:
            VStack(spacing: 8) {
                Text("The timeline could not be loaded.")
                Button("Try Again") { model.reload() }
            }
        case let .loaded(day) where day.isEmpty:
            Text("No activity recorded on this day.")
                .foregroundStyle(.secondary)
        case let .loaded(day):
            List {
                Section {
                    ForEach(Array(day.entries.enumerated()), id: \.offset) { _, entry in
                        TimelineEntryRow(entry: entry)
                    }
                } header: {
                    Text("Tracked: \(Self.duration(day.trackedDuration))")
                }
            }
        }
    }

    static func duration(_ seconds: TimeInterval) -> String {
        Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }
}

private struct TimelineEntryRow: View {
    let entry: TimelineEntry

    var body: some View {
        switch entry {
        case let .gap(interval):
            Text("Not tracked · \(TimelineView.duration(interval.duration))")
                .font(.caption)
                .foregroundStyle(.secondary)
        case let .session(session):
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(timeRange(session))
                        .font(.body.monospacedDigit())
                    Spacer()
                    Text(TimelineView.duration(session.interval.duration))
                        .foregroundStyle(.secondary)
                }
                ForEach(session.apps.prefix(3), id: \.bundleID) { usage in
                    Text("\(usage.bundleID) · \(TimelineView.duration(usage.duration))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func timeRange(_ session: TimelineSession) -> String {
        let start = session.interval.start.formatted(date: .omitted, time: .shortened)
        let end = session.interval.end.formatted(date: .omitted, time: .shortened)
        let before = session.continuesFromPreviousDay ? "… " : ""
        let after = session.continuesToNextDay ? " …" : session.isOpen ? " (ongoing)" : ""
        return "\(before)\(start) – \(end)\(after)"
    }
}
