import SwiftUI

/// The metadata capsule in the top-right corner.
///
/// Resolution, codec, frame rate, bitrate, dynamic range and running time on the
/// first line; audio codec, channel layout, sample rate and track counts on the
/// second. Same shape as the summary line every other QLAll group puts at the top
/// of its preview — the archive listing, the torrent header, the subtitle table —
/// so a video reads like the rest of the suite.
///
/// Everything here comes out of the header probe VidCore has already done to open
/// the file, so it costs nothing beyond the formatting.
struct VideoInfoBar: View {

    let document: VideoDocument

    var body: some View {
        VStack(alignment: .trailing, spacing: 2) {
            if !videoLine.isEmpty {
                Text(videoLine)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
            }
            if !audioLine.isEmpty {
                Text(audioLine)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
        .monospacedDigit()
        .lineLimit(1)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .hudPanel(cornerRadius: 8)
    }

    private var videoLine: String {
        document.videoSummaryFields.joined(separator: "  ·  ")
    }

    private var audioLine: String {
        document.audioSummaryFields.joined(separator: "  ·  ")
    }
}
