import Foundation
import QLAllKit

/// Which frames a contact sheet shows, decided before any decoding happens.
public struct ContactSheetPlan: Sendable, Equatable {

    public struct Slot: Sendable, Equatable {
        /// Where the frame is grabbed.
        public let time: Double
        /// Chapter title, when the slot comes from a chapter marker.
        public let title: String?
    }

    public let slots: [Slot]
    public let fromChapters: Bool

    /// Ceiling on frames. QuickLookVideo uses 12: a sidebar of twelve is a
    /// glance, and twelve seeks stay quick.
    public static let maximumSlots = 12

    /// Chapters when the container has enough of them, an even spread otherwise.
    ///
    /// "Enough" means at least as many as the even spread would produce: a
    /// two-hour film with three chapter marks would otherwise get three frames
    /// where the spread gives twelve. Chapters are a better *choice* of frames,
    /// not a licence to show fewer of them.
    ///
    /// Chapter starts are nudged forward a little: the first frame of a
    /// chapter is routinely a black card or a title, and a few seconds in
    /// shows what the chapter is actually about. The nudge is capped at a
    /// quarter of the chapter so short chapters are not skipped over.
    public static func make(duration: Double, chapters: [VideoChapter]) -> ContactSheetPlan {
        // A chapter start is a header value; one that is negative, NaN or
        // centuries long is a broken file, not a chapter.
        let usable = chapters.filter { chapter in
            guard chapter.start.plausibleSeconds != nil else { return false }
            return duration <= 0 || chapter.start < duration
        }
        let count = evenCount(duration: duration)

        if usable.count >= max(2, count) {
            let picked = thin(usable, to: maximumSlots)
            let slots = picked.map { chapter -> Slot in
                let length = max(0, chapter.end - chapter.start)
                let nudge = min(3, length * 0.25)
                return Slot(time: chapter.start + nudge, title: chapter.title)
            }
            return ContactSheetPlan(slots: slots, fromChapters: true)
        }

        let slots = (0..<count).map { index -> Slot in
            // One frame is the Finder thumbnail's frame, so the preview and the
            // icon agree. Several: the centre of each of `count` equal buckets,
            // never frame 0, never the credits, an even spread at any count.
            let time = count == 1
                ? RepresentativeFrame.time(duration: duration)
                : duration * (Double(index) + 0.5) / Double(count)
            // The few chapters there are still name the frame that falls
            // inside them; the view shows a title whenever a slot has one.
            let chapter = usable.last { $0.start <= time }
            return Slot(time: time, title: chapter?.title)
        }
        return ContactSheetPlan(slots: slots, fromChapters: false)
    }

    /// One frame per minute minus one, at most twelve, at least one.
    /// A three-minute clip gets two, a 13-minute one twelve.
    static func evenCount(duration: Double) -> Int {
        guard duration.isFinite, duration > 60 else { return 1 }
        return min(maximumSlots, max(1, Int(duration / 60) - 1))
    }

    /// Keeps every Nth chapter so the count fits, always including the first.
    static func thin(_ chapters: [VideoChapter], to limit: Int) -> [VideoChapter] {
        guard chapters.count > limit else { return chapters }
        let step = Double(chapters.count) / Double(limit)
        return (0..<limit).map { chapters[Int(Double($0) * step)] }
    }
}
