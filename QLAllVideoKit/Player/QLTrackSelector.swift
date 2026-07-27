import SwiftUI
import VidCore

/// Audio and subtitle track picker.
///
/// The whole point of a VidCore-backed preview over the system one: a Matroska
/// rip routinely carries four audio tracks and a dozen subtitle tracks, and Quick
/// Look has never let you reach them.
struct QLTrackSelector: View {

    @Bindable var viewModel: QuickLookViewModel
    @Binding var isMenuPresented: Bool

    var body: some View {
        Button {
            isMenuPresented.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "waveform")
                if let audio = selectedAudioTrack {
                    Text(audio.shortDisplayName)
                }
                if let subtitle = selectedSubtitleTrack {
                    Text(" ")
                    Image(systemName: "captions.bubble.fill")
                    Text(subtitle.shortDisplayName)
                }
            }
            .font(.system(size: 11, weight: .medium))
            .padding(.horizontal, 6)
            .frame(height: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $isMenuPresented, arrowEdge: .bottom) {
            TrackMenu(viewModel: viewModel, isPresented: $isMenuPresented)
                .frame(minWidth: 280, idealWidth: 320, maxWidth: 400)
        }
    }

    private var selectedAudioTrack: AudioTrackInfo? {
        let index = viewModel.selectedAudioTrackIndex
        guard index >= 0, index < viewModel.audioTracks.count else { return nil }
        return viewModel.audioTracks[index]
    }

    /// `-1` is a real value here: subtitles off.
    private var selectedSubtitleTrack: SubtitleTrackInfo? {
        let index = viewModel.selectedSubtitleTrackIndex
        guard index >= 0, index < viewModel.subtitleTracks.count else { return nil }
        return viewModel.subtitleTracks[index]
    }
}

// MARK: - Menu

private struct TrackMenu: View {

    @Bindable var viewModel: QuickLookViewModel
    @Binding var isPresented: Bool

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                if !viewModel.subtitleTracks.isEmpty {
                    Section {
                        SubtitleRow(
                            track: nil,
                            index: -1,
                            isSelected: viewModel.selectedSubtitleTrackIndex == -1
                        ) {
                            Task {
                                await viewModel.selectSubtitleTrack(at: -1)
                                isPresented = false
                            }
                        }

                        ForEach(Array(viewModel.subtitleTracks.enumerated()), id: \.offset) { index, track in
                            SubtitleRow(
                                track: track,
                                index: index,
                                isSelected: viewModel.selectedSubtitleTrackIndex == index
                            ) {
                                Task {
                                    await viewModel.selectSubtitleTrack(at: index)
                                    isPresented = false
                                }
                            }
                        }
                    } header: {
                        VStack(spacing: 0) {
                            MenuSectionHeader(title: "Subtitles")
                            Divider()
                        }
                        .background(.ultraThinMaterial)
                    }
                }

                if !viewModel.audioTracks.isEmpty {
                    Section {
                        ForEach(Array(viewModel.audioTracks.enumerated()), id: \.offset) { index, track in
                            AudioTrackRow(
                                track: track,
                                index: index,
                                isSelected: viewModel.selectedAudioTrackIndex == index
                            ) {
                                Task {
                                    await viewModel.selectAudioTrack(at: index)
                                    isPresented = false
                                }
                            }
                        }
                    } header: {
                        VStack(spacing: 0) {
                            MenuSectionHeader(title: "Audio")
                            Divider()
                        }
                        .background(.ultraThinMaterial)
                    }
                }
            }
        }
        .frame(maxHeight: 300)
        .padding(.bottom, 6)
    }
}

private struct MenuSectionHeader: View {
    let title: String

    var body: some View {
        HStack {
            Text(title)
                .font(.headline)
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }
}

private struct AudioTrackRow: View {
    let track: AudioTrackInfo
    let index: Int
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(displayTitle)
                            .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                            .lineLimit(1)
                            .help(displayTitle)
                        if track.isDefault {
                            DefaultBadge()
                        }
                    }
                    Text(detailLine)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .background(isSelected ? Color.accentColor.opacity(0.1) : Color.clear)
        }
        .buttonStyle(.plain)
    }

    private var displayTitle: String {
        if let title = track.title, !title.isEmpty { return title }
        return "Track \(index + 1)"
    }

    private var detailLine: String {
        var parts: [String] = []
        if let language = track.language, !language.isEmpty {
            parts.append(language.uppercased())
        }
        parts.append(track.codecName.uppercased())
        if track.sampleRate > 0 {
            parts.append("\(track.sampleRate / 1000) kHz")
        }
        if track.channels > 0 {
            parts.append("\(track.channels)ch")
        }
        return parts.joined(separator: " • ")
    }
}

private struct SubtitleRow: View {
    let track: SubtitleTrackInfo?
    let index: Int
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)

                if let track {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(displayTitle(for: track))
                                .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                                .lineLimit(1)
                                .help(displayTitle(for: track))
                            if track.isDefault {
                                DefaultBadge()
                            }
                        }
                        Text("\(track.codecName.uppercased()) • \(track.isBitmap ? "Bitmap" : "Text")")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                } else {
                    Text("Off")
                        .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .background(isSelected ? Color.accentColor.opacity(0.1) : Color.clear)
        }
        .buttonStyle(.plain)
    }

    private func displayTitle(for track: SubtitleTrackInfo) -> String {
        if let title = track.title, !title.isEmpty { return title }
        if let language = track.language, !language.isEmpty { return language.uppercased() }
        return "Track \(index + 1)"
    }
}

private struct DefaultBadge: View {
    var body: some View {
        Text("Default")
            .font(.system(size: 9, weight: .medium))
            .foregroundStyle(.orange)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(Color.orange.opacity(0.15))
            .cornerRadius(3)
    }
}
