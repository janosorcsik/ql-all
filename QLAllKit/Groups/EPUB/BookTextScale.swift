import Foundation

/// The reader's text size for ⌘− / ⌘+ / ⌘0, shared by EPUB and Mobipocket
/// books and remembered between previews. 1 is the book's own size.
enum BookTextScale {
    static let steps: [CGFloat] = [0.8, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2]
    private static let key = "epub.textScale"

    static var stored: CGFloat {
        let value = CGFloat(UserDefaults.standard.double(forKey: key))
        return steps.contains(value) ? value : 1
    }

    /// The scale after `step` (`-1` smaller, `1` larger, `0` back to 1),
    /// already stored; `nil` when it would not change.
    static func next(after current: CGFloat, step: Int) -> CGFloat? {
        let index = steps.firstIndex(of: current) ?? steps.firstIndex(of: 1) ?? 0
        let target = step == 0 ? steps.firstIndex(of: 1) ?? index : min(max(index + step, 0), steps.count - 1)
        guard steps[target] != current else { return nil }
        UserDefaults.standard.set(Double(steps[target]), forKey: key)
        return steps[target]
    }
}
