import Foundation

/// Anything a preview owns that must stop when it stops being the visible one.
///
/// `PreviewRegistry` deliberately knows nothing about view controllers — the
/// registry lives in the framework and the controller lives in the extension.
@MainActor
public protocol PreviewPlaybackParticipant: AnyObject {
    /// Stop the clock. Cheap, reversible.
    func suspendPlayback()
    /// Release the decoder, the audio engine, everything. Not reversible.
    func releasePlayback()
}

/// Tracks every live preview in this extension process.
///
/// Quick Look reuses one extension process for a whole Finder selection, so
/// arrowing through a folder of videos leaves several controllers alive at once.
/// Without this, they all play their audio simultaneously.
@MainActor
public final class PreviewRegistry {

    public static let shared = PreviewRegistry()

    private var participants: [ObjectIdentifier: WeakRef] = [:]

    private init() {}

    public func register(_ participant: some PreviewPlaybackParticipant) {
        participants[ObjectIdentifier(participant)] = WeakRef(participant)
    }

    public func unregister(_ participant: some PreviewPlaybackParticipant) {
        participants.removeValue(forKey: ObjectIdentifier(participant))
        prune()
    }

    /// Pauses every other preview. The active one is left alone.
    public func suspendAll(except active: some PreviewPlaybackParticipant) {
        prune()
        let activeID = ObjectIdentifier(active)
        for (id, ref) in participants where id != activeID {
            ref.participant?.suspendPlayback()
        }
    }

    /// Fully tears down every other preview.
    ///
    /// VidPreview only ever paused here, which is why a folder walk would leave a
    /// dozen paused-but-live FFmpeg decoders and audio engines resident in one
    /// process. Only the visible preview needs to be alive.
    public func releaseAll(except active: some PreviewPlaybackParticipant) {
        prune()
        let activeID = ObjectIdentifier(active)
        for (id, ref) in participants where id != activeID {
            ref.participant?.releasePlayback()
        }
    }

    private func prune() {
        participants = participants.filter { $0.value.participant != nil }
    }

    private final class WeakRef {
        weak var participant: (any PreviewPlaybackParticipant)?
        init(_ participant: any PreviewPlaybackParticipant) {
            self.participant = participant
        }
    }
}
