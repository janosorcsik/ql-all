import CoreGraphics
import Foundation
import Testing
@testable import QLAllKit

// Hostile inputs for the NFO thumbnail, the subtitle parser and the MOBI
// reader. Each of these crashed, stalled or allocated without bound before
// its fix; they are kept small so the whole file runs in about a second.

// MARK: - NFO thumbnail

@Suite struct NFOThumbnailHardeningTests {

    /// 9 × 16 px per character at the art font's native size.
    private static let cellPixels = 9 * 16

    @Test func oneLongLineGivesABoundedRaster() throws {
        let lines = [String(repeating: "A", count: 12_000)] + [String](repeating: "x", count: 400)
        let layout = ThumbnailCanvas.layoutMonospace(lines: lines, in: CGSize(width: 512, height: 512),
                                                     theme: .asciiArt, inset: 15)
        #expect(layout.columns == ThumbnailCanvas.maximumColumns)
        #expect(layout.lines.allSatisfy { $0.count <= layout.columns })
        #expect(layout.lines.count <= ThumbnailCanvas.maximumRows)

        let raster = try #require(layout.raster)
        // This layout was 108,000 px wide: 2.7 GB for a 12 KB file.
        #expect(raster.width * raster.height
                <= Self.cellPixels * ThumbnailCanvas.maximumColumns * ThumbnailCanvas.maximumRows)
    }

    @Test func tallArtOnAHugeTileIsBoundedToo() {
        let lines = [String](repeating: String(repeating: "█", count: 300), count: 5_000)
        let layout = ThumbnailCanvas.layoutMonospace(lines: lines, in: CGSize(width: 16_384, height: 16_384),
                                                     theme: .asciiArt, inset: 4)
        #expect(layout.columns == ThumbnailCanvas.maximumColumns)
        #expect(layout.lines.count == ThumbnailCanvas.maximumRows)
    }

    @Test func ordinaryArtKeepsItsGrid() throws {
        let lines = [String](repeating: String(repeating: "▓", count: 80), count: 30)
        let layout = ThumbnailCanvas.layoutMonospace(lines: lines, in: CGSize(width: 512, height: 512),
                                                     theme: .asciiArt, inset: 15)
        #expect(layout.columns == 80)
        #expect(layout.lines == lines)
        #expect(layout.raster != nil)
    }

    @Test func hungarianTextInACP437ArtFileKeepsBothAlphabets() throws {
        let fixture = try Fixture()
        let bytes: [UInt8] = [0xDB, 0xDB, 0x20, 0xB3, 0x20] + Array("A v".utf8) + [0xE9] + Array("gs".utf8)
            + [0xF5] + Array(" lista ".utf8) + [0xD5, 0x52, 0x20, 0xB3, 0xDB, 0xDB, 0x0A]
        let url = try fixture.file("hu.nfo", Data(bytes))
        let document = try NFODocument(url: url)
        #expect(document.lines == ["██ │ A végső lista ŐR │██"])
    }

    @Test func tallArtIsShownWholeInANarrowerTile() async throws {
        let fixture = try Fixture()
        let text = String(repeating: String(repeating: "▓", count: 80) + "\r\n", count: 200)
        let url = try fixture.file("poster.nfo", text)

        let tile = CGSize(width: 512, height: 512)
        let plan = try await NFOThumbnailRenderer(showsWholeArt: true).plan(url: url, maximumSize: tile, scale: 2)
        #expect(plan.contextSize.height == tile.height)
        #expect(plan.contextSize.width < tile.width / 2)
    }

    @Test func finderTileShowsTheTopOfTallArtInAPortraitTile() async throws {
        let fixture = try Fixture()
        let text = String(repeating: String(repeating: "▓", count: 80) + "\r\n", count: 200)
        let url = try fixture.file("poster.nfo", text)

        let tile = CGSize(width: 512, height: 512)
        let plan = try await NFOThumbnailRenderer().plan(url: url, maximumSize: tile, scale: 2)
        #expect(plan.contextSize == CGSize(width: 314, height: 512))
    }

    @Test func planForAWideFileFitsTheTile() async throws {
        let fixture = try Fixture()
        let text = String(repeating: "A", count: 100_000) + "\r\n" + String(repeating: "x\r\n", count: 400)
        let url = try fixture.file("wide.nfo", text)

        let tile = CGSize(width: 256, height: 256)
        let plan = try await NFOThumbnailRenderer().plan(url: url, maximumSize: tile, scale: 2)
        #expect(plan.contextSize.width <= tile.width)
        #expect(plan.contextSize.height <= tile.height)
    }

    /// Mean linear-light level of 80 × 25 `▒` drawn through the thumbnail path
    /// into a square tile of `side` pixels.
    private static func shadeLevel(side: Int, maximumFontSize: CGFloat) throws -> Double {
        let lines = [String](repeating: String(repeating: "▒", count: 80), count: 25)
        let size = CGSize(width: side, height: side)
        let layout = ThumbnailCanvas.layoutMonospace(lines: lines, in: size, theme: .asciiArt,
                                                     inset: 0, maximumFontSize: maximumFontSize)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: side, height: side,
                                             bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ThumbnailCanvas.drawMonospace(layout, in: context, size: size, inset: 0)
        let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)

        // The block sits at the top of the tile; sample its middle half.
        let blockWidth = Int(layout.advance * 80), blockHeight = Int(layout.lineHeight * 25)
        var sum = 0.0, count = 0.0
        for y in (blockHeight / 4)..<(blockHeight * 3 / 4) {
            for x in (blockWidth / 4)..<(blockWidth * 3 / 4) {
                let encoded = Double(pixels[(y * side + x) * 4]) / 255
                sum += encoded <= 0.04045 ? encoded / 12.92 : pow((encoded + 0.055) / 1.055, 2.4)
                count += 1
            }
        }
        return sum / count
    }

    /// Shade glyphs are dither patterns. Averaged on gamma-encoded values they
    /// came out at less than half the light, so the icon was darker than the art.
    @Test func shadeGlyphsKeepTheirBrightnessWhenScaledDown() throws {
        let native = try Self.shadeLevel(side: 720, maximumFontSize: 16)
        let small = try Self.shadeLevel(side: 180, maximumFontSize: 16)
        #expect(native > 0.05)
        #expect(abs(small / native - 1) < 0.1)
    }
}

// MARK: - Subtitles

@Suite struct SubtitleHardeningTests {

    private func parse(_ name: String, _ text: String) throws -> SubtitleDocument {
        let fixture = try Fixture()
        return try SubtitleDocument(url: fixture.file(name, text))
    }

    private static let ttmlHead = "<tt xmlns=\"http://www.w3.org/ns/ttml\"><body>"
    private static let ttmlTail = "</body></tt>"

    /// Each of these reached `UInt(Double)` inside SwiftSubtitles with a
    /// value it traps on. The cue with the bad time goes; the rest stay.
    @Test(arguments: [
        ("nan.sub", "{0}{25}fine\n{nan}{25}Hello\n"),
        ("negative.sub", "{0}{25}fine\n{-100}{25}Hello\n"),
        ("huge.sub", "{0}{25}fine\n{99999999999999999999999}{25}Hello\n"),
        ("infinite.sub", "{0}{25}fine\n{10}{inf}Hello\n"),
        ("exponent.sub", "{0}{25}fine\n{1e30}{2e30}Hello\n"),
        ("hex.sub", "{0}{25}fine\n{0x1p70}{1}Hello\n"),
        ("shifted.sub", "{0}{25}fine\n{}{nan}{5}Hello\n"),
        // The mark is the file's own once the line above it is dropped.
        ("marks.sub", "{1}{1}25\n\u{FEFF}{1e400}{50}Hello\n{0}{25}fine\n"),
        ("more-marks.sub", "\u{FEFF}\u{FEFF}\u{FEFF}{nan}{1}Hello\n{0}{25}fine\n"),
        ("negative.ass", "[Events]\nFormat: Start, End, Text\nDialogue: 0:00:01.00,0:00:02.00,fine\nDialogue: -5000,0,Hello\n"),
        ("negative.ssa", "[Events]\nFormat: Start, End, Text\nDialogue: 0:00:01.00,0:00:02.00,fine\nDialogue: 0,-5000,Hello\n"),
        // Past 59 the library only asserts, which is still a crash in a debug build.
        ("minutes.ass", "[Events]\nFormat: Start, End, Text\nDialogue: 0:00:01.00,0:00:02.00,fine\nDialogue: 0:99:00.00,0:99:75.00,Hello\n"),
        ("seconds.lrc", "[00:01.00]fine\n[00:99.00]Hello\n"),
    ])
    func unrepresentableTimesAreDroppedNotTrappedOn(name: String, text: String) throws {
        #expect(try parse(name, text).entries.map(\.text) == ["fine"])
    }

    private static func run(_ unit: String, _ count: Int) -> String {
        String(repeating: unit, count: count)
    }

    // Looked up by name: the test log prints every argument in full.
    private static let badTTML: [String: String] = [
        "huge offset": "<p begin=\"1s\" end=\"2s\">fine</p><p begin=\"99999999999999999999s\" end=\"1s\">x</p>",
        "character references": "<p begin=\"\(run("&#57;", 22))s\" end=\"1s\">x</p>",
        "infinite": "<p begin=\"\(run("9", 400))s\" end=\"1s\">x</p>",
        "long duration": "<p begin=\"1s\" dur=\"\(run("1", 60_000))\">x</p>",
    ]

    /// TTML is XML and cannot be edited a line at a time, so it is refused.
    @Test(arguments: badTTML.keys.sorted())
    func unrepresentableTTMLTimesAreRefused(name: String) throws {
        let body = try #require(Self.badTTML[name])
        #expect(throws: QLAllError.self) {
            try parse("bad.ttml", Self.ttmlHead + body + Self.ttmlTail)
        }
    }

    @Test func threeByteOrderMarksDoNotHideATTMLTime() {
        let text = "\u{FEFF}\u{FEFF}\u{FEFF}" + Self.ttmlHead
            + "<p begin=\"99999999999999999999s\" end=\"1s\">x</p>" + Self.ttmlTail
        #expect(throws: QLAllError.self) { try parse("marks.ttml", text) }
    }

    /// Release builds computed with these; debug builds asserted. Now the
    /// overflow is carried before the library sees the line.
    @Test(arguments: [
        ("minutes.srt", "1\n00:00:01,000 --> 00:00:02,000\nfine\n\n2\n00:99:00,000 --> 00:99:75,000\nlate\n\n"),
        ("minutes.vtt", "WEBVTT\n\n00:01.000 --> 00:02.000\nfine\n\n99:00.000 --> 99:75.000\nlate\n\n"),
        ("minutes.sbv", "0:00:01.000,0:00:02.000\nfine\n\n0:99:00.000,0:99:75.000\nlate\n\n"),
    ])
    func minutesAndSecondsPastFiftyNineAreCarried(name: String, text: String) throws {
        let entries = try parse(name, text).entries
        #expect(entries.map(\.text) == ["fine", "late"])
        // 99 minutes, and 99 minutes 75 seconds.
        #expect(entries.map(\.start) == [1, 5_940])
        #expect(entries.map(\.end) == [2, 6_015])
        #expect(entries.last?.startText == "01:39:00.000")
    }

    private static let slow: [String: String] = [
        "digits.srt": "1\n\(run("1", 60_000))\n\n",
        "digits.vtt": "WEBVTT\n\n\(run(run("1", 20_000) + "\n\n", 4))",
        "arabic.vtt": "WEBVTT\n\n\(run(run("\u{661}", 20_000) + "\n\n", 4))",
        "digits.sbv": "\(run("1", 60_000))\ntext\n\n",
        "digits.ass": "[Events]\nFormat: Start, End, Text\nDialogue: \(run("1", 60_000)),0:00:01.00,x\n",
        "brackets.ass": "[Events]\nFormat: Start, End, Text\n\(run("[", 60_000))\n",
        // And these two were quadratic outside any regex.
        "breaks.sub": "{0}{25}\(run("x|", 200_000))\n",
        "tags.lrc": "\(run("[00:01.00]", 50_000))\(run("y", 100_000))\n",
    ]

    /// The library's unanchored time regexes took minutes over these.
    @Test(arguments: slow.keys.sorted())
    func pathologicalLinesFinishQuickly(name: String) throws {
        let text = try #require(Self.slow[name])
        let elapsed = ContinuousClock().measure { _ = try? parse(name, text) }
        #expect(elapsed < .seconds(5))
    }

    @Test func aFloodOfCuesStopsAtTheLimit() throws {
        let text = String(repeating: "[00:01.00]x\n", count: SubtitleDocument.cueLimit + 500)
        let safe = try #require(try SubtitleSanitizer.sanitize(text, format: "lrc"))
        #expect(safe.isTruncated)
        #expect(safe.text.split(separator: "\n").count == SubtitleDocument.cueLimit)
    }

    @Test func formatsTheLibraryWasNeverMeantToSeeAreRefused() {
        #expect(throws: QLAllError.self) { try parse("cues.csv", "1,00:00:01.000,00:00:02.000,x\n") }
    }

    // Ordinary files, to pin down that the pass in front of the library
    // changes nothing about them.

    @Test func subRip() throws {
        let entries = try parse("ok.srt", """
            1
            00:00:01,000 --> 00:00:04,200  X1:100 X2:200 Y1:300 Y2:400
            Hello there.

            7
            01:02:03,456 --> 01:02:05,000
            Two
            rows, and 12345678901234567890 --> in the text

            """).entries
        #expect(entries.map(\.index) == [1, 7])
        #expect(entries.map(\.rangeText) == ["00:00:01.000 → 00:00:04.200", "01:02:03.456 → 01:02:05.000"])
        #expect(entries.map(\.text) == ["Hello there.", "Two · rows, and 12345678901234567890 --> in the text"])
    }

    @Test func webVTT() throws {
        let entries = try parse("ok.vtt", """
            WEBVTT - title

            NOTE
            00:00:00.000 --> 00:00:09.000 is only a comment

            00:01.000 --> 00:04.000
            No hours

            intro
            00:00:05.000 --> 00:00:09.000 position:10%,line-left align:left
            <v Roger Bingham>We are in New York City

            """).entries
        #expect(entries.map(\.start) == [1, 5])
        #expect(entries.map(\.end) == [4, 9])
        #expect(entries.map(\.text) == ["No hours", "We are in New York City"])
        #expect(entries.map(\.speaker) == [nil, "Roger Bingham"])
    }

    @Test func subViewer() throws {
        let entries = try parse("ok.sbv", "0:00:01.000,0:00:03.500\nFirst\n\n1:02:03.456,1:02:05.000\nSecond\nrow\n").entries
        #expect(entries.map(\.start) == [1, 3723.456])
        #expect(entries.map(\.text) == ["First", "Second · row"])
    }

    @Test func lyrics() throws {
        let entries = try parse("ok.lrc", "[ti:Song]\n[00:01.00]First\n[00:05.50][01:10.250]Twice\nno tag\n").entries
        #expect(entries.map(\.start) == [1, 5.5, 70.25])
        #expect(entries.map(\.text) == ["First", "Twice", "Twice"])
    }

    @Test func subStationAlpha() throws {
        let entries = try parse("ok.ass", """
            [Script Info]
            ScriptType: v4.00+

            [V4+ Styles]
            Format: Name, Fontname, Fontsize
            Style: Default,Arial,20

            [Events]
            Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
            Dialogue: 0,0:00:01.00,0:00:03.50,Default,Alice,0,0,0,,Hello
            Dialogue: -1,1:02:03.45,1:02:05.00,Default,,-10,0,0,,Negative layer and margin
            Dialogue: 0,2500,4000,Default,,0,0,0,,Milliseconds

            """).entries
        #expect(entries.map(\.start) == [1, 2.5, 3723.45])
        #expect(entries.map(\.text) == ["Hello", "Milliseconds", "Negative layer and margin"])
    }

    @Test func timedText() throws {
        let entries = try parse("ok.ttml", Self.ttmlHead + """
            <div><p begin="00:00:01.000" end="00:00:03.500">First &amp; foremost</p>
            <p begin="3.0333333333333334s" end="12.5s">Long fraction</p></div>
            """ + Self.ttmlTail).entries
        #expect(entries.map(\.end) == [3.5, 12.5])
        #expect(entries.map(\.startText) == ["00:00:01.000", "00:00:03.033"])
        #expect(entries.map(\.text) == ["First & foremost", "Long fraction"])
    }

    @Test func microDVDIsTimedAtTwentyFourFramesUnlessItSaysOtherwise() throws {
        let plain = try parse("plain.sub", "{24}{48}One\n{60}{120}Two|rows\n").entries
        #expect(plain.map(\.start) == [1, 2.5])
        #expect(plain.map(\.text) == ["One", "Two · rows"])

        // The conventional first line states the rate and is not a cue.
        let declared = try parse("declared.sub", "{1}{1}25\n{25}{50}One\n").entries
        #expect(declared.map(\.start) == [1])
        #expect(declared.map(\.text) == ["One"])

        // A frame count that is not a rate is an ordinary cue.
        #expect(try parse("cue.sub", "{1}{1}nan\n{24}{48}One\n").entries.count == 2)
    }
}

// MARK: - MOBI

@Suite struct MOBIHardeningTests {

    private static func be16(_ value: Int) -> [UInt8] { [UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)] }
    private static func be32(_ value: Int) -> [UInt8] { be16(value >> 16) + be16(value) }

    /// A Palm database holding one book. `encoding == nil` leaves the MOBI
    /// header out, which makes it plain PalmDOC.
    private static func book(
        records: [[UInt8]], compression: Int = 1, textLength: Int? = nil, recordSize: Int = 4096,
        encoding: Int? = 65001, exth: [(type: Int, value: [UInt8])] = [], exthCount: Int? = nil,
        fullName: [UInt8] = []
    ) -> Data {
        var first = be16(compression) + [0, 0] + be32(textLength ?? records.reduce(0) { $0 + $1.count })
            + be16(records.count) + be16(recordSize) + be16(0) + [0, 0]
        if let encoding {
            var header = [UInt8]("MOBI".utf8) + be32(232) + [UInt8](repeating: 0, count: 224)
            var metadata: [UInt8] = []
            if !exth.isEmpty {
                let body = exth.flatMap { be32($0.type) + be32($0.value.count + 8) + $0.value }
                metadata = [UInt8]("EXTH".utf8) + be32(body.count + 12) + be32(exthCount ?? exth.count) + body
                header.replaceSubrange(0x70..<0x74, with: be32(0x40))
            }
            header.replaceSubrange(12..<16, with: be32(encoding))
            header.replaceSubrange(0x44..<0x48, with: be32(16 + 232 + metadata.count))
            header.replaceSubrange(0x48..<0x4C, with: be32(fullName.count))
            header.replaceSubrange(0x5C..<0x60, with: be32(0xFFFF_FFFF))
            first += header + metadata + fullName
        }

        let all = [first] + records
        var data = [UInt8]("Database name".utf8) + [UInt8](repeating: 0, count: 76 - 13) + be16(all.count)
        var offset = 78 + all.count * 8 + 2
        for record in all {
            data += be32(offset) + [0, 0, 0, 0]
            offset += record.count
        }
        return Data(data + [0, 0] + all.joined())
    }

    private func parse(_ data: Data) throws -> MOBIDocument {
        let fixture = try Fixture()
        return try MOBIDocument(url: fixture.file("book.mobi", data))
    }

    private static func split(_ text: [UInt8]) -> [[UInt8]] {
        stride(from: 0, to: text.count, by: 4096).map { Array(text[$0..<min($0 + 4096, text.count)]) }
    }

    /// PalmDOC made of literal runs only: a count of 1...8, then that many bytes.
    private static func literals(_ text: [UInt8]) -> [UInt8] {
        stride(from: 0, to: text.count, by: 8).flatMap { start -> [UInt8] in
            let run = text[start..<min(start + 8, text.count)]
            return [UInt8(run.count)] + run
        }
    }

    /// A record of nothing but back-references: two bytes in, ten out.
    private static func bomb(_ count: Int) -> [UInt8] {
        [0x41] + (0..<count / 2).flatMap { _ in [UInt8(0x80), 0x0F] }
    }

    private static let page = [UInt8](String(repeating: "<p>Café déjà vu, naïve garçon. Plain words follow.</p>\n",
                                             count: 300).utf8)

    @Test func decompressionStopsAtItsLimit() {
        let out = MOBIDocument.depalmdoc(Self.bomb(200_000), limit: 4096)
        #expect(out.count >= 4096)
        #expect(out.count < 4096 + 16)
    }

    @Test func oneHugeRecordYieldsOneRecordOfText() throws {
        // A megabyte that would expand to five, behind a header claiming 4 GB.
        let data = Self.book(records: [Self.bomb(1_000_000)], compression: 2,
                             textLength: 0xFFFF_FFFF, recordSize: 0xFFFF)
        let document = try parse(data)
        #expect(document.htmlText.count == 0xFFFF)
    }

    @Test func compressedBookWithTrailingBytesRoundTrips() throws {
        // Real records carry a few bytes of index data after their text.
        let records = Self.split(Self.page).map { Self.literals($0) + [0x00, 0x00, 0x81] }
        let document = try parse(Self.book(records: records, compression: 2, textLength: Self.page.count))
        #expect(document.isReadable)
        #expect(document.htmlText == Data(Self.page))
    }

    @Test func aFloodOfAuthorsIsCut() throws {
        let flood = [(type: Int, value: [UInt8])](repeating: (100, [0x41]), count: 5_000)
        let data = Self.book(records: [[0x41]], exth: flood + [(101, [UInt8]("Never reached".utf8))],
                             exthCount: 0xFFFF_FFFF)
        let document = try parse(data)
        #expect(document.authors.count == MOBIDocument.authorLimit)
        #expect(document.publisher == nil)
    }

    @Test func oversizedMetadataIsSkipped() throws {
        let long = [UInt8](repeating: 0x41, count: MOBIDocument.metadataLimit + 1)
        let data = Self.book(records: [[0x41]], exth: [(103, long), (100, [UInt8]("Kept".utf8))], fullName: long)
        let document = try parse(data)
        #expect(document.bookDescription == nil)
        #expect(document.authors == ["Kept"])
        // Falls back to the Palm database name.
        #expect(document.title == "Database name")
    }

    @Test func ordinaryMetadataIsRead() throws {
        let data = Self.book(records: Self.split(Self.page),
                             exth: [(100, [UInt8]("Ann Author".utf8)), (101, [UInt8]("A Publisher".utf8))],
                             fullName: [UInt8]("A Title".utf8))
        let document = try parse(data)
        #expect(document.title == "A Title")
        #expect(document.authors == ["Ann Author"])
        #expect(document.publisher == "A Publisher")
        #expect(document.htmlText == Data(Self.page))
    }

    @Test func oneBadByteDoesNotTurnTheBookIntoMojibake() throws {
        var damaged = Self.page
        damaged[2] = 0xFF // the ">" of the first "<p>"
        let text = String(decoding: try parse(Self.book(records: Self.split(damaged))).htmlText, as: UTF8.self)
        #expect(text.contains("Café déjà vu"))
        #expect(!text.contains("Ã"))
        #expect(text.unicodeScalars.filter { $0 == "\u{FFFD}" }.count == 1)
    }

    @Test func windows1252UnderAUTF8HeaderIsStillRecognised() throws {
        let latin = try #require(String(decoding: Self.page, as: UTF8.self).data(using: .windowsCP1252))
        let mislabelled = try parse(Self.book(records: Self.split([UInt8](latin))))
        #expect(mislabelled.htmlText == Data(Self.page))

        // And plain PalmDOC, which declares no encoding at all.
        let plain = try parse(Self.book(records: Self.split([UInt8](latin)), encoding: nil))
        #expect(plain.htmlText == Data(Self.page))
    }
}
