import Foundation

/// Time per project bucket in an interval (#37).
public struct ProjectTime: Sendable, Equatable {
    public var bucket: ProjectBucket
    public var seconds: TimeInterval

    public init(bucket: ProjectBucket, seconds: TimeInterval) {
        self.bucket = bucket
        self.seconds = seconds
    }
}

public enum ProjectTotals {
    /// The app and web time of `events` inside `interval`, per bucket of
    /// `rules`, longest first (ties: projects by id, then unassigned).
    /// Each event counts only for its part inside `interval`; idle time and
    /// buckets with no time are left out. Overlapping events are counted as
    /// stored; aggregation does not write overlaps.
    public static func compute(
        events: [ActivityEvent], rules: ProjectRuleSet, in interval: DateInterval
    ) -> [ProjectTime] {
        var totals: [ProjectBucket: TimeInterval] = [:]
        for event in events {
            guard let bucket = rules.bucket(for: event) else { continue }
            let start = max(event.startedAt, interval.start)
            let end = min(event.endedAt, interval.end)
            guard end > start else { continue }
            totals[bucket, default: 0] += end.timeIntervalSince(start)
        }
        return totals.map { ProjectTime(bucket: $0.key, seconds: $0.value) }.sorted { lhs, rhs in
            if lhs.seconds != rhs.seconds { return lhs.seconds > rhs.seconds }
            return order(lhs.bucket) < order(rhs.bucket)
        }
    }

    private static func order(_ bucket: ProjectBucket) -> ProjectID {
        switch bucket {
        case let .project(id): id
        case .unassigned: .max
        }
    }
}
