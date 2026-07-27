import SwiftUI
import VidCore

/// Mute toggle, plus a slider when there is room for one.
struct QLVolumeControl: View {

    @Bindable var viewModel: QuickLookViewModel
    var isCompact: Bool = false

    var body: some View {
        HStack(spacing: 6) {
            Button {
                viewModel.toggleMute()
            } label: {
                Image(systemName: volumeIcon)
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !isCompact {
                GlassSlider(
                    value: $viewModel.volumeSlider,
                    range: 0...1,
                    tintColor: QLPlayerControls.accent
                )
                .frame(width: 72)
            }
        }
    }

    private var volumeIcon: String {
        if viewModel.volumeSlider == 0 {
            return "speaker.slash.fill"
        } else if viewModel.volumeSlider < 0.33 {
            return "speaker.wave.1.fill"
        } else if viewModel.volumeSlider < 0.67 {
            return "speaker.wave.2.fill"
        } else {
            return "speaker.wave.3.fill"
        }
    }
}
