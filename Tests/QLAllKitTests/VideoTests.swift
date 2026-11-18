import CoreGraphics
import Foundation
import Testing
@testable import QLAllKit
@testable import QLAllVideoKit

@Suite struct ContactSheetPlanTests {

    @Test func implausibleChaptersAreIgnored() {
        let chapters = (0..<12).map { VideoChapter(start: Double($0) * 1e12, end: Double($0 + 1) * 1e12, title: "c\($0)") }
            + [VideoChapter(start: .nan, end: 1, title: "nan"), VideoChapter(start: -5, end: 1, title: "neg")]
        let plan = ContactSheetPlan.make(duration: 0, chapters: chapters)
        #expect(!plan.slots.contains { $0.time.plausibleSeconds == nil })
    }

    @Test func evenSpreadForLongVideoWithoutChapters() {
        let plan = ContactSheetPlan.make(duration: 7_200, chapters: [])
        #expect(plan.slots.count == ContactSheetPlan.maximumSlots)
        #expect(!plan.fromChapters)
    }

    @Test func singleFrameIsTheThumbnailFrame() {
        // Anything the sheet shows as one picture is the picture Finder shows.
        for duration in [4.0, 30, 61, 120] {
            let plan = ContactSheetPlan.make(duration: duration, chapters: [])
            #expect(plan.slots.count == 1)
            #expect(plan.slots[0].time == RepresentativeFrame.time(duration: duration))
        }
    }

    @Test func representativeFrameRules() {
        #expect(RepresentativeFrame.time(duration: 0) == 0)
        #expect(RepresentativeFrame.time(duration: .nan) == 0)
        #expect(RepresentativeFrame.time(duration: 4) == 2)        // short clip: midpoint
        #expect(RepresentativeFrame.time(duration: 60) == 6)       // 10 %
        #expect(RepresentativeFrame.time(duration: 7_200) == 90)   // never deeper than 90 s
    }

    @Test func frameCountFollowsLength() {
        #expect(ContactSheetPlan.evenCount(duration: 60) == 1)
        #expect(ContactSheetPlan.evenCount(duration: 180) == 2)
        #expect(ContactSheetPlan.evenCount(duration: 7_200) == ContactSheetPlan.maximumSlots)
        #expect(ContactSheetPlan.maximumSlots == 12)
    }

    @Test func timecodeSurvivesHostileValues() {
        #expect(VideoDocument.timecode(9e18) == "--:--")
        #expect(VideoDocument.timecode(271) == "4:31")
    }

    @Test func thinnedChaptersKeepTheirOwnNumbers() {
        let chapters = (0..<30).map { VideoChapter(start: Double($0) * 60, end: Double($0 + 1) * 60, title: "") }
        let plan = ContactSheetPlan.make(duration: 1_800, chapters: chapters)
        #expect(plan.fromChapters)
        #expect(plan.chapterCount == 30)
        #expect(plan.slots.map(\.chapterNumber) == [1, 3, 6, 8, 11, 13, 16, 18, 21, 23, 26, 28])
        // Three seconds into the chapter, past the title card.
        #expect(plan.slots[1].time == 123)
    }

    @Test func evenSpreadHasNoChapterNumbers() {
        let plan = ContactSheetPlan.make(duration: 7_200, chapters: [])
        #expect(plan.chapterCount == 0)
        #expect(plan.slots.allSatisfy { $0.chapterNumber == nil })
    }
}

@Suite struct ThumbnailGeometryTests {

    private let box = CGSize(width: 256, height: 256)

    @Test func ordinaryAspectsFillOneSide() {
        #expect(ThumbnailGeometry.fit(aspectRatio: 2, in: box) == CGSize(width: 256, height: 128))
        #expect(ThumbnailGeometry.fit(aspectRatio: 0.5, in: box) == CGSize(width: 128, height: 256))
    }

    @Test func extremeAspectsNeverCollapseToZero() {
        let tall = ThumbnailGeometry.fit(aspectRatio: 1e-6, in: box)
        #expect(tall.width >= 1 && tall.height == 256)
        let wide = ThumbnailGeometry.fit(aspectRatio: 1e6, in: box)
        #expect(wide.height >= 1 && wide.width == 256)
    }

    @Test func nonsenseAspectsFallBackToTheBox() {
        for aspect in [0, -1, CGFloat.nan, .infinity] {
            #expect(ThumbnailGeometry.fit(aspectRatio: aspect, in: box) == box)
        }
    }
}

/// Uncompressed YUV4MPEG2, the one video format small enough to write by hand:
/// a text header, then `FRAME\n` and three raw planes per picture.
private enum Y4M {

    /// Luma is a top-to-bottom ramp, so every row is one flat colour and the
    /// picture as a whole is not mistaken for a blank frame.
    static func data(width: Int, height: Int, frames: Int = 2, header: String? = nil) -> Data {
        var data = Data((header ?? "YUV4MPEG2 W\(width) H\(height) F25:1 Ip A1:1 C420jpeg\n").utf8)
        let chroma = ((width + 1) / 2) * ((height + 1) / 2)
        var luma = [UInt8]()
        for row in 0..<height {
            luma += [UInt8](repeating: UInt8(64 + (row * 128) / max(height, 1)), count: width)
        }
        for _ in 0..<frames {
            data.append(Data("FRAME\n".utf8))
            data.append(contentsOf: luma)
            data.append(Data(repeating: 128, count: 2 * chroma))
        }
        return data
    }

    /// The image as 8-bit RGBA rows, whatever its own pixel layout is.
    static func rgba(_ image: CGImage) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height,
                bitsPerComponent: 8, bytesPerRow: image.width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return pixels
    }
}

@Suite struct MediaFileTests {

    @Test func opensAndDecodesAFrame() throws {
        let fixture = try Fixture()
        let url = try fixture.file("clip.y4m", Y4M.data(width: 64, height: 48))
        let file = try MediaFile(url: url)
        #expect(file.info.width == 64)
        #expect(file.info.height == 48)
        let image = try #require(file.frame(at: 0))
        #expect(image.width == 64 && image.height == 48)
    }

    @Test func outputIsCappedInBothDirections() throws {
        let fixture = try Fixture()
        let url = try fixture.file("clip.y4m", Y4M.data(width: 64, height: 48))
        let narrow = try #require(try MediaFile(url: url).frame(at: 0, maxWidth: 32))
        #expect(narrow.width == 32 && narrow.height == 24)
        let short = try #require(try MediaFile(url: url).frame(at: 0, maxHeight: 12))
        #expect(short.height <= 12 && short.width <= 16)
    }

    /// swscale's unscaled YUV→RGB converter writes pixels in pairs and never
    /// reaches the last column of an odd-width picture.
    @Test func oddWidthPaintsTheLastColumn() throws {
        let fixture = try Fixture()
        let url = try fixture.file("odd.y4m", Y4M.data(width: 33, height: 32))
        let image = try #require(try MediaFile(url: url).frame(at: 0))
        #expect(image.width == 33)
        let pixels = Y4M.rgba(image)
        for row in 0..<image.height {
            let last = Int(pixels[(row * 33 + 32) * 4])
            let neighbour = Int(pixels[(row * 33 + 31) * 4])
            #expect(abs(last - neighbour) <= 2, "row \(row): \(last) next to \(neighbour)")
        }
    }

    @Test func emptyAndGarbageFilesAreRefused() throws {
        let fixture = try Fixture()
        let empty = try fixture.file("empty.mkv", Data())
        #expect(throws: (any Error).self) { try MediaFile(url: empty) }
        let garbage = try fixture.file("garbage.mkv", Data((0..<4_096).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }))
        #expect(throws: (any Error).self) { try MediaFile(url: garbage) }
    }

    /// A header may declare any picture size; the decoder must not be asked
    /// to allocate it.
    @Test func absurdPictureSizeIsNotDecoded() throws {
        let fixture = try Fixture()
        let header = "YUV4MPEG2 W20000 H20000 F25:1 Ip A1:1 C420jpeg\n"
        let url = try fixture.file("huge.y4m", Y4M.data(width: 16, height: 16, header: header))
        #expect((try? MediaFile(url: url))?.frame(at: 0) == nil)
    }

    @Test func absurdPixelAspectStillGivesAThumbnail() async throws {
        let fixture = try Fixture()
        let header = "YUV4MPEG2 W64 H48 F25:1 Ip A1:100000 C420jpeg\n"
        let url = try fixture.file("thin.y4m", Y4M.data(width: 64, height: 48, header: header))
        let aspect = try MediaFile(url: url).info.displayAspectRatio
        #expect((1.0 / 16...16).contains(aspect))

        let plan = try await VideoThumbnailRenderer().plan(
            url: url, maximumSize: CGSize(width: 256, height: 256), scale: 2)
        #expect(plan.contextSize.width >= 1 && plan.contextSize.height >= 1)
    }
}

@Suite struct VideoRotationTests {

    @Test func displayRotationBecomesClockwiseQuarterTurns() {
        // FFmpeg counts counter-clockwise; a portrait phone clip says -90.
        #expect(MediaFile.quarterTurns(forDisplayRotation: -90) == 1)
        #expect(MediaFile.quarterTurns(forDisplayRotation: 90) == 3)
        #expect(MediaFile.quarterTurns(forDisplayRotation: 180) == 2)
        #expect(MediaFile.quarterTurns(forDisplayRotation: -180) == 2)
        #expect(MediaFile.quarterTurns(forDisplayRotation: -89.6) == 1)
        #expect(MediaFile.quarterTurns(forDisplayRotation: 0) == 0)
        #expect(MediaFile.quarterTurns(forDisplayRotation: 360) == 0)
    }

    @Test func otherAnglesLeaveThePictureAlone() {
        #expect(MediaFile.quarterTurns(forDisplayRotation: 45) == 0)
        #expect(MediaFile.quarterTurns(forDisplayRotation: -80) == 0)
        #expect(MediaFile.quarterTurns(forDisplayRotation: .nan) == 0)
        #expect(MediaFile.quarterTurns(forDisplayRotation: .infinity) == 0)
        #expect(MediaFile.quarterTurns(forDisplayRotation: 1e12) == 0)
    }

    /// A 3 × 2 picture:  1 2 3
    ///                   4 5 6
    private func turned(_ quarterTurns: Int) -> (pixels: [UInt32], width: Int, height: Int) {
        let source: [UInt32] = [1, 2, 3, 4, 5, 6]
        return source.withUnsafeBytes { bytes in
            let result = MediaFile.turned(bytes.baseAddress!, width: 3, height: 2, quarterTurns: quarterTurns)
            defer { result.buffer.deallocate() }
            let pixels = Array(UnsafeBufferPointer(start: result.buffer.assumingMemoryBound(to: UInt32.self),
                                                   count: 6))
            return (pixels, result.width, result.height)
        }
    }

    @Test func oneTurnPutsTheLeftEdgeOnTop() {
        let result = turned(1)
        #expect(result.width == 2)
        #expect(result.height == 3)
        #expect(result.pixels == [4, 1, 5, 2, 6, 3])
    }

    @Test func twoTurnsReverseThePicture() {
        let result = turned(2)
        #expect(result.width == 3)
        #expect(result.height == 2)
        #expect(result.pixels == [6, 5, 4, 3, 2, 1])
    }

    @Test func threeTurnsPutTheRightEdgeOnTop() {
        let result = turned(3)
        #expect(result.width == 2)
        #expect(result.height == 3)
        #expect(result.pixels == [3, 6, 2, 5, 1, 4])
    }

    @Test func noTurnIsACopy() {
        #expect(turned(0).pixels == [1, 2, 3, 4, 5, 6])
    }
}

@Suite struct VideoTrackSummaryTests {

    @Test func languageCodesBecomeNames() {
        #expect(VideoDocument.languageName("hun") == "Hungarian")
        #expect(VideoDocument.languageName("eng") == "English")
        #expect(VideoDocument.languageName("ger") == "German")
        #expect(VideoDocument.languageName("fre") == "French")
        #expect(VideoDocument.languageName(" EN ") == "English")
    }

    @Test func placeholderCodesAreNoLanguage() {
        #expect(VideoDocument.languageName(nil) == nil)
        #expect(VideoDocument.languageName("") == nil)
        #expect(VideoDocument.languageName("und") == nil)
        #expect(VideoDocument.languageName("mul") == nil)
        #expect(VideoDocument.languageName("zxx") == nil)
        #expect(VideoDocument.languageName("a\u{202E}b") == nil)
        #expect(VideoDocument.languageName(String(repeating: "x", count: 4_000)) == nil)
    }

    @Test func audioTrackSaysLanguageCodecAndChannels() {
        let track = VideoInfo.Track(codecName: "eac3", language: "hun", channels: 6)
        #expect(VideoDocument.audioLabel(track) == "Hungarian E-AC-3 5.1")
        let commentary = VideoInfo.Track(codecName: "aac", language: "eng", channels: 2, isCommentary: true)
        #expect(VideoDocument.audioLabel(commentary) == "English AAC Stereo (commentary)")
        #expect(VideoDocument.audioLabel(.init(codecName: "dts", language: nil)) == "DTS")
    }

    @Test func subtitleTrackSaysLanguageAndKind() {
        #expect(VideoDocument.subtitleLabel(.init(codecName: "subrip", language: "hun")) == "Hungarian")
        #expect(VideoDocument.subtitleLabel(.init(codecName: "subrip", language: "eng", isForced: true))
                == "English (forced)")
        #expect(VideoDocument.subtitleLabel(.init(codecName: "subrip", language: "eng", isHearingImpaired: true))
                == "English (SDH)")
        #expect(VideoDocument.subtitleLabel(.init(codecName: "hdmv_pgs_subtitle", language: nil)) == "PGS")
    }

    @Test func repeatsFoldAndLongListsAreCut() {
        #expect(VideoDocument.listing(["English", "Hungarian", "English"], limit: 4) == "English ×2, Hungarian")
        #expect(VideoDocument.listing(["a", "b", "c", "d"], limit: 2) == "a, b, +2 more")
        #expect(VideoDocument.listing([], limit: 2) == "")
    }

    @Test func oneAudioTrackStaysOnTheFirstLine() {
        let audio = [VideoInfo.Track(codecName: "aac", language: "eng", channels: 2)]
        #expect(VideoDocument.trackSummary(audio: audio, subtitles: []) == nil)
        #expect(VideoDocument.trackSummary(audio: [], subtitles: []) == nil)
    }

    @Test func severalTracksGetTheirOwnLine() throws {
        let summary = try #require(VideoDocument.trackSummary(
            audio: [.init(codecName: "eac3", language: "hun", channels: 8),
                    .init(codecName: "dts", language: "eng", channels: 6)],
            subtitles: [.init(codecName: "subrip", language: "hun"),
                        .init(codecName: "subrip", language: "eng", isForced: true)]))
        #expect(summary.contains("Audio: Hungarian E-AC-3 7.1, English DTS 5.1"))
        #expect(summary.contains("Subtitles: Hungarian, English (forced)"))
    }
}

@Suite struct ThumbnailFrameSearchTests {

    private let deadline = ContinuousClock.now + .seconds(60)

    private func search(duration: Double, _ pictures: [Double: (String, Bool)]) -> (found: String?, asked: [Double]) {
        var asked: [Double] = []
        let found = VideoThumbnailRenderer.frame(duration: duration, deadline: deadline) { position, _ in
            asked.append(position)
            return pictures[position].map { (image: $0.0, isBlank: $0.1) }
        }
        return (found, asked)
    }

    @Test func aGoodFirstFrameEndsTheSearch() {
        let result = search(duration: 600, [60: ("tenth", false)])
        #expect(result.found == "tenth")
        #expect(result.asked == [60])
    }

    @Test func aFlatFrameSendsTheSearchFurtherIn() {
        let result = search(duration: 600, [60: ("black", true), 150: ("quarter", false)])
        #expect(result.found == "quarter")
        #expect(result.asked == [60, 150])
    }

    @Test func halfwayIsTriedLast() {
        let result = search(duration: 600, [60: ("black", true), 150: ("black too", true), 300: ("half", false)])
        #expect(result.found == "half")
        #expect(result.asked == [60, 150, 300])
    }

    @Test func aVideoThatIsFlatThroughoutStillGetsItsFrame() {
        let result = search(duration: 600, [60: ("black", true), 150: ("black too", true)])
        #expect(result.found == "black")
        #expect(result.asked == [60, 150, 300])
    }

    @Test func shortClipDoesNotAskForTheSameFrameTwice() {
        // Under ten seconds the representative frame is already the midpoint.
        let result = search(duration: 8, [4: ("black", true), 2: ("quarter", false)])
        #expect(result.found == "quarter")
        #expect(result.asked == [4, 2])
    }

    @Test func unseekableFileFallsBackToItsStart() {
        let result = search(duration: 600, [0: ("start", false)])
        #expect(result.found == "start")
        #expect(result.asked == [60, 5, 0])
    }

    @Test func nothingDecodableIsNothing() {
        #expect(search(duration: 600, [:]).found == nil)
    }
}

@Suite struct TransportStreamGuardTests {

    @Test func typeScriptIsRefused() throws {
        let fixture = try Fixture()
        let url = try fixture.file("main.ts", String(repeating: "export const x = 1;\n", count: 30))
        #expect(throws: QLAllError.self) { try TransportStreamGuard.check(url) }
    }

    @Test func realTransportStreamPasses() throws {
        let fixture = try Fixture()
        var packet = [UInt8](repeating: 0xFF, count: 188)
        packet[0] = 0x47
        let url = try fixture.file("rec.ts", Data(packet + packet))
        #expect(throws: Never.self) { try TransportStreamGuard.check(url) }
    }

    /// A capture cut from the middle of a broadcast starts mid-packet.
    @Test func streamThatStartsMidPacketPasses() throws {
        let fixture = try Fixture()
        var packet = [UInt8](repeating: 0xFF, count: 188)
        packet[0] = 0x47
        let stream = [UInt8](repeating: 0, count: 37) + Array(repeating: packet, count: 5).flatMap { $0 }
        let url = try fixture.file("cut.ts", Data(stream))
        #expect(throws: Never.self) { try TransportStreamGuard.check(url) }
    }

    @Test func timestampedPacketsPass() throws {
        let fixture = try Fixture()
        var packet = [UInt8](repeating: 0xFF, count: 192)
        packet[4] = 0x47
        let url = try fixture.file("bd.ts", Data(Array(repeating: packet, count: 5).flatMap { $0 }))
        #expect(throws: Never.self) { try TransportStreamGuard.check(url) }
    }

    @Test func shortFileIsRefused() throws {
        let fixture = try Fixture()
        let url = try fixture.file("tiny.ts", "export {}\n")
        #expect(throws: QLAllError.self) { try TransportStreamGuard.check(url) }
    }

    @Test func otherExtensionsAreNotSniffed() throws {
        let fixture = try Fixture()
        let url = try fixture.file("notes.mkv", "export const x = 1;\n")
        #expect(throws: Never.self) { try TransportStreamGuard.check(url) }
    }
}
