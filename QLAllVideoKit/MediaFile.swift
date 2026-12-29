import CFFmpeg
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import QLAllKit

/// What a container says about itself, read from the header alone.
public struct VideoInfo: Sendable {
    public struct Track: Sendable {
        public let codecName: String
        public let language: String?
        /// Audio only; 0 when the header does not say.
        public var channels = 0
        public var isForced = false
        public var isHearingImpaired = false
        public var isCommentary = false
    }

    /// Upright size: a clip stored on its side reports it already rotated.
    public let width: Int
    public let height: Int
    /// Clockwise quarter turns (0...3) from the stored picture to the upright one.
    public let quarterTurns: Int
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

public struct VideoChapter: Sendable, Equatable {
    public let start: Double
    public let end: Double
    public let title: String?
}

/// One open container: metadata, cover art, and single-frame decoding.
/// The decoder is only created on the first `frame(at:)`.
///
/// Not thread-safe: drive one instance from one task, sequentially.
public final class MediaFile {

    public let info: VideoInfo

    /// Bounds blocking I/O during the header probe (unindexed seeks, stalled
    /// network volumes), which the per-frame deadline cannot reach.
    public static let defaultOpenBudget: Duration = .seconds(5)

    /// FFmpeg's default is `INT_MAX`; a tiny file declaring 16000×16000 would
    /// make the decoder allocate over a gigabyte.
    private static let maxDecodePixels: Int64 = 8192 * 8192

    /// Read by FFmpeg's interrupt callback on the same thread that set it.
    private final class InterruptState {
        var deadline: ContinuousClock.Instant?

        var shouldAbort: Bool {
            // Thumbnail requests are never cancelled by Quick Look, so there
            // the deadline is the only bound.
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
    private var scalerKey: (Int32, Int32, Int32, Int32, Int32) = (0, 0, 0, 0, 0)
    private var scalerIsHDR: Bool = false

    public init(url: URL, openBudget: Duration = MediaFile.defaultOpenBudget) throws {
        try TransportStreamGuard.check(url)
        let interrupt = InterruptState()
        self.interrupt = interrupt

        FFmpegLog.install()

        guard let context = avformat_alloc_context() else {
            throw QLAllError.malformed("cannot allocate a demuxer")
        }
        context.pointee.interrupt_callback.callback = { opaque in
            guard let opaque else { return 0 }
            return Unmanaged<InterruptState>.fromOpaque(opaque).takeUnretainedValue().shouldAbort ? 1 : 0
        }
        context.pointee.interrupt_callback.opaque = Unmanaged.passUnretained(interrupt).toOpaque()
        interrupt.deadline = .now + openBudget

        // On failure avformat_open_input frees the context and nils it.
        var format: UnsafeMutablePointer<AVFormatContext>? = context
        let opened = url.withUnsafeFileSystemRepresentation { path in
            avformat_open_input(&format, path, nil, nil)
        }
        guard opened >= 0, let format else {
            throw QLAllError.malformed("cannot open container (\(Self.errorString(opened)))")
        }
        self.format = format

        // Probing replaces E-AC-3 Atmos channel counts with one substream's
        // (7.1 becomes "4ch"), so note the declared counts first.
        let declaredChannels = (0..<Int(format.pointee.nb_streams)).map { index in
            Int(format.pointee.streams[index]?.pointee.codecpar.pointee.ch_layout.nb_channels ?? 0)
        }

        // Probing may decode a frame, so cap its decoders too. Streams that
        // appear only during probing miss the cap but `openDecoder` refuses them.
        var probeOptions = [OpaquePointer?](repeating: nil, count: Int(format.pointee.nb_streams))
        for index in probeOptions.indices {
            av_dict_set_int(&probeOptions[index], "max_pixels", Self.maxDecodePixels, 0)
        }
        let probed = probeOptions.withUnsafeMutableBufferPointer { options in
            avformat_find_stream_info(format, options.baseAddress)
        }
        for index in probeOptions.indices { av_dict_free(&probeOptions[index]) }
        guard probed >= 0 else {
            avformat_close_input(&self.format)
            throw QLAllError.malformed("cannot read stream info")
        }
        interrupt.deadline = nil

        videoIndex = av_find_best_stream(format, AVMEDIA_TYPE_VIDEO, -1, -1, nil, 0)
        guard videoIndex >= 0 else {
            avformat_close_input(&self.format)
            throw QLAllError.unsupported("no video stream")
        }

        // Spares demuxing other packets; attached pictures (cover art) are unaffected.
        for index in 0..<Int(format.pointee.nb_streams) where Int32(index) != videoIndex {
            format.pointee.streams[index]?.pointee.discard = AVDISCARD_ALL
        }

        info = Self.probe(format, videoIndex: videoIndex, declaredChannels: declaredChannels)
    }

    deinit {
        if let scaler { sws_freeContext(scaler) }
        if codec != nil { avcodec_free_context(&codec) }
        if format != nil { avformat_close_input(&format) }
    }

    // MARK: Cover art

    /// The size comes from a header the file controls.
    private static let maxCoverBytes = 32 << 20

    /// Embedded artwork, downsampled to at most `maxPixels` on the long edge.
    ///
    /// It lives either in an attached-picture stream or, depending on the
    /// FFmpeg version, in a Matroska attachment's extradata. Candidates are
    /// tried by filename priority, then file order.
    public func coverArt(maxPixels: Int = 2048) -> CGImage? {
        guard let format else { return nil }
        // Pointers, not copies: there can be many large pictures.
        var candidates: [(priority: Int, index: Int, bytes: UnsafeMutablePointer<UInt8>, size: Int)] = []
        for index in 0..<Int(format.pointee.nb_streams) {
            guard let stream = format.pointee.streams[index] else { continue }
            let par = stream.pointee.codecpar.pointee
            let bytes: UnsafeMutablePointer<UInt8>?
            let size: Int
            if stream.pointee.disposition & AV_DISPOSITION_ATTACHED_PIC != 0 {
                bytes = stream.pointee.attached_pic.data
                size = Int(stream.pointee.attached_pic.size)
            } else if par.codec_type == AVMEDIA_TYPE_ATTACHMENT,
                      par.codec_id == AV_CODEC_ID_MJPEG || par.codec_id == AV_CODEC_ID_PNG {
                bytes = par.extradata
                size = Int(par.extradata_size)
            } else {
                continue
            }
            guard let bytes, size > 0, size <= Self.maxCoverBytes else { continue }
            candidates.append((Self.coverPriority(of: stream), index, bytes, size))
        }

        for candidate in candidates.sorted(by: { ($0.priority, -$0.index) > ($1.priority, -$1.index) }) {
            let data = Data(bytes: candidate.bytes, count: candidate.size)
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

    /// Matroska's artwork naming convention; the landscape one suits a video panel best.
    private static func coverPriority(of stream: UnsafeMutablePointer<AVStream>) -> Int {
        guard let entry = av_dict_get(stream.pointee.metadata, "filename", nil, 0),
              let value = entry.pointee.value else { return 1 }
        let name = String(cString: value).lowercased()
        if name.hasPrefix("cover_land") { return 4 }
        if name.hasPrefix("cover") { return 3 }
        if name.hasPrefix("small_cover") { return 2 }
        return 1
    }

    // MARK: Frames

    private static let maxBlankSkips = 4
    /// Video packets inspected per `frame(at:)` call (~2 min at 30 fps).
    /// Non-key packets are skipped undecoded, so this bounds demuxing only.
    private static let packetBudget = 4000

    /// A keyframe at or after `seconds` that is not a flat card, or `nil` if
    /// the seek failed, the packet budget ran out, or `deadline` passed.
    ///
    /// Only keyframe packets are decoded: MPEG-TS/PS seeks don't always land
    /// on one, and a P-frame without its reference is green smear. Flat frames
    /// are skipped up to `maxBlankSkips` times, then the last is returned.
    /// Scaling to `maxWidth` happens inside `sws_scale` to avoid full-size buffers.
    public func frame(at seconds: Double,
                      maxWidth: Int = .max,
                      maxHeight: Int = MediaFile.maxOutputHeight,
                      deadline: ContinuousClock.Instant = .now + .seconds(3)) -> CGImage? {
        picture(at: seconds, maxWidth: maxWidth, maxHeight: maxHeight, deadline: deadline)?.image
    }

    /// `frame(at:)`, also saying whether the picture it settled for is still flat.
    public func picture(at seconds: Double,
                        maxWidth: Int = .max,
                        maxHeight: Int = MediaFile.maxOutputHeight,
                        deadline: ContinuousClock.Instant = .now + .seconds(3))
        -> (image: CGImage, isBlank: Bool)? {
        guard let format, ContinuousClock.now < deadline, let codec = openDecoder() else { return nil }
        let stream = format.pointee.streams[Int(videoIndex)]!
        interrupt.deadline = deadline
        defer { interrupt.deadline = nil }

        // Header-derived times can be anything, and `Int64(Double)` traps out of range.
        var target = max(0, seconds.isFinite ? seconds : 0)
        if info.duration > 0 { target = min(target, info.duration) }
        let base = av_q2d(stream.pointee.time_base)
        guard base > 0, var timestamp = Int64(clamping: target / base) else { return nil }
        // Timestamps are absolute; MPEG-TS/PS often start well past zero.
        let start = stream.pointee.start_time
        if start != QLALL_AV_NOPTS_VALUE, start > 0 { timestamp = timestamp.saturatingAdd(start) }
        guard av_seek_frame(format, videoIndex, timestamp, AVSEEK_FLAG_BACKWARD) >= 0 else { return nil }
        avcodec_flush_buffers(codec)

        guard let packet = av_packet_alloc() else { return nil }
        defer {
            var packet: UnsafeMutablePointer<AVPacket>? = packet
            av_packet_free(&packet)
        }
        guard let frame = av_frame_alloc() else { return nil }
        defer {
            var frame: UnsafeMutablePointer<AVFrame>? = frame
            av_frame_free(&frame)
        }

        var inspected = 0
        var lastBlank: (image: CGImage, isBlank: Bool)?
        for _ in 0...Self.maxBlankSkips {
            guard let picture = nextKeyframe(codec: codec, packet: packet, frame: frame,
                                             maxWidth: maxWidth, maxHeight: maxHeight,
                                             deadline: deadline, inspected: &inspected)
            else { return lastBlank }
            if !picture.isBlank { return picture }
            lastBlank = picture
        }
        return lastBlank
    }

    private func nextKeyframe(codec: UnsafeMutablePointer<AVCodecContext>,
                              packet: UnsafeMutablePointer<AVPacket>,
                              frame: UnsafeMutablePointer<AVFrame>,
                              maxWidth: Int, maxHeight: Int, deadline: ContinuousClock.Instant,
                              inspected: inout Int) -> (image: CGImage, isBlank: Bool)? {
        guard let format else { return nil }
        while inspected < Self.packetBudget, ContinuousClock.now < deadline {
            let read = av_read_frame(format, packet)
            if read < 0 {
                // End of file: drain whatever the decoder still holds.
                _ = avcodec_send_packet(codec, nil)
                guard avcodec_receive_frame(codec, frame) == 0 else { return nil }
                defer { av_frame_unref(frame) }
                return image(from: frame, maxWidth: maxWidth, maxHeight: maxHeight)
            }
            defer { av_packet_unref(packet) }
            guard packet.pointee.stream_index == videoIndex else { continue }
            inspected += 1
            guard packet.pointee.flags & Int32(AV_PKT_FLAG_KEY) != 0 else { continue }

            avcodec_flush_buffers(codec)
            guard avcodec_send_packet(codec, packet) >= 0 else { continue }
            var received = avcodec_receive_frame(codec, frame)
            if received == qlall_averror_eagain() {
                // Some decoders hold the first picture until flushed.
                _ = avcodec_send_packet(codec, nil)
                received = avcodec_receive_frame(codec, frame)
                avcodec_flush_buffers(codec)
            }
            guard received == 0 else { continue }
            defer { av_frame_unref(frame) }
            if let picture = image(from: frame, maxWidth: maxWidth, maxHeight: maxHeight) { return picture }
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

        let par = stream.pointee.codecpar.pointee
        guard Int64(par.width) * Int64(par.height) <= Self.maxDecodePixels else {
            avcodec_free_context(&contextPointer); return nil
        }
        guard avcodec_parameters_to_context(context, stream.pointee.codecpar) >= 0 else {
            avcodec_free_context(&contextPointer); return nil
        }
        // Also checked against the bitstream's own declared size.
        context.pointee.max_pixels = Self.maxDecodePixels
        context.pointee.pkt_timebase = stream.pointee.time_base
        // Slice threading only (frame threading is wasted on one picture), and
        // capped: Finder requests many tiles at once.
        context.pointee.thread_type = FF_THREAD_SLICE
        context.pointee.thread_count = Self.preferredThreadCount()
        // Skipping deblocking is invisible at tile size and saves time.
        context.pointee.flags2 |= AV_CODEC_FLAG2_FAST
        context.pointee.skip_loop_filter = AVDISCARD_ALL

        guard avcodec_open2(context, decoder, nil) >= 0 else {
            avcodec_free_context(&contextPointer); return nil
        }
        codec = context
        return context
    }

    private static func preferredThreadCount() -> Int32 {
        Int32(min(ProcessInfo.processInfo.performanceCoreCount, 8))
    }

    private static func frameIsHDR(_ frame: UnsafeMutablePointer<AVFrame>) -> Bool {
        switch frame.pointee.color_trc {
        case AVCOL_TRC_SMPTE2084, AVCOL_TRC_ARIB_STD_B67:
            return true
        default:
            break
        }
        // Some HEVC streams carry the TRC only in SEI; HDR10 side data still marks them.
        if av_frame_get_side_data(frame, AV_FRAME_DATA_MASTERING_DISPLAY_METADATA) != nil { return true }
        if av_frame_get_side_data(frame, AV_FRAME_DATA_CONTENT_LIGHT_LEVEL) != nil { return true }
        return false
    }

    /// Untagged streams get what players assume: BT.709 for HD, BT.601 for SD.
    private static func swsColorspace(for avColorspace: AVColorSpace, width: Int32, height: Int32) -> Int32 {
        switch avColorspace {
        case AVCOL_SPC_BT709:                   return SWS_CS_ITU709
        case AVCOL_SPC_BT2020_NCL, AVCOL_SPC_BT2020_CL: return SWS_CS_BT2020
        case AVCOL_SPC_UNSPECIFIED:
            return width >= 1280 || height > 576 ? SWS_CS_ITU709 : SWS_CS_DEFAULT
        default:                                return SWS_CS_DEFAULT
        }
    }

    public static let maxOutputHeight = 4096

    /// Converts to BGRA (SDR) or X2RGB10LE (HDR), downscaled, and measures blankness.
    private func image(from frame: UnsafeMutablePointer<AVFrame>,
                       maxWidth: Int, maxHeight: Int) -> (image: CGImage, isBlank: Bool)? {
        let sourceWidth  = frame.pointee.width
        let sourceHeight = frame.pointee.height
        guard sourceWidth > 0, sourceHeight > 0 else { return nil }
        let sourceFormat = frame.pointee.format

        // Limits apply to the upright picture; sideways frames are rotated after scaling.
        let sideways = info.quarterTurns % 2 == 1
        let widthLimit = sideways ? maxHeight : maxWidth
        let heightLimit = sideways ? maxWidth : maxHeight

        var width = sourceWidth, height = sourceHeight
        if widthLimit > 0, Int(sourceWidth) > widthLimit {
            width  = Int32(widthLimit)
            height = max(2, Int32((Double(sourceHeight) * Double(widthLimit) / Double(sourceWidth)).rounded())) & ~1
        }
        // A tall, narrow frame slips under the width cap, so bound height too.
        let heightCap = Int32(min(max(heightLimit, 2), Self.maxOutputHeight))
        if height > heightCap {
            width  = max(2, Int32((Double(width) * Double(heightCap) / Double(height)).rounded())) & ~1
            height = heightCap
        }

        let hdr = Self.frameIsHDR(frame)

        let key = (sourceWidth, sourceHeight, sourceFormat, width, height)
        if scaler == nil || scalerKey != key || scalerIsHDR != hdr {
            if let scaler { sws_freeContext(scaler) }
            // Area averaging when shrinking: bilinear aliases badly at 4:1.
            var flags = (width < sourceWidth ? SWS_AREA : SWS_BILINEAR).rawValue
            // swscale's unscaled converter skips the last column of odd widths;
            // accurate rounding opts out of it.
            if width == sourceWidth, sourceWidth & 1 == 1 { flags |= SWS_ACCURATE_RND.rawValue }
            let dstFmt = hdr ? AV_PIX_FMT_X2RGB10LE : AV_PIX_FMT_BGRA
            scaler = sws_getContext(sourceWidth, sourceHeight, AVPixelFormat(rawValue: sourceFormat),
                                    width, height, dstFmt,
                                    Int32(flags), nil, nil, nil)
            scalerKey   = key
            scalerIsHDR = hdr

            if let scaler {
                let srcCS  = Self.swsColorspace(for: frame.pointee.colorspace,
                                                width: sourceWidth, height: sourceHeight)
                let srcRange: Int32 = frame.pointee.color_range == AVCOL_RANGE_JPEG ? 1 : 0
                let srcTable = sws_getCoefficients(srcCS)
                let dstTable = sws_getCoefficients(SWS_CS_DEFAULT) // sRGB
                sws_setColorspaceDetails(scaler,
                                         srcTable, srcRange,
                                         dstTable, 0,   // dstRange=0: limited
                                         0, 1 << 16, 1 << 16)
            }
        }
        guard let scaler else { return nil }

        let stride = Int(width) * 4
        let length = stride * Int(height)
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: length, alignment: 64)
        // Anything the converter leaves unwritten shows as black, not heap garbage.
        buffer.initializeMemory(as: UInt8.self, repeating: 0, count: length)

        var destinations: [UnsafeMutablePointer<UInt8>?] = [
            buffer.assumingMemoryBound(to: UInt8.self), nil, nil, nil
        ]
        var dstStrides: [Int32] = [Int32(stride), 0, 0, 0]
        let planes = frame.pointee.data
        let lines  = frame.pointee.linesize
        var sources: [UnsafePointer<UInt8>?] = [
            UnsafePointer(planes.0), UnsafePointer(planes.1),
            UnsafePointer(planes.2), UnsafePointer(planes.3)
        ]
        var sourceStrides: [Int32] = [lines.0, lines.1, lines.2, lines.3]

        let scaled = sws_scale(scaler, &sources, &sourceStrides,
                               0, sourceHeight, &destinations, &dstStrides)
        guard scaled > 0 else { buffer.deallocate(); return nil }

        let blank = Self.isBlankLuma(frame)
            ?? Self.isBlank(buffer, width: Int(width), height: Int(height), stride: stride, tenBit: hdr)

        var pixels = (buffer: buffer, width: Int(width), height: Int(height))
        if info.quarterTurns != 0 {
            pixels = Self.turned(buffer, width: pixels.width, height: pixels.height,
                                 quarterTurns: info.quarterTurns)
            buffer.deallocate()
        }
        let upright = pixels.buffer
        let uprightStride = pixels.width * 4

        guard let provider = CGDataProvider(dataInfo: nil, data: upright, size: length,
                                            releaseData: { _, data, _ in data.deallocate() })
        else { upright.deallocate(); return nil }

        let image: CGImage?
        if hdr {
            image = Self.makeHDRImage(frame: frame,
                                      buffer: upright, provider: provider,
                                      width: pixels.width, height: pixels.height,
                                      stride: uprightStride)
        } else {
            image = CGImage(
                width: pixels.width, height: pixels.height,
                bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: uprightStride,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo(rawValue:
                    CGImageAlphaInfo.noneSkipFirst.rawValue |
                    CGBitmapInfo.byteOrder32Little.rawValue),
                provider: provider, decode: nil,
                shouldInterpolate: true, intent: .defaultIntent)
        }
        guard let image else { return nil }
        return (image, blank)
    }

    /// Wraps X2RGB10LE pixels in a PQ/HLG `CGImage`, with content headroom
    /// when luminance metadata is available.
    private static func makeHDRImage(frame: UnsafeMutablePointer<AVFrame>,
                                     buffer: UnsafeMutableRawPointer,
                                     provider: CGDataProvider,
                                     width: Int, height: Int,
                                     stride: Int) -> CGImage? {
        let colorSpaceName: CFString
        switch frame.pointee.color_trc {
        case AVCOL_TRC_ARIB_STD_B67: colorSpaceName = CGColorSpace.itur_2100_HLG
        default:                     colorSpaceName = CGColorSpace.itur_2100_PQ
        }
        guard let colorSpace = CGColorSpace(name: colorSpaceName) else { return nil }

        // Without `.RGB101010` CGImage returns nil for 10 bits per component.
        let bitmapInfo = CGBitmapInfo(alpha: .noneSkipFirst, component: .integer,
                                      byteOrder: .order32Little, pixelFormat: .RGB101010)

        // Headroom = peak nits (MaxCLL, else mastering max) over reference
        // white, which CoreGraphics puts at 203 nits for both PQ and HLG.
        let referenceWhite: Float = 203
        var headroom: Float = 0
        if let sd = av_frame_get_side_data(frame, AV_FRAME_DATA_CONTENT_LIGHT_LEVEL),
           sd.pointee.size >= MemoryLayout<AVContentLightMetadata>.size,
           let ptr = sd.pointee.data {
            let cll = ptr.withMemoryRebound(to: AVContentLightMetadata.self, capacity: 1) { $0.pointee }
            if cll.MaxCLL > 0 {
                headroom = max(1, Float(cll.MaxCLL) / referenceWhite)
            }
        }
        if headroom == 0,
           let sd = av_frame_get_side_data(frame, AV_FRAME_DATA_MASTERING_DISPLAY_METADATA),
           sd.pointee.size >= MemoryLayout<AVMasteringDisplayMetadata>.size,
           let ptr = sd.pointee.data {
            let mdm = ptr.withMemoryRebound(to: AVMasteringDisplayMetadata.self, capacity: 1) { $0.pointee }
            if mdm.has_luminance != 0, mdm.max_luminance.den > 0 {
                let maxNits = Double(mdm.max_luminance.num) / Double(mdm.max_luminance.den)
                if maxNits > 0 {
                    headroom = max(1, Float(maxNits) / referenceWhite)
                }
            }
        }

        if headroom > 0 {
            return CGImage(
                headroom: headroom,
                width: width, height: height,
                bitsPerComponent: 10, bitsPerPixel: 32, bytesPerRow: stride,
                space: colorSpace, bitmapInfo: bitmapInfo,
                provider: provider, decode: nil,
                shouldInterpolate: true, intent: .defaultIntent)
        } else {
            return CGImage(
                width: width, height: height,
                bitsPerComponent: 10, bitsPerPixel: 32, bytesPerRow: stride,
                space: colorSpace, bitmapInfo: bitmapInfo,
                provider: provider, decode: nil,
                shouldInterpolate: true, intent: .defaultIntent)
        }
    }

    /// Mean and spread, in 0...1, of the middle third of a plane of luma.
    private struct Band { var mean: Double; var deviation: Double }

    /// Very dark, very bright, or nearly uniform (8-bit: 20, 235, σ 6).
    private static func isFlat(_ band: Band) -> Bool {
        band.mean < 0.078 || band.mean > 0.92 || band.deviation < 0.0235
    }

    /// Blank test on the decoder's Y plane; `nil` unless little-endian planar YUV.
    private static func isBlankLuma(_ frame: UnsafeMutablePointer<AVFrame>) -> Bool? {
        let width = Int(frame.pointee.width), height = Int(frame.pointee.height)
        guard width >= 4, height >= 3,
              let desc = av_pix_fmt_desc_get(AVPixelFormat(rawValue: frame.pointee.format)),
              let plane = frame.pointee.data.0 else { return nil }
        let flags = desc.pointee.flags
        guard flags & UInt64(AV_PIX_FMT_FLAG_PLANAR) != 0,
              flags & UInt64(AV_PIX_FMT_FLAG_RGB) == 0,
              flags & UInt64(AV_PIX_FMT_FLAG_BE) == 0 else { return nil }

        let depth = Int(desc.pointee.comp.0.depth)
        guard depth == 8 || (depth > 8 && depth <= 16) else { return nil }
        let linesize = Int(frame.pointee.linesize.0)
        let wide = depth > 8

        // Studio range: black 16, white 235 (scaled by bit depth).
        let full = frame.pointee.color_range == AVCOL_RANGE_JPEG
        let shift = Double(1 << (depth - 8))
        let black = full ? 0 : 16 * shift
        let span = full ? Double((1 << depth) - 1) : 219 * shift

        var sum = 0.0, squares = 0.0, count = 0.0
        for y in Swift.stride(from: height / 3, to: height * 2 / 3, by: 2) {
            let row = UnsafeRawPointer(plane + y * linesize)
            var x = 0
            while x < width {
                let sample = wide
                    ? Double(row.loadUnaligned(fromByteOffset: x * 2, as: UInt16.self))
                    : Double(row.load(fromByteOffset: x, as: UInt8.self))
                let luma = min(1, max(0, (sample - black) / span))
                sum += luma
                squares += luma * luma
                count += 1
                x += 4
            }
        }
        guard count > 0 else { return nil }
        let mean = sum / count
        let variance = max(0, squares / count - mean * mean)
        return isFlat(Band(mean: mean, deviation: variance.squareRoot()))
    }

    /// Blank test on converted BGRA or X2RGB10 pixels, green-weighted as a stand-in for luma.
    private static func isBlank(_ pixels: UnsafeMutableRawPointer, width: Int, height: Int,
                                stride: Int, tenBit: Bool) -> Bool {
        guard width >= 4, height >= 3 else { return false }
        var sum = 0.0, squares = 0.0, count = 0.0
        for y in Swift.stride(from: height / 3, to: height * 2 / 3, by: 2) {
            let row = UnsafeRawPointer(pixels + y * stride)
            var x = 0
            while x < width {
                let luma: Double
                if tenBit {
                    // 2 unused bits, then R, G, B at 10 bits each (little-endian word).
                    let word = row.loadUnaligned(fromByteOffset: x * 4, as: UInt32.self)
                    let r = Double((word >> 20) & 0x3FF), g = Double((word >> 10) & 0x3FF), b = Double(word & 0x3FF)
                    luma = (r + 2 * g + b) / 4 / 1023
                } else {
                    let p = row.loadUnaligned(fromByteOffset: x * 4, as: UInt32.self)
                    let b = Double(p & 0xFF), g = Double((p >> 8) & 0xFF), r = Double((p >> 16) & 0xFF)
                    luma = (r + 2 * g + b) / 4 / 255
                }
                sum += luma
                squares += luma * luma
                count += 1
                x += 4
            }
        }
        guard count > 0 else { return false }
        let mean = sum / count
        let variance = max(0, squares / count - mean * mean)
        return isFlat(Band(mean: mean, deviation: variance.squareRoot()))
    }

    // MARK: Probe

    private static func probe(
        _ format: UnsafeMutablePointer<AVFormatContext>,
        videoIndex: Int32,
        declaredChannels: [Int]
    ) -> VideoInfo {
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
            // Absurd header aspect ratios would collapse layout to zero width.
            if sar.num > 0, sar.den > 0 {
                let pixelAspect = Double(sar.num) / Double(sar.den)
                if (0.1...10).contains(pixelAspect) { displayAspect *= pixelAspect }
            }
            displayAspect = min(max(displayAspect, 1.0 / 16), 16)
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
        var hasMasteringData = false
        var quarterTurns = 0
        for index in 0..<Int(par.nb_coded_side_data) {
            let side = par.coded_side_data[index]
            switch side.type {
            case AV_PKT_DATA_DISPLAYMATRIX:
                guard let data = side.data, side.size >= 9 * MemoryLayout<Int32>.size else { continue }
                var matrix = [Int32](repeating: 0, count: 9)
                matrix.withUnsafeMutableBytes { $0.copyMemory(from: UnsafeRawBufferPointer(start: data, count: $0.count)) }
                quarterTurns = Self.quarterTurns(forDisplayRotation: av_display_rotation_get(matrix))
            case AV_PKT_DATA_DOVI_CONF:
                guard let data = side.data,
                      side.size >= MemoryLayout<AVDOVIDecoderConfigurationRecord>.size else { continue }
                doviProfile = Int(data.withMemoryRebound(to: AVDOVIDecoderConfigurationRecord.self,
                                                         capacity: 1) { $0.pointee.dv_profile })
            case AV_PKT_DATA_MASTERING_DISPLAY_METADATA, AV_PKT_DATA_CONTENT_LIGHT_LEVEL:
                hasMasteringData = true
            default:
                break
            }
        }

        let isHDR = !transfer.isEmpty || hasMasteringData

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
            let disposition = other.pointee.disposition
            var track = VideoInfo.Track(codecName: name, language: language)
            track.isForced = disposition & AV_DISPOSITION_FORCED != 0
            track.isHearingImpaired = disposition & AV_DISPOSITION_HEARING_IMPAIRED != 0
            track.isCommentary = disposition & AV_DISPOSITION_COMMENT != 0
            switch codecpar.codec_type {
            case AVMEDIA_TYPE_AUDIO:
                track.channels = max(0, Int(codecpar.ch_layout.nb_channels))
                if codecpar.codec_id == AV_CODEC_ID_EAC3, index < declaredChannels.count {
                    track.channels = max(track.channels, declaredChannels[index])
                }
                audio.append(track)
                if sampleRate == nil, codecpar.sample_rate > 0 { sampleRate = Int(codecpar.sample_rate) }
                if channels == nil, track.channels > 0 { channels = track.channels }
            case AVMEDIA_TYPE_SUBTITLE:
                subtitles.append(track)
            default: break
            }
        }

        let sideways = quarterTurns % 2 == 1
        if sideways, displayAspect > 0 { displayAspect = 1 / displayAspect }

        return VideoInfo(
            width: Int(sideways ? par.height : par.width),
            height: Int(sideways ? par.width : par.height),
            quarterTurns: quarterTurns,
            frameRate: frameRate, duration: duration,
            containerName: String(cString: format.pointee.iformat.pointee.name),
            codecName: String(cString: avcodec_get_name(par.codec_id)),
            bitRate: format.pointee.bit_rate,
            isHDR: isHDR, isDolbyVision: doviProfile != nil, doviProfile: doviProfile,
            transferFunctionName: transfer, bitsPerComponent: depth,
            displayAspectRatio: displayAspect,
            audioTracks: audio, subtitleTracks: subtitles,
            chapters: chapters(format),
            audioSampleRate: sampleRate, audioChannels: channels
        )
    }

    /// FFmpeg reports rotation counter-clockwise; non-quarter-turn angles are ignored.
    static func quarterTurns(forDisplayRotation degrees: Double) -> Int {
        guard degrees.isFinite, abs(degrees) <= 360 else { return 0 }
        let turns = (-degrees / 90).rounded()
        guard abs(-degrees - turns * 90) <= 1 else { return 0 }
        return ((Int(turns) % 4) + 4) % 4
    }

    /// Rotated copy of a packed 32-bit picture; the caller owns the buffer.
    static func turned(_ source: UnsafeRawPointer, width: Int, height: Int,
                       quarterTurns: Int) -> (buffer: UnsafeMutableRawPointer, width: Int, height: Int) {
        let count = width * height
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: count * 4, alignment: 64)
        let from = source.assumingMemoryBound(to: UInt32.self)
        let to = buffer.assumingMemoryBound(to: UInt32.self)
        switch quarterTurns {
        case 1:
            // The left column, read bottom to top, becomes the top row.
            for row in 0..<width {
                for column in 0..<height {
                    to[row * height + column] = from[(height - 1 - column) * width + row]
                }
            }
            return (buffer, height, width)
        case 2:
            for index in 0..<count { to[index] = from[count - 1 - index] }
            return (buffer, width, height)
        case 3:
            // The right column, read top to bottom, becomes the top row.
            for row in 0..<width {
                for column in 0..<height {
                    to[row * height + column] = from[column * width + (width - 1 - row)]
                }
            }
            return (buffer, height, width)
        default:
            buffer.copyMemory(from: source, byteCount: count * 4)
            return (buffer, width, height)
        }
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
