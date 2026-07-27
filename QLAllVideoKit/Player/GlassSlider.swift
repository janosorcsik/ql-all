import SwiftUI

/// The scrub and volume bar.
///
/// `Slider` is not usable here: it cannot be tinted per-instance, its hit area is
/// a couple of points tall, and its thumb does not shrink out of the way when
/// idle. This is the VidPreview slider, ported unchanged — a capsule track with a
/// Metal lens over the thumb while dragging.
struct GlassSlider: View {

    @Binding var value: Double
    var range: ClosedRange<Double> = 0...1
    var tintColor: Color = .blue
    var onChanged: ((Double) -> Void)?
    var onEnded: ((Double) -> Void)?

    @State private var isHovering = false
    @GestureState private var dragActive = false

    private var isDragging: Bool { dragActive }

    var body: some View {
        GeometryReader { proxy in
            sliderContent(in: proxy.size.width)
        }
        .frame(height: GlassSliderConstants.hitAreaHeight)
    }

    // MARK: - Content

    @ViewBuilder
    private func sliderContent(in width: CGFloat) -> some View {
        let metrics = LayoutMetrics(
            value: value,
            range: range,
            width: width,
            thumbSize: currentThumbSize
        )

        ZStack(alignment: .leading) {
            trackView(metrics: metrics, width: width)
            thumbHalo(metrics: metrics)
            thumbView(metrics: metrics)
        }
        .frame(width: width, height: GlassSliderConstants.hitAreaHeight)
        .contentShape(Rectangle())
        .gesture(dragGesture(width: width))
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) { isHovering = hovering }
        }
    }

    @ViewBuilder
    private func trackView(metrics: LayoutMetrics, width: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            Capsule()
                .fill(Color.black.opacity(0.3))
                .frame(height: GlassSliderConstants.trackHeight)
                .offset(y: 1)

            Capsule()
                .fill(Color.secondary.opacity(0.15))
                .frame(height: GlassSliderConstants.trackHeight)

            Capsule()
                .fill(tintColor)
                .frame(width: metrics.fillWidth, height: GlassSliderConstants.trackHeight)
                .animation(.spring(response: 0.35, dampingFraction: 0.7), value: isDragging)
        }
        .frame(width: width)
        .layerEffect(
            ShaderLibrary.glass(
                .float2(metrics.thumbCenter, GlassSliderConstants.hitAreaHeight / 2),
                .float(metrics.visualThumbSize / 2),
                .float(isDragging ? 1 : 0)
            ),
            maxSampleOffset: CGSize(
                width: GlassSliderConstants.thumbSize,
                height: GlassSliderConstants.thumbSize
            )
        )
    }

    @ViewBuilder
    private func thumbHalo(metrics: LayoutMetrics) -> some View {
        Circle()
            .stroke(
                AngularGradient(
                    colors: [
                        .white.opacity(0.0), .white.opacity(0.8),
                        .white.opacity(0.0), .white.opacity(0.6),
                        .white.opacity(0.0),
                    ],
                    center: .center
                ),
                lineWidth: 2
            )
            .rotationEffect(.degrees(-45))
            .blur(radius: 4)
            .frame(width: metrics.visualThumbSize, height: metrics.visualThumbSize)
            .position(x: metrics.thumbCenter, y: GlassSliderConstants.hitAreaHeight / 2)
            .opacity(isDragging ? 1 : 0)
            .transaction { $0.animation = .easeInOut(duration: 0.2) }
    }

    @ViewBuilder
    private func thumbView(metrics: LayoutMetrics) -> some View {
        Circle()
            .fill(isDragging ? Color.clear : Color.white)
            .frame(width: metrics.visualThumbSize, height: metrics.visualThumbSize)
            .shadow(color: .black.opacity(isDragging ? 0 : 0.25), radius: 2, y: 1)
            .position(x: metrics.thumbCenter, y: GlassSliderConstants.hitAreaHeight / 2)
            .transaction { transaction in
                // Only the size and opacity animate. The position must not, or the
                // thumb lags behind the pointer during a drag.
                transaction.animation = nil
            }
            .animation(.easeInOut(duration: 0.15), value: currentThumbSize)
    }

    // MARK: - Gesture

    private func dragGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .updating($dragActive) { _, state, _ in state = true }
            .onChanged { drag in
                updateValue(for: drag.location.x, totalWidth: width)
            }
            .onEnded { _ in
                onEnded?(value)
            }
    }

    private func updateValue(for x: CGFloat, totalWidth: CGFloat) {
        guard totalWidth > 0 else { return }
        let clamped = min(max(0, x), totalWidth)
        let percentage = Double(clamped / totalWidth)
        let span = range.upperBound - range.lowerBound
        let newValue = range.lowerBound + percentage * span
        value = newValue
        onChanged?(newValue)
    }

    private var currentThumbSize: CGFloat {
        if isDragging { return GlassSliderConstants.thumbSize }
        if isHovering { return GlassSliderConstants.hoverThumbSize }
        return GlassSliderConstants.idleThumbSize
    }
}

private enum GlassSliderConstants {
    static let thumbSize: CGFloat = 25
    static let hoverThumbSize: CGFloat = 15
    static let idleThumbSize: CGFloat = 10
    static let trackHeight: CGFloat = 4
    static let hitAreaHeight: CGFloat = 25
}

/// The fill runs edge to edge, but the thumb centre is inset by its own radius so
/// it never hangs off the end of the track.
private struct LayoutMetrics {
    let fillWidth: CGFloat
    let thumbCenter: CGFloat
    let visualThumbSize: CGFloat

    init(value: Double, range: ClosedRange<Double>, width: CGFloat, thumbSize: CGFloat) {
        let span = range.upperBound - range.lowerBound
        let fraction: CGFloat
        if span > 0, value.isFinite {
            fraction = CGFloat(min(max((value - range.lowerBound) / span, 0), 1))
        } else {
            fraction = 0
        }

        visualThumbSize = thumbSize
        fillWidth = width * fraction

        let half = thumbSize / 2
        let lower = min(half, max(width - half, 0))
        let upper = max(width - half, lower)
        thumbCenter = min(max(width * fraction, lower), upper)
    }
}
