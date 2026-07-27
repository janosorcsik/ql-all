import Foundation
import Observation
import QLAllKit
import SwiftUI
import VidCore

/// Thin, observable wrapper around VidCore's `MediaPlayer`.
///
/// Ported wholesale from the VidPreview project — that player is the reference
/// implementation for VidCore playback inside a Quick Look extension, and the
/// hand-rolled dual-lane player this replaces never matched it.
///
/// Almost everything here is a passthrough. The two pieces of real logic are the
/// logarithmic volume curve (a linear gain slider spends 90% of its travel in the
/// bottom 10% of perceived loudness) and the scrub rate limiter, which keeps a
/// fast drag from queueing hundreds of seeks and starving the decoder.
@Observable
@MainActor
public final class QuickLookViewModel {

    /// The VidCore engine. Created eagerly so the view can bind before the file
    /// has loaded.
    public let player = MediaPlayer(buffers: .auto)

    private let url: URL

    public var isScrubbing: Bool = false

    /// Set when the *user* pauses, as opposed to the window being occluded.
    /// Re-activating a preview must not override a deliberate pause.
    public private(set) var userManuallyPaused: Bool = false

    private var scrubbingTask: Task<Void, Never>?
    private var scrubFlushTask: Task<Void, Never>?
    private var pendingScrubTime: Double?
    private var lastScrubInputTime: Double?
    private var lastScrubInputTimestamp: TimeInterval?
    private var lastScrubDispatchTimestamp: TimeInterval?

    private var preMuteVolumeSlider: Double = 1.0
    private static let minVolumeDb: Double = -50.0

    public init(url: URL) {
        self.url = url
    }

    // MARK: - Passthrough state

    public var playbackState: PlaybackState { player.state }
    public var currentFrame: VideoFrame? { player.currentFrame }
    public var duration: Double { player.duration }
    public var videoInfo: VideoInfo? { player.videoInfo }
    public var isPlaying: Bool { player.isPlaying }

    /// Read-only by design: seeking goes through `scrub(to:)` so the rate limiter
    /// stays in charge.
    public var currentTime: Double {
        get { player.currentTime }
        set { _ = newValue }
    }

    public var volume: Double {
        get { player.volume }
        set { player.volume = newValue }
    }

    public var audioTracks: [AudioTrackInfo] { player.audioTracks }
    public var subtitleTracks: [SubtitleTrackInfo] { player.subtitleTracks }

    /// Flattened metadata for the info capsule, built once the header is in.
    ///
    /// `VidCore.VideoInfo` already carries everything except the bitrate, which
    /// `VideoDocument` derives from the file size — so this needs no second probe
    /// and nothing blocks the main thread.
    public private(set) var document: VideoDocument?

    // MARK: - Volume

    /// The 0…1 value the slider binds to.
    ///
    /// Loudness is logarithmic, so a linear gain slider feels broken: everything
    /// above the halfway point sounds the same. This maps the travel onto a
    /// −50 dB…0 dB range instead.
    public var volumeSlider: Double {
        get { Self.sliderValue(fromGain: player.volume) }
        set { player.volume = Self.gain(fromSlider: newValue) }
    }

    public func toggleMute() {
        if volume > 0 {
            preMuteVolumeSlider = volumeSlider
            volume = 0
        } else {
            let restore = preMuteVolumeSlider > 0 ? preMuteVolumeSlider : 1.0
            volumeSlider = restore
        }
    }

    private static func gain(fromSlider value: Double) -> Double {
        let clamped = max(0.0, min(value, 1.0))
        if clamped == 0 { return 0 }
        let db = minVolumeDb + (0 - minVolumeDb) * clamped
        return pow(10.0, db / 20.0)
    }

    private static func sliderValue(fromGain gain: Double) -> Double {
        let clamped = max(0.0, min(gain, 1.0))
        if clamped == 0 { return 0 }
        let db = 20.0 * log10(clamped)
        let slider = (db - minVolumeDb) / (0 - minVolumeDb)
        return max(0.0, min(slider, 1.0))
    }

    // MARK: - Loading and transport

    public func loadVideo() async {
        do {
            try await player.load(url: url)
            if let info = player.videoInfo {
                let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
                let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
                document = VideoDocument(url: url, info: info, fileSize: size)
            }
        } catch {
            QLAllLog.preview(.video)
                .error("failed to load video: \(error.localizedDescription, privacy: .public)")
        }
    }

    public func play(manually: Bool = false) {
        if manually { userManuallyPaused = false }
        player.play()
    }

    public func pause(manually: Bool = false) {
        if manually { userManuallyPaused = true }
        player.pause()
    }

    public func togglePlayPause() {
        if isPlaying { pause(manually: true) } else { play(manually: true) }
    }

    // MARK: - Scrubbing

    public func beginScrub() {
        guard !isScrubbing else { return }
        isScrubbing = true
        resetScrubRateLimiterState()
        let previous = scrubbingTask
        scrubbingTask = Task { @MainActor in
            _ = await previous?.result
            await player.beginScrub()
        }
    }

    /// Rate-limited seek.
    ///
    /// A drag emits events far faster than the decoder can service them. Rather
    /// than drop to a fixed interval — which makes a slow, careful scrub feel
    /// laggy — the interval scales with how fast the thumb is actually moving.
    public func scrub(to time: Double) {
        let now = Date.timeIntervalSinceReferenceDate
        let velocity = scrubVelocity(for: time, at: now)
        let minInterval = minimumScrubDispatchInterval(for: velocity)

        pendingScrubTime = time
        lastScrubInputTime = time
        lastScrubInputTimestamp = now

        let elapsedSinceLastDispatch = lastScrubDispatchTimestamp.map { now - $0 } ?? .infinity
        if elapsedSinceLastDispatch >= minInterval {
            flushPendingScrub(at: now)
        } else {
            schedulePendingScrubFlush(after: minInterval - elapsedSinceLastDispatch)
        }
    }

    public func endScrub() {
        scrubFlushTask?.cancel()
        flushPendingScrub(at: Date.timeIntervalSinceReferenceDate)

        let previous = scrubbingTask
        scrubbingTask = Task { @MainActor in
            _ = await previous?.result
            await player.endScrub()
            isScrubbing = false
            resetScrubRateLimiterState()
        }
    }

    private func minimumScrubDispatchInterval(for velocity: Double) -> TimeInterval {
        if velocity <= 1.25 { return 0 }
        if velocity <= 5 { return 1.0 / 120.0 }
        if velocity <= 20 { return 1.0 / 60.0 }
        if velocity <= 60 { return 1.0 / 30.0 }
        return 1.0 / 15.0
    }

    private func scrubVelocity(for targetTime: Double, at timestamp: TimeInterval) -> Double {
        guard let previousTime = lastScrubInputTime,
              let previousTimestamp = lastScrubInputTimestamp
        else { return 0 }
        let deltaTimestamp = timestamp - previousTimestamp
        guard deltaTimestamp > 0.0005 else { return .infinity }
        return abs(targetTime - previousTime) / deltaTimestamp
    }

    private func flushPendingScrub(at timestamp: TimeInterval) {
        guard let target = pendingScrubTime else { return }
        pendingScrubTime = nil
        scrubFlushTask?.cancel()
        scrubFlushTask = nil
        lastScrubDispatchTimestamp = timestamp
        let previous = scrubbingTask
        scrubbingTask = Task { @MainActor in
            _ = await previous?.result
            await player.scrub(to: target)
        }
    }

    private func schedulePendingScrubFlush(after delay: TimeInterval) {
        scrubFlushTask?.cancel()
        guard delay > 0 else {
            flushPendingScrub(at: Date.timeIntervalSinceReferenceDate)
            return
        }
        scrubFlushTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            flushPendingScrub(at: Date.timeIntervalSinceReferenceDate)
        }
    }

    private func resetScrubRateLimiterState() {
        scrubFlushTask?.cancel()
        scrubFlushTask = nil
        pendingScrubTime = nil
        lastScrubInputTime = nil
        lastScrubInputTimestamp = nil
        lastScrubDispatchTimestamp = nil
    }

    // MARK: - Track selection

    public var selectedAudioTrackIndex: Int {
        get { player.selectedAudioTrackIndex }
        set { Task { await player.selectAudioTrack(at: newValue) } }
    }

    public var selectedSubtitleTrackIndex: Int {
        get { player.selectedSubtitleTrackIndex }
        set { Task { await player.selectSubtitleTrack(at: newValue) } }
    }

    public func selectAudioTrack(at index: Int) async {
        await player.selectAudioTrack(at: index)
    }

    public func selectSubtitleTrack(at index: Int) async {
        await player.selectSubtitleTrack(at: index)
    }

    // MARK: - Cleanup

    /// Tears the engine down **synchronously**.
    ///
    /// This is the whole ballgame for the "audio keeps playing after you dismiss
    /// the panel" bug. `pause()` only stops the clock — the decoder, the packet
    /// queue, the audio engine and the display link all stay alive. Only
    /// `closeSync()` actually releases them, and it has to be synchronous because
    /// by the time the panel is going away there is no guarantee an async task
    /// will ever get scheduled.
    public nonisolated func cleanupSync() {
        player.cancelAllTasks()
        player.closeSync()
    }

    deinit {
        cleanupSync()
    }
}
