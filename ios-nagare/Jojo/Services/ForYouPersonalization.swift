import Foundation

/// Behavioral signals are based on elapsed playback, never the wall time spent on a page.
nonisolated enum ForYouWatchSignal: String, Sendable {
    case sampled = "sample"
    case engaged = "engaged"
    case completed = "watch"
    case skipped = "skip"

    var weight: Double {
        switch self {
        case .sampled: 3
        case .engaged: 9
        case .completed: 14
        case .skipped: -5
        }
    }

    static func progress(watched: Double, duration: Double) -> Self? {
        guard watched.isFinite, duration.isFinite, duration > 0 else { return nil }
        let sample = min(12, max(2, duration * 0.30))
        let engaged = min(40, max(sample + 1, duration * 0.65))
        if watched >= engaged { return .engaged }
        if watched >= sample { return .sampled }
        return nil
    }

    static func isQuickSkip(watched: Double, duration: Double, playedSuccessfully: Bool) -> Bool {
        guard playedSuccessfully, watched.isFinite, duration.isFinite, duration > 0 else { return false }
        return watched >= 0.75 && watched < min(3, max(1.5, duration * 0.20))
    }
}

/// Preserve the leading recommendations. Each fifth spot can try a different topic from
/// the learner's recent favorites, provided it has suitable, unseen content.
nonisolated enum ForYouPersonalization {
    static func nextIndex<Item>(
        in remaining: [Item],
        after placed: [Item],
        category: (Item) -> String,
        creator: (Item) -> String,
        discovery: (Item) -> Bool
    ) -> Int {
        let previous = placed.last
        if (placed.count + 1).isMultiple(of: 5),
           let previous,
           let diverse = remaining.prefix(16).firstIndex(where: {
               discovery($0) && category($0) != category(previous) && creator($0) != creator(previous)
           }) {
            return diverse
        }
        guard placed.count >= 2, let previous, let leading = remaining.first else { return 0 }
        let beforePrevious = placed[placed.count - 2]
        let repeatedCategory = category(previous) == category(beforePrevious) && category(leading) == category(previous)
        let repeatedCreator = creator(previous) == creator(beforePrevious) && creator(leading) == creator(previous)
        guard repeatedCategory || repeatedCreator else { return 0 }
        return remaining.prefix(16).firstIndex {
            (!repeatedCategory || category($0) != category(previous))
                && (!repeatedCreator || creator($0) != creator(previous))
        } ?? 0
    }
}
