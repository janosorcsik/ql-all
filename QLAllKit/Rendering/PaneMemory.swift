import AppKit

/// Sidebar widths across previews. Each `.appex` has its own `UserDefaults`,
/// which is fine: no App Group needed.
@MainActor
public enum PaneMemory {

    public static func width(for key: String, in range: ClosedRange<CGFloat>,
                             fallback: CGFloat) -> CGFloat {
        let stored = UserDefaults.standard.double(forKey: "pane.\(key).width")
        guard stored > 0 else { return fallback }
        return min(max(CGFloat(stored), range.lowerBound), range.upperBound)
    }

    public static func remember(_ width: CGFloat, for key: String) {
        UserDefaults.standard.set(Double(width), forKey: "pane.\(key).width")
    }

    /// Call once the split has real size; the caller saves drags via `remember`.
    public static func restore(_ split: NSSplitView, key: String,
                               range: ClosedRange<CGFloat>, fallback: CGFloat) {
        let width = self.width(for: key, in: range, fallback: fallback)
        split.setPosition(width, ofDividerAt: 0)
    }
}
