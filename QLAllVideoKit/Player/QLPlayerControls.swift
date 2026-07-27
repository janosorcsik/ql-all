import SwiftUI
import VidCore

/// The bottom transport bar.
///
/// One row: play/pause, elapsed, scrubber, duration, then the audio/subtitle
/// picker and the volume control. Track switching lives here rather than in a
/// separate floating chip, because reaching the audio tracks of a Matroska rip is
/// the main reason to prefer this preview over the system's.
struct QLPlayerControls: View {

    @Bindable var viewModel: QuickLookViewModel
    @Binding var isTrackMenuPresented: Bool
    var showsTrackSelector: Bool
    /// Narrow panels drop the duration label and the volume slider rather than
    /// squeezing the scrubber down to nothing.
    var isCompact: Bool

    @State private var seekPosition: Double = 0.0

    var body: some View {
        HStack(spacing: 10) {
            Button {
                viewModel.togglePlayPause()
            } label: {
                Image(systemName: playButtonIcon)
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(viewModel.playbackState == .loading || viewModel.playbackState == .idle)

            Text(
                formatTime(
                    viewModel.isScrubbing ? seekPosition : viewModel.currentTime,
                    duration: viewModel.duration
                )
            )
            .font(.system(size: 11))
            .monospacedDigit()
            .onChange(of: viewModel.currentTime) { _, newValue in
                if !viewModel.isScrubbing {
                    seekPosition = newValue
                }
            }

            if viewModel.duration > 0 && viewModel.duration.isFinite {
                GlassSlider(
                    value: $seekPosition,
                    range: 0...viewModel.duration,
                    tintColor: Self.accent,
                    onChanged: { newValue in
                        if !viewModel.isScrubbing {
                            viewModel.beginScrub()
                        }
                        viewModel.scrub(to: newValue)
                    },
                    onEnded: { _ in
                        viewModel.endScrub()
                    }
                )
                .disabled(viewModel.playbackState == .loading || viewModel.playbackState == .idle)
            } else {
                // Live streams and headerless files have no duration to scrub.
                Capsule()
                    .fill(Color.secondary.opacity(0.2))
                    .frame(height: 4)
            }

            if !isCompact {
                Text(formatTime(viewModel.duration, duration: viewModel.duration))
                    .font(.system(size: 11))
                    .monospacedDigit()
            }

            if showsTrackSelector {
                Divider().frame(height: 18)
                QLTrackSelector(viewModel: viewModel, isMenuPresented: $isTrackMenuPresented)
            }

            Divider().frame(height: 18)
            QLVolumeControl(viewModel: viewModel, isCompact: isCompact)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .hudPanel()
    }

    static let accent = Color(red: 0.31, green: 0.76, blue: 1.0)

    private var playButtonIcon: String {
        if viewModel.playbackState == .finished {
            return "arrow.counterclockwise"
        } else if viewModel.isPlaying {
            return "pause.fill"
        } else {
            return "play.fill"
        }
    }

    /// Width follows the running time, so a three-minute clip is not padded out to
    /// `0:00:00`.
    private func formatTime(_ seconds: Double, duration: Double) -> String {
        guard seconds.isFinite, duration.isFinite else { return "--:--" }
        let totalSeconds = Int(max(0, seconds))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let secs = totalSeconds % 60

        if duration >= 3600 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        } else if duration >= 600 {
            return String(format: "%02d:%02d", minutes, secs)
        } else {
            return String(format: "%d:%02d", minutes, secs)
        }
    }
}
