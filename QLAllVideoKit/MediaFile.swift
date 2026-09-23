import CFFmpeg
import CoreGraphics
import Foundation
import ImageIO
import QLAllKit

/// What a container says about itself, read from the header alone.
public struct VideoInfo: Sendable {
    public struct Track: Sendable {
        public let codecName: String
        public let language: String?
    }

    public let width: Int
    public let height: Int
    public let frameRate: Double
    public let duration: Double
    public let containerName: String
    public let codecName: String
    /// Container bitrate in bits per second as declared, or 0 when unknown.
    public let bitRate: Int64
    public let isHDR: Bool
    public let isDolbyVision: Bool
    public let doviProfile: Int?
    public let transferFunctionName: String
    public let bitsPerComponent: Int
    /// Pixel-aspect corrected width:height. 0 when unknown.
    public let displayAspectRatio: Double
    public let audioTracks: [Track]
    public let subtitleTracks: [Track]
    public let chapters: [VideoChapter]

    public var audioCodecName: String? { audioTracks.first?.codecName }
    public let audioSampleRate: Int?
    public let audioChannels: Int?
}

/// A chapter marker as stored in the container (Matroska, MP4, OGM…).
public struct VideoChapter: Sendable, Equatable {
    public let start: Double
    public let end: Double
    public let title: String?
}

/// One open container: metadata, cover art, and single-frame decoding.
///
/// This is the whole of the project's FFmpeg surface — `avformat` to demux,
/// `avcodec` to decode one frame, `swscale` to turn it into BGRA. Nothing
/// plays, so there is no clock, no audio, no queue. Opening probes the header
/// (a few milliseconds); the decoder is only created on the first `frame(at:)`.
///
/// Not thread-safe: drive one instance from one task, sequentially.
public final class MediaFile {

    public let info: VideoInfo

    /// Longest the header probe may block on I/O before FFmpeg is told to
    /// give up. Containers without an index make a generic seek read forward
    /// through the file, and a network volume can stall any read; the
    /// packet-level deadline in `frame(at:)` cannot reach inside those calls.
    private static let openBudget: Duration = .seconds(5)

    /// Read by FFmpeg's interrupt callback, on the thread of whatever
    /// FFmpeg call is blocking — the same thread that set it.
    private final class InterruptState {
        var deadline: ContinuousClock.Instant?

        var shouldAbort: Bool {
            // The callback runs synchronously inside the caller's task, so
            // cancelling the preview or thumbnail request reaches FFmpeg too.
            if Task.isCancelled { return true }
            if let deadline, ContinuousClock.now >= deadline { return true }
            return false
        }
    }
    private let interrupt: InterruptState

    private var format: UnsafeMutablePointer<AVFormatContext>?
    private let videoIndex: Int32
    private var codec: UnsafeMutablePointer<AVCodecContext>?
    private var scaler: UnsafeMutablePointer<SwsContext>?
    private var scalerKey: (Int32, Int32, Int32, Int32) = (0, 0, 0, 0)

    public init(url: URL) throws {
        try TransportStreamGuard.check(url)
        let interrupt = InterruptState()
        self.interrupt = interrupt

        guard let context = avformat_alloc_context() else {
            throw QLAllError.malformed("cannot allocate a demuxer")
        }
        context.pointee.interrupt_callback.callback = { opaque in
            guard let opaque else { return 0 }
            return Unmanaged<InterruptState>.fromOpaque(opaque).takeUnretainedValue().shouldAbort ? 1 : 0
        }
        context.pointee.interrupt_callback.opaque = Unmanaged.passUnretained(interrupt).toOpaque()
        interrupt.deadline = .now + Self.openBudget

        // On failure avformat_open_input frees the context and nils it.
        var format: UnsafeMutablePointer<AVFormatContext>? = context
        let opened = url.withUnsafeFileSystemRepresentation { path in
            avformat_open_input(&format, path, nil, nil)
        }
        guard opened >= 0, let format else {
            throw QLAllError.malformed("cannot open container (\(Self.errorString(opened)))")
        }
        self.format = format

        // Stream probing: needed for codec parameters on containers that do
        // not declare them up front (MPEG-PS/TS). Cheap on the rest.
        guard avformat_find_stream_info(format, nil) >= 0 else {
            avformat_close_input(&self.format)
            throw QLAllError.malformed("cannot read stream info")
        }
        interrupt.deadline = nil

        videoIndex = av_find_best_stream(format, AVMEDIA_TYPE_VIDEO, -1, -1, nil, 0)
        guard videoIndex >= 0 else {
            avformat_close_input(&self.format)
            throw QLAllError.unsupported("no video stream")
        }

        info = Self.probe(format, videoIndex: videoIndex)
    }

    deinit {
        if let scaler { sws_freeContext(scaler) }
        if codec != nil { avcodec_free_context(&codec) }
        if format != nil { avformat_close_input(&format) }
    }

    // MARK: Cover art

    /// Embedded artwork (an attached-picture stream), decoded via ImageIO and
    /// downsampled at decode time to at most `maxPixels` on the long edge —
    /// posters in the wild are routinely 3000 px, the tile is 256.
    public func coverArt(maxPixels: Int = 2048) -> CGImage? {
        guard let format else { return nil }
        for index in 0..<Int(format.pointee.nb_streams) {
            guard let stream = format.pointee.streams[index],
                  stream.pointee.disposition & AV_DISPOSITION_ATTACHED_PIC != 0 else { continue }
            let packet = stream.pointee.attached_pic
            guard let bytes = packet.data, packet.size > 0 else { continue }
            let data = Data(bytes: bytes, count: Int(packet.size))
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { continue }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            ]
            if let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return image
            }
        }
        return nil
    }

    // MARK: Frames

    /// How many blank keyframes to step over before giving up and showing one.
    private static let maxBlankSkips = 4
    /// Packet budget for one `frame(at:)` call, across all keyframe attempts.
    /// Non-key packets are skipped without decoding, so this is cheap: it
    /// bounds demuxing, not decoding, and covers ~40 s of interleaved 24 fps.
    private static let packetBudget = 4000

    /// A keyframe at or after `seconds` that is not a black or white card, or
    /// `nil` if the seek failed, the packet budget ran out, or `deadline` passed.
    ///
    /// Seeking lands on the preceding keyframe. Two checks follow, both
    /// borrowed from QuickLookVideo's Snapshotter:
    ///
    /// * Only keyframe packets are fed to the decoder. MPEG-TS and program
    ///   streams do not always seek to one, and a P-frame decoded without its
    ///   reference is a smear of green blocks. Skipping at the packet level
    ///   also makes "next keyframe" free — no decoding of the GOP in between.
    /// * Flat frames are skipped (fades, chapter cards, white flashes): centre
    ///   band too dark, too bright, or with almost no variance, up to
    ///   `maxBlankSkips` times. Past that the last one is returned rather than
    ///   nothing.
    ///
    /// `maxWidth` is honoured by the colour conversion, not after it: a 4K
    /// picture is 33 MB as BGRA, and a contact sheet asks for a dozen. Scaling
    /// inside `sws_scale` keeps each one at tile size from the start.
    public func frame(at seconds: Double,
                      maxWidth: Int = .max,
                      deadline: ContinuousClock.Instant = .now + .seconds(3)) -> CGImage? {
        guard let format, ContinuousClock.now < deadline, let codec = openDecoder() else { return nil }
        let stream = format.pointee.streams[Int(videoIndex)]!
        interrupt.deadline = deadline
        defer { interrupt.deadline = nil }

        // Slot times come from header values a file can set to anything, and
        // `Int64(Double)` traps out of range; keep them inside the file.
        var target = max(0, seconds.isFinite ? seconds : 0)
        if info.duration > 0 { target = min(target, info.duration) }
        let base = av_q2d(stream.pointee.time_base)
        guard base > 0, var timestamp = Int64(clamping: target / base) else { return nil }
        // Stream timestamps are absolute. MPEG-TS/PS routinely start seconds
        // (broadcast captures: hours) in, and a seek to a time relative to
        // zero lands before the first packet and snaps to the opening frame.
        let start = stream.pointee.start_time
        if start != QLALL_AV_NOPTS_VALUE, start > 0 { timestamp = timestamp.saturatingAdd(start) }
        guard av_seek_frame(format, videoIndex, timestamp, AVSEEK_FLAG_BACKWARD) >= 0 else { return nil }
        avcodec_flush_buffers(codec)

        guard let packet = av_packet_alloc(), let frame = av_frame_alloc() else { return nil }
        defer {
            var packet: UnsafeMutablePointer<AVPacket>? = packet
            var frame: UnsafeMutablePointer<AVFrame>? = frame
            av_packet_free(&packet)
            av_frame_free(&frame)
        }

        var inspected = 0
        var lastBlank: CGImage?
        for attempt in 0...Self.maxBlankSkips {
            guard let picture = nextKeyframe(codec: codec, packet: packet, frame: frame,
                                             maxWidth: maxWidth, deadline: deadline, inspected: &inspected)
            else { return lastBlank }
            if !picture.isBlank || attempt == Self.maxBlankSkips { return picture.image }
            lastBlank = picture.image
        }
        return lastBlank
    }

    /// Reads packets until the decoder yields a keyframe, converts it, and
    /// reports whether it is a blank card.
    private func nextKeyframe(codec: UnsafeMutablePointer<AVCodecContext>,
                              packet: UnsafeMutablePointer<AVPacket>,
                              frame: UnsafeMutablePointer<AVFrame>,
                              maxWidth: Int, deadline: ContinuousClock.Instant,
                              inspected: inout Int) -> (image: CGImage, isBlank: Bool)? {
        guard let format else { return nil }
        while inspected < Self.packetBudget, ContinuousClock.now < deadline {
            let read = av_read_frame(format, packet)
            if read < 0 {
                // End of file: drain whatever the decoder still holds.
                _ = avcodec_send_packet(codec, nil)
                guard avcodec_receive_frame(codec, frame) == 0 else { return nil }
                defer { av_frame_unref(frame) }
                return image(from: frame, maxWidth: maxWidth)
            }
            defer { av_packet_unref(packet) }
            inspected += 1
            guard packet.pointee.stream_index == videoIndex,
                  packet.pointee.flags & Int32(AV_PKT_FLAG_KEY) != 0 else { continue }

            // Each keyframe is decoded standalone, so drop whatever the
            // decoder buffered from the previous one.
            avcodec_flush_buffers(codec)
            guard avcodec_send_packet(codec, packet) >= 0 else { continue }
            var received = avcodec_receive_frame(codec, frame)
            if received == qlall_averror_eagain() {
                // Some decoders hold the first picture until they see more
                // input; a flush is the "more input" for a lone keyframe.
                _ = avcodec_send_packet(codec, nil)
                received = avcodec_receive_frame(codec, frame)
                avcodec_flush_buffers(codec)
            }
            guard received == 0 else { continue }
            defer { av_frame_unref(frame) }
            if let picture = image(from: frame, maxWidth: maxWidth) { return picture }
        }
        return nil
    }

    private func openDecoder() -> UnsafeMutablePointer<AVCodecContext>? {
        if let codec { return codec }
        guard let format,
              let stream = format.pointee.streams[Int(videoIndex)],
              let decoder = avcodec_find_decoder(stream.pointee.codecpar.pointee.codec_id),
              let context = avcodec_alloc_context3(decoder)
        else { return nil }
        var contextPointer: UnsafeMutablePointer<AVCodecContext>? = context

        guard avcodec_parameters_to_context(context, stream.pointee.codecpar) >= 0 else {
            avcodec_free_context(&contextPointer); return nil
        }
        context.pointee.pkt_timebase = stream.pointee.time_base
        // Frame threading is wasted on one picture; slice threading helps
        // H.264/HEVC keyframes and costs nothing to ask for. Capped rather
        // than 0 (one per core): Finder asks for many tiles at once, and every
        // decoder spawning a full set of threads oversubscribes the machine.
        context.pointee.thread_type = FF_THREAD_SLICE
        context.pointee.thread_count = 4
        // A thumbnail can be wrong in a corner; it cannot be late. Skipping
        // the deblocking filter on a single keyframe is invisible at tile size.
        context.pointee.flags2 |= AV_CODEC_FLAG2_FAST
        context.pointee.skip_loop_filter = AVDISCARD_ALL

        guard avcodec_open2(context, decoder, nil) >= 0 else {
            avcodec_free_context(&contextPointer); return nil
        }
        codec = context
        return context
    }

    /// Converts a decoded picture to BGRA — downscaled to `maxWidth` if it is
    /// wider — wraps it as a `CGImage`, and measures whether it is blank.
    private func image(from frame: UnsafeMutablePointer<AVFrame>, maxWidth: Int) -> (image: CGImage, isBlank: Bool)? {
        let sourceWidth = frame.pointee.width, sourceHeight = frame.pointee.height
        guard sourceWidth > 0, sourceHeight > 0 else { return nil }
        let sourceFormat = frame.pointee.format

        var width = sourceWidth, height = sourceHeight
        if maxWidth > 0, Int(sourceWidth) > maxWidth {
            width = Int32(maxWidth)
            height = max(2, Int32((Double(sourceHeight) * Double(maxWidth) / Double(sourceWidth)).rounded())) & ~1
        }
        // A tall, narrow frame slips under the width cap: 16 × 1.8M pixels is
        // a legal size and 115 MB of BGRA. Bound the height as well.
        let maxHeight: Int32 = 4096
        if height > maxHeight {
            width = max(2, Int32((Double(width) * Double(maxHeight) / Double(height)).rounded())) & ~1
            height = maxHeight
        }

        if scaler == nil || scalerKey != (sourceWidth, sourceHeight, sourceFormat, width) {
            if let scaler { sws_freeContext(scaler) }
            // Area averaging when shrinking: bilinear aliases badly at 4:1.
            let flags = width < sourceWidth ? SWS_AREA : SWS_BILINEAR
            scaler = sws_getContext(sourceWidth, sourceHeight, AVPixelFormat(rawValue: sourceFormat),
                                    width, height, AV_PIX_FMT_BGRA,
                                    Int32(flags.rawValue), nil, nil, nil)
            scalerKey = (sourceWidth, sourceHeight, sourceFormat, width)
        }
        guard let scaler else { return nil }

        let stride = Int(width) * 4
        let length = stride * Int(height)
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: length, alignment: 64)
        var destinations: [UnsafeMutablePointer<UInt8>?] = [buffer.assumingMemoryBound(to: UInt8.self), nil, nil, nil]
        var strides: [Int32] = [Int32(stride), 0, 0, 0]
        let planes = frame.pointee.data
        let lines = frame.pointee.linesize
        var sources: [UnsafePointer<UInt8>?] = [
            UnsafePointer(planes.0), UnsafePointer(planes.1), UnsafePointer(planes.2), UnsafePointer(planes.3)
        ]
        var sourceStrides: [Int32] = [lines.0, lines.1, lines.2, lines.3]

        let scaled = sws_scale(scaler, &sources, &sourceStrides, 0, sourceHeight, &destinations, &strides)
        guard scaled > 0 else { buffer.deallocate(); return nil }
        let isBlank = Self.isBlank(buffer, width: Int(width), height: Int(height), stride: stride)

        guard let provider = CGDataProvider(dataInfo: nil, data: buffer, size: length,
                                            releaseData: { _, data, _ in data.deallocate() })
        else { buffer.deallocate(); return nil }

        guard let image = CGImage(
            width: Int(width), height: Int(height),
            bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: stride,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue
                | CGBitmapInfo.byteOrder32Little.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        ) else { return nil }
        return (image, isBlank)
    }

    /// Is the middle third of a BGRA picture a flat card? Samples every fourth
    /// pixel of every other row; a frame is blank when the band is very dark
    /// (mean < 20), very bright (> 235), or nearly uniform (σ < 6 — a grey or
    /// coloured title card is as useless as a black one).
    private static func isBlank(_ pixels: UnsafeMutableRawPointer, width: Int, height: Int, stride: Int) -> Bool {
        guard width >= 4, height >= 3 else { return false }
        let bytes = pixels.assumingMemoryBound(to: UInt8.self)
        var sum = 0, squares = 0, count = 0
        for y in Swift.stride(from: height / 3, to: height * 2 / 3, by: 2) {
            let row = bytes + y * stride
            var x = 0
            while x < width {
                let p = row + x * 4
                // B, G, R, X — green-weighted average is close enough to luma.
                let luma = (Int(p[0]) + 2 * Int(p[1]) + Int(p[2])) >> 2
                sum += luma
                squares += luma * luma
                count += 1
                x += 4
            }
        }
        guard count > 0 else { return false }
        let mean = sum / count
        let variance = squares / count - mean * mean
        return mean < 20 || mean > 235 || variance < 36
    }


    // MARK: Probe

    private static func probe(_ format: UnsafeMutablePointer<AVFormatContext>, videoIndex: Int32) -> VideoInfo {
        let stream = format.pointee.streams[Int(videoIndex)]!
        let par = stream.pointee.codecpar.pointee

        let duration = format.pointee.duration > 0
            ? Double(format.pointee.duration) / Double(AV_TIME_BASE) : 0
        let rate = av_guess_frame_rate(format, stream, nil)
        let frameRate = rate.den > 0 ? av_q2d(rate) : 0

        let sar = par.sample_aspect_ratio
        var displayAspect = 0.0
        if par.width > 0, par.height > 0 {
            displayAspect = Double(par.width) / Double(par.height)
            if sar.num > 0, sar.den > 0 { displayAspect *= Double(sar.num) / Double(sar.den) }
        }

        let transfer: String
        switch par.color_trc {
        case AVCOL_TRC_SMPTE2084: transfer = "PQ"
        case AVCOL_TRC_ARIB_STD_B67: transfer = "HLG"
        default: transfer = ""
        }
        var depth = 8
        if let descriptor = av_pix_fmt_desc_get(AVPixelFormat(rawValue: par.format)) {
            depth = Int(descriptor.pointee.comp.0.depth)
        }

        var doviProfile: Int?
        for index in 0..<Int(par.nb_coded_side_data) {
            let side = par.coded_side_data[index]
            guard side.type == AV_PKT_DATA_DOVI_CONF, let data = side.data,
                  side.size >= MemoryLayout<AVDOVIDecoderConfigurationRecord>.size else { continue }
            doviProfile = Int(data.withMemoryRebound(to: AVDOVIDecoderConfigurationRecord.self, capacity: 1) { $0.pointee.dv_profile })
        }

        var audio: [VideoInfo.Track] = []
        var subtitles: [VideoInfo.Track] = []
        var sampleRate: Int?, channels: Int?
        for index in 0..<Int(format.pointee.nb_streams) {
            guard let other = format.pointee.streams[index] else { continue }
            let codecpar = other.pointee.codecpar.pointee
            let name = String(cString: avcodec_get_name(codecpar.codec_id))
            var language: String?
            if let entry = av_dict_get(other.pointee.metadata, "language", nil, 0), let value = entry.pointee.value {
                language = String(cString: value)
            }
            switch codecpar.codec_type {
            case AVMEDIA_TYPE_AUDIO:
                audio.append(.init(codecName: name, language: language))
                if sampleRate == nil, codecpar.sample_rate > 0 { sampleRate = Int(codecpar.sample_rate) }
                if channels == nil, codecpar.ch_layout.nb_channels > 0 { channels = Int(codecpar.ch_layout.nb_channels) }
            case AVMEDIA_TYPE_SUBTITLE:
                subtitles.append(.init(codecName: name, language: language))
            default: break
            }
        }

        return VideoInfo(
            width: Int(par.width), height: Int(par.height),
            frameRate: frameRate, duration: duration,
            containerName: String(cString: format.pointee.iformat.pointee.name),
            codecName: String(cString: avcodec_get_name(par.codec_id)),
            bitRate: format.pointee.bit_rate,
            isHDR: !transfer.isEmpty, isDolbyVision: doviProfile != nil, doviProfile: doviProfile,
            transferFunctionName: transfer, bitsPerComponent: depth,
            displayAspectRatio: displayAspect,
            audioTracks: audio, subtitleTracks: subtitles,
            chapters: chapters(format),
            audioSampleRate: sampleRate, audioChannels: channels
        )
    }

    private static func chapters(_ format: UnsafeMutablePointer<AVFormatContext>) -> [VideoChapter] {
        let count = Int(format.pointee.nb_chapters)
        guard count > 0, let chapters = format.pointee.chapters else { return [] }
        var result: [VideoChapter] = []
        for index in 0..<count {
            guard let chapter = chapters[index] else { continue }
            let base = chapter.pointee.time_base
            guard base.den != 0 else { continue }
            let scale = Double(base.num) / Double(base.den)
            let start = Double(chapter.pointee.start) * scale
            let end = Double(chapter.pointee.end) * scale
            var title: String?
            if let entry = av_dict_get(chapter.pointee.metadata, "title", nil, 0), let value = entry.pointee.value {
                let text = String(cString: value).trimmingCharacters(in: .whitespacesAndNewlines)
                title = text.isEmpty ? nil : text
            }
            guard start.isFinite, start >= 0 else { continue }
            result.append(VideoChapter(start: start, end: max(start, end), title: title))
        }
        return result.sorted { $0.start < $1.start }
    }

    private static func errorString(_ code: Int32) -> String {
        var buffer = [CChar](repeating: 0, count: 128)
        av_strerror(code, &buffer, buffer.count)
        return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }
}
