import Foundation
import QLAllKit

/// Which frames a contact sheet shows, decided before any decoding happens.
public struct ContactSheetPlan: Sendable, Equatable {

    public struct Slot: Sendable, Equatable {
        public let time: Double
        public let title: String?
        /// The chapter's own 1-based number, not the slot's position after thinning.
        public let chapterNumber: Int?
    }

    public let slots: [Slot]
    public let fromChapters: Bool
    /// Before thinning; zero for an even spread.
    public let chapterCount: Int

    public static let maximumSlots = 12

    /// Chapters when there are at least as many as the even spread would
    /// produce, an even spread otherwise.
    ///
    /// Chapter starts are nudged a few seconds in (capped at a quarter of the
    /// chapter) to skip the black card or title that usually opens them.
    public static func make(duration: Double, chapters: [VideoChapter]) -> ContactSheetPlan {
        // Chapter starts are header values and may be garbage.
        let usable = chapters.filter { chapter in
            guard chapter.start.plausibleSeconds != nil else { return false }
            return duration <= 0 || chapter.start < duration
        }
        let count = evenCount(duration: duration)

        if usable.count >= max(2, count) {
            let slots = thin(count: usable.count, to: maximumSlots).map { index -> Slot in
                let chapter = usable[index]
                let length = max(0, chapter.end - chapter.start)
                let nudge = min(3, length * 0.25)
                return Slot(time: chapter.start + nudge, title: chapter.title, chapterNumber: index + 1)
            }
            return ContactSheetPlan(slots: slots, fromChapters: true, chapterCount: usable.count)
        }

        let slots = (0..<count).map { index -> Slot in
            // A single frame matches the Finder thumbnail; several sit at bucket centres.
            let time = count == 1
                ? RepresentativeFrame.time(duration: duration)
                : duration * (Double(index) + 0.5) / Double(count)
            let chapter = usable.last { $0.start <= time }
            return Slot(time: time, title: chapter?.title, chapterNumber: nil)
        }
        return ContactSheetPlan(slots: slots, fromChapters: false, chapterCount: 0)
    }

    /// One frame per minute minus one, clamped to 1...12.
    static func evenCount(duration: Double) -> Int {
        guard duration.isFinite, duration > 60 else { return 1 }
        return min(maximumSlots, max(1, Int(duration / 60) - 1))
    }

    /// Indices of every Nth chapter, always including the first.
    static func thin(count: Int, to limit: Int) -> [Int] {
        guard count > limit else { return Array(0..<count) }
        let step = Double(count) / Double(limit)
        return (0..<limit).map { Int(Double($0) * step) }
    }
}
