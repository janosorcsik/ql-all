import SwiftUI
import VidCore

/// The whole preview: VidCore's renderer with QLAll's chrome layered over it.
///
/// Layout follows the shape people liked before the VidPreview port: one HUD
/// transport bar along the bottom carrying playback *and* the audio/subtitle
/// pickers, and a metadata capsule pinned to the top-right corner. Nothing is
/// tucked into a context menu.
///
/// Both pieces fade in on hover, stay for two seconds after a play/pause, hold
/// while the track menu is open, and stick permanently once playback finishes.
public struct QuickLookPlayerView: View {

    @Bindable var viewModel: QuickLookViewModel

    @State private var isHovering = false
    @State private var forceShowControls = false
    @State private var hideTask: Task<Void, Never>?
    @State private var isTrackMenuVisible = false

    public init(viewModel: QuickLookViewModel) {
        self.viewModel = viewModel
    }

    private var shouldShowControls: Bool {
        isHovering || forceShowControls || isTrackMenuVisible
            || viewModel.playbackState == .finished
    }

    public var body: some View {
        VidPlayer(player: viewModel.player, allowsDebugMenu: true) {
            GeometryReader { proxy in
                VStack(spacing: 0) {
                    HStack {
                        Spacer(minLength: 0)
                        // Below roughly a quarter-screen the capsule would cover
                        // the picture it is describing, so it simply is not there.
                        if let document = viewModel.document, proxy.size.width >= 420 {
                            VideoInfoBar(document: document)
                        }
                    }
                    .padding(10)
                    .opacity(shouldShowControls ? 1 : 0)

                    Spacer(minLength: 0)

                    QLPlayerControls(
                        viewModel: viewModel,
                        isTrackMenuPresented: $isTrackMenuVisible,
                        showsTrackSelector: hasSelectableTracks,
                        isCompact: proxy.size.width < 520
                    )
                    .padding(10)
                    .opacity(shouldShowControls ? 1 : 0)
                }
            }
        }
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.2)) {
                isHovering = hovering
            }
        }
        .onChange(of: viewModel.isPlaying) { _, _ in
            showControlsTemporarily()
        }
        .onChange(of: viewModel.playbackState) { _, newState in
            if newState == .finished {
                withAnimation(.easeInOut(duration: 0.3)) {
                    forceShowControls = true
                }
            }
        }
    }

    private var hasSelectableTracks: Bool {
        viewModel.audioTracks.count > 1 || !viewModel.subtitleTracks.isEmpty
    }

    private func showControlsTemporarily() {
        hideTask?.cancel()
        withAnimation(.easeInOut(duration: 0.2)) {
            forceShowControls = true
        }
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if !Task.isCancelled && viewModel.playbackState != .finished {
                withAnimation(.easeInOut(duration: 0.2)) {
                    forceShowControls = false
                }
            }
        }
    }
}
