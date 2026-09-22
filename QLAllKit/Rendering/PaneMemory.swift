import AppKit

/// Remembers how wide the user dragged a sidebar, across previews.
///
/// Each `.appex` is its own process with its own container, so its
/// `UserDefaults` is private to it — which is exactly right here: the EPUB
/// sidebar and the video strip are different panes with different natural
/// widths. No App Group is needed because nothing is shared across processes.
@MainActor
public enum PaneMemory {

    /// The remembered width for `key`, clamped into `range`, or `fallback`.
    public static func width(for key: String, in range: ClosedRange<CGFloat>,
                             fallback: CGFloat) -> CGFloat {
        let stored = UserDefaults.standard.double(forKey: "pane.\(key).width")
        guard stored > 0 else { return fallback }
        return min(max(CGFloat(stored), range.lowerBound), range.upperBound)
    }

    public static func remember(_ width: CGFloat, for key: String) {
        UserDefaults.standard.set(Double(width), forKey: "pane.\(key).width")
    }

    /// Places the divider at the remembered width once the split has real
    /// size, and writes the width back whenever the user drags it. Call from
    /// `layout()`; returns `true` the first time it placed the divider.
    public static func restore(_ split: NSSplitView, key: String,
                               range: ClosedRange<CGFloat>, fallback: CGFloat) {
        let width = self.width(for: key, in: range, fallback: fallback)
        split.setPosition(width, ofDividerAt: 0)
    }
}
