import Foundation

/// The one frame that stands for a whole video.
///
/// The Finder thumbnail and a contact sheet that has room for a single frame
/// are the same question — "what does this file look like?" — so they share
/// the answer. Two rules used to give two frames: the thumbnail's 10 %, the
/// sheet's midpoint.
enum RepresentativeFrame {

    /// Seconds into the video.
    ///
    /// Two heuristics, blended. VidPreview used 10% in: past idents, past a
    /// series' cold open and title card, into the episode proper. QuickLookVideo
    /// used a flat 60 s: for a two-hour film, 10% is twelve minutes in — deep
    /// enough to spoil, and a long seek on a slow volume. So: 10%, but never
    /// past 90 s; and clips too short for any of that get their midpoint, since
    /// frame 0 of a short clip is almost always black or a fade-in.
    static func time(duration: Double) -> Double {
        guard duration.isFinite, duration > 0 else { return 0 }
        if duration < 10 { return duration / 2 }
        return min(duration * 0.1, 90)
    }
}
