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
