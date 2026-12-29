import Foundation

/// The one frame that stands for a whole video, shared by the Finder
/// thumbnail and a single-frame contact sheet.
enum RepresentativeFrame {

    /// 10% in (past idents and title cards) but at most 90 s, to avoid spoilers
    /// and long seeks; clips under 10 s get their midpoint.
    static func time(duration: Double) -> Double {
        guard duration.isFinite, duration > 0 else { return 0 }
        if duration < 10 { return duration / 2 }
        return min(duration * 0.1, 90)
    }
}
