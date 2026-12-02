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
                } footer: {
                    if day.sessions.contains(where: { !$0.presence.isEmpty }) {
                        Text(Self.presenceNote)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    /// Says what the camera markers can and cannot show (#33).
    static let presenceNote = "Camera checks: ● a face was in view, ○ no face was detected. "
        + "The face may not be yours and does not show you were working; time between checks is unknown."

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
                if !session.presence.isEmpty {
                    PresenceMarkers(samples: session.presence, presentCount: session.presentCount)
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

/// One marker per camera check in a session (#33): filled when a face was
/// in view, hollow when no face was detected (not proof no one was there).
/// Shows the time and the flag only. Long sessions show the latest
/// ``maxMarkers`` checks; the count covers them all.
private struct PresenceMarkers: View {
    static let maxMarkers = 16
    let samples: [PresenceSample]
    let presentCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 2) {
                if samples.count > Self.maxMarkers { Text("…").font(.caption2) }
                ForEach(Array(samples.suffix(Self.maxMarkers).enumerated()), id: \.offset) { _, sample in
                    Image(systemName: sample.isPresent ? "circle.fill" : "circle")
                        .font(.system(size: 8))
                        .padding(2)
                        .contentShape(Rectangle())
                        .help(label(sample))
                }
            }
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
            Text(summary)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var summary: String {
        let checks = samples.count == 1 ? "1 camera check" : "\(samples.count) camera checks"
        return "Face in view at \(presentCount) of \(checks)"
    }

    private func label(_ sample: PresenceSample) -> String {
        let time = sample.sampledAt.formatted(date: .omitted, time: .shortened)
        return sample.isPresent ? "\(time): a face was in view" : "\(time): no face detected"
    }
}
