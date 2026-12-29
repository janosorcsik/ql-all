import Foundation

/// Makes subtitle text safe for SwiftSubtitles, whose `UInt(Double)` time
/// conversion traps (uncatchably) on negative, NaN or huge values once release
/// builds strip its asserts, and whose unanchored regexes backtrack
/// quadratically over long digit runs.
///
/// Timing lines are rewritten canonically; lines it would choke on are
/// replaced by ones it rejects normally. Rules follow SwiftSubtitles 2.2.0 and
/// must be re-checked when the pin moves.
enum SubtitleSanitizer {

    struct Result {
        var text: String
        /// MicroDVD only: the frame rate the file declares.
        var frameRate: Double?
        var isTruncated = false
    }

    /// Each pass stops at the cue limit: the library spends about a kilobyte
    /// and a regex match per cue.
    private struct Kept {
        var lines: [String] = []
        var cues = 0
        var isTruncated = false
        var frameRate: Double?

        var isFull: Bool { cues >= SubtitleDocument.cueLimit }
    }

    /// Same 31 years as `Double.plausibleSeconds`.
    static let maxMilliseconds = 1_000_000_000 * 1000
    /// Longer digit runs are what the regexes backtrack over.
    static let maxFieldDigits = 9
    static let maxTimingLength = 200
    /// WebVTT: the library's speaker regex rescans the text from every `<v` tag.
    static let maxVoiceTags = 8
    static let maxCueLength = 4_000
    /// MicroDVD: the library recounts the text so far at every `|` break.
    static let maxMicroDVDLine = 4_000
    /// TTML: 18 digits keep a sum of two below `UInt.max`.
    static let maxAttributeDigits = 18

    /// A line the library finds no time in.
    private static let rejected = "-"

    /// `nil` for an unknown format. Throws only for TTML, which is XML and
    /// cannot be edited line by line.
    static func sanitize(_ text: String, format: String) throws -> Result? {
        // The library drops leading BOMs itself (twice for line formats); strip
        // them so its first line is the first line checked here.
        let text = String(Substring(text.unicodeScalars.drop { $0 == "\u{FEFF}" }))
        if format == "ttml" {
            try checkTTML(text)
            return Result(text: text)
        }

        var lines: [String] = []
        // Same splitter as the library: CR, LF, CRLF and Unicode separators.
        text.enumerateLines { line, _ in lines.append(line) }

        let kept: Kept
        switch format {
        case "srt": kept = sanitizeBlocks(lines, .srt)
        case "vtt": kept = sanitizeVTT(lines)
        case "sbv": kept = sanitizeBlocks(lines, .sbv)
        case "lrc": kept = sanitizeLRC(lines)
        case "ass", "ssa": kept = sanitizeASS(lines)
        case "sub": kept = sanitizeMicroDVD(lines)
        default: return nil
        }
        var safe = kept.lines.joined(separator: "\n")
        // Same, for a BOM a dropped line left at the front.
        if safe.unicodeScalars.first == "\u{FEFF}" { safe = "\n" + safe }
        return Result(text: safe, frameRate: kept.frameRate, isTruncated: kept.isTruncated)
    }

    // MARK: SRT, WebVTT, SBV

    private enum Timing {
        case srt, vtt, sbv

        var fraction: [UInt8] {
            switch self {
            case .srt: return [UInt8(ascii: ",")]
            case .vtt: return [UInt8(ascii: "."), UInt8(ascii: ",")]
            case .sbv: return [UInt8(ascii: ".")]
            }
        }

        var arrow: [UInt8] { self == .sbv ? [UInt8(ascii: ",")] : Array("-->".utf8) }

        func line(start: Int, end: Int) -> String {
            let mark = self == .srt ? "," : "."
            return clock(start, mark) + (self == .sbv ? "," : " --> ") + clock(end, mark)
        }

        private func clock(_ milliseconds: Int, _ mark: String) -> String {
            String(format: "%02d:%02d:%02d\(mark)%03d", milliseconds / 3_600_000,
                   milliseconds / 60_000 % 60, milliseconds / 1000 % 60, milliseconds % 1000)
        }
    }

    /// The timing is line 2 of an SRT block (after trimming), line 1 in SBV.
    private static func sanitizeBlocks(_ lines: [String], _ timing: Timing) -> Kept {
        var kept = Kept()
        var position = 0
        for line in lines {
            let text = timing == .srt ? line.trimmingCharacters(in: .whitespaces) : line
            guard !text.isEmpty else {
                position = 0
                kept.lines.append(line)
                continue
            }
            position += 1
            if position == 1, kept.isFull {
                kept.isTruncated = true
                break
            }
            guard position == (timing == .srt ? 2 : 1) else {
                kept.lines.append(line)
                continue
            }
            let rewritten = timingLine(text, timing)
            if rewritten != nil { kept.cues += 1 }
            kept.lines.append(rewritten ?? rejected)
        }
        return kept
    }

    /// The library skips header/NOTE/STYLE/REGION blocks, else tries line 1
    /// then line 2 as the timing. Cue identifiers are dropped so its timing
    /// regex never runs over them.
    private static func sanitizeVTT(_ lines: [String]) -> Kept {
        var kept = Kept()
        var position = 0
        var isSkipped = false
        var isTimed = false
        var voiceTags = 0
        var length = 0

        for line in lines {
            guard !line.isEmpty else {
                position = 0
                kept.lines.append(line)
                continue
            }
            position += 1
            if position == 1 {
                isSkipped = line.contains("WEBVTT") || line.starts(with: "NOTE")
                    || line.starts(with: "STYLE") || line.starts(with: "REGION")
                isTimed = false
                voiceTags = 0
                length = 0
                if !isSkipped, kept.isFull {
                    kept.isTruncated = true
                    break
                }
            }
            if isSkipped {
                kept.lines.append(line)
            } else if !isTimed, position <= 2 {
                let timing = timingLine(line, .vtt)
                isTimed = timing != nil
                if isTimed { kept.cues += 1 }
                kept.lines.append(timing ?? rejected)
            } else if voiceTags <= maxVoiceTags, length < maxCueLength {
                // Overflow is left out, not blanked: an empty line starts a new block.
                var text = line.prefix(maxCueLength - length)
                var search = text.startIndex
                while let tag = text.range(of: "<v", range: search..<text.endIndex) {
                    voiceTags += 1
                    if voiceTags > maxVoiceTags {
                        text = text[..<tag.lowerBound]
                        break
                    }
                    search = tag.upperBound
                }
                length += text.count
                if !text.isEmpty { kept.lines.append(String(text)) }
            }
        }
        return kept
    }

    /// `nil` when not a timing. Anything after the end time (VTT settings, SRT
    /// coordinates) is dropped: the library only scans it.
    private static func timingLine(_ line: String, _ timing: Timing) -> String? {
        let bytes = Array(line.utf8.prefix(maxTimingLength))
        var index = 0
        func skipSpaces() {
            while index < bytes.count, isSpace(bytes[index]) { index += 1 }
        }

        skipSpaces()
        guard let start = timestamp(bytes, &index, timing) else { return nil }
        skipSpaces()
        guard bytes[index...].starts(with: timing.arrow) else { return nil }
        index += timing.arrow.count
        skipSpaces()
        guard let end = timestamp(bytes, &index, timing),
              index == bytes.count || isSpace(bytes[index]) else { return nil }
        return timing.line(start: start, end: end)
    }

    /// `hh:mm:ss,mmm` as milliseconds; WebVTT may omit hours. Minutes and
    /// seconds past 59 carry over, as the library's arithmetic does.
    private static func timestamp(_ bytes: [UInt8], _ index: inout Int, _ timing: Timing) -> Int? {
        var fields: [Int] = []
        while true {
            guard let field = number(bytes, &index, digits: 1...maxFieldDigits) else { return nil }
            fields.append(field)
            guard fields.count < 3, index < bytes.count, bytes[index] == UInt8(ascii: ":") else { break }
            index += 1
        }
        guard fields.count == 3 || (fields.count == 2 && timing == .vtt),
              index < bytes.count, timing.fraction.contains(bytes[index]) else { return nil }
        index += 1
        guard let fraction = number(bytes, &index, digits: 3...3) else { return nil }

        let hours = fields.count == 3 ? fields[0] : 0
        let total = ((hours * 60 + fields[fields.count - 2]) * 60 + fields[fields.count - 1]) * 1000 + fraction
        return total <= maxMilliseconds ? total : nil
    }

    private static func number(_ bytes: [UInt8], _ index: inout Int, digits: ClosedRange<Int>) -> Int? {
        let start = index
        var value = 0
        while index < bytes.count, isDigit(bytes[index]), index - start <= digits.upperBound {
            value = value * 10 + Int(bytes[index] - UInt8(ascii: "0"))
            index += 1
        }
        return digits.contains(index - start) ? value : nil
    }

    private static func isDigit(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
    }

    private static func isSpace(_ byte: UInt8) -> Bool {
        byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\t")
    }

    // MARK: LRC

    private static func sanitizeLRC(_ lines: [String]) -> Kept {
        var kept = Kept()
        for line in lines {
            let tags = lyricTags(line)
            if kept.isFull, tags != 0 {
                kept.isTruncated = true
                break
            }
            kept.cues += tags ?? 0
            kept.lines.append(tags == nil ? "" : line)
        }
        return kept
    }

    /// `[mm:ss.xx]` tags on a line (one cue each), or `nil` if seconds ≥ 60 or
    /// too many tags. Looser than the library's regex, so it errs on refusing.
    private static func lyricTags(_ line: String) -> Int? {
        guard line.utf8.contains(UInt8(ascii: "[")) else { return 0 }
        let scalars = Array(line.unicodeScalars)
        var tags = 0
        for index in scalars.indices.dropLast(6) where scalars[index] == "[" {
            // `\d` in the library's regex is any decimal digit, not just ASCII.
            guard scalars[index + 3] == ":", scalars[index + 6] == ".",
                  [1, 2, 4, 5].allSatisfy({ scalars[index + $0].properties.numericType == .decimal })
            else { continue }
            tags += 1
            // ≥ 60 s; non-ASCII digits convert as zero.
            if ("6"..."9").contains(scalars[index + 4]), ("0"..."9").contains(scalars[index + 5]) {
                return nil
            }
            if tags > 16 { return nil }
        }
        return tags
    }

    // MARK: MicroDVD

    /// `{start}{end}text|more`, times in frames. The library parses the
    /// frames as `Double`, so `{nan}` or `{1e30}` would reach `UInt(_:)`.
    /// A conventional first line `{1}{1}23.976` sets the frame rate.
    private static func sanitizeMicroDVD(_ lines: [String]) -> Kept {
        var kept = Kept()
        var isFirst = true
        // BOM too: after dropped lines it would pass for the file's own.
        let padding = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}"))
        for line in lines {
            var cue = line.trimmingCharacters(in: padding)
            guard !cue.isEmpty else { continue }
            if isFirst {
                isFirst = false
                if cue.hasPrefix("{1}{1}"),
                   let rate = Double(cue.dropFirst(6).trimmingCharacters(in: .whitespaces)
                       .replacingOccurrences(of: ",", with: ".")), (1...120).contains(rate) {
                    kept.frameRate = rate
                    continue
                }
            }
            if kept.isFull {
                kept.isTruncated = true
                break
            }

            if cue.utf8.count > maxMicroDVDLine { cue = String(cue.prefix(maxMicroDVDLine)) }
            var breaks = 0
            let cut = cue.utf8.firstIndex { byte in
                if byte == UInt8(ascii: "|") { breaks += 1 }
                return breaks > 16
            }
            if let cut { cue = String(cue[..<cut]) }

            // First two `{…}` items, split as the library does (empty skipped).
            var items: [String] = []
            var current = ""
            for character in cue.prefix(while: { $0 != "|" }) where character != "{" {
                guard character == "}" else {
                    current.append(character)
                    continue
                }
                if !current.isEmpty { items.append(current) }
                if items.count == 2 { break }
                current = ""
            }
            if items.count < 2, !current.isEmpty { items.append(current) }
            // 24 fps is the library's default when the file declares no rate.
            let isSafe = items.allSatisfy { item in
                ((Double(item) ?? 0) / (kept.frameRate ?? 24)).plausibleSeconds != nil
            }
            guard isSafe else { continue }
            kept.cues += 1
            kept.lines.append(cue)
        }
        return kept
    }

    // MARK: SubStation Alpha

    /// Every `Format:` line counts, whatever its section, so any field the
    /// library might read as a time is checked. A bad dialogue becomes a
    /// comment (a blank would end the section). The library drops commas in
    /// the text field, so they travel as `commaStandIn`.
    private static func sanitizeASS(_ lines: [String]) -> Kept {
        var kept = Kept()
        var timeFields = Set<Int>()
        var textField: Int?
        for var line in lines {
            if let cut = excessBracket(line) { line = String(line[..<cut]) }

            if let value = setting("Format:", in: line) {
                for (index, name) in value.components(separatedBy: ",").enumerated() {
                    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if name == "Start" || name == "End" { timeFields.insert(index) }
                    if name == "Text" { textField = index }
                }
            } else if let value = setting("Dialogue:", in: line) {
                let fields = value.components(separatedBy: ",")
                let isSafe = timeFields.allSatisfy { index in
                    index >= fields.count
                        || isSafeASSTime(fields[index].trimmingCharacters(in: .whitespacesAndNewlines))
                }
                guard isSafe else {
                    kept.lines.append(";")
                    continue
                }
                if kept.isFull {
                    kept.isTruncated = true
                    break
                }
                kept.cues += 1
                if let textField, fields.count > textField + 1 {
                    line = "Dialogue:" + fields[..<textField].map { $0 + "," }.joined()
                        + fields[textField...].joined(separator: commaStandIn)
                }
            }
            kept.lines.append(line)
        }
        return kept
    }

    /// A noncharacter, so no file has it; built from its number because a
    /// string literal may not spell one.
    static let commaStandIn = String(Unicode.Scalar(0xFDD0 as UInt16).map(Character.init) ?? "\u{E000}")

    /// Byte-for-byte prefix match, like the library's regex.
    private static func setting(_ name: String, in line: String) -> String? {
        guard line.utf8.starts(with: name.utf8) else { return nil }
        return String(Substring(line.utf8.dropFirst(name.utf8.count)))
    }

    /// Cut after the second `[` past the last `]`: the library's section regex
    /// backtracks from each one.
    private static func excessBracket(_ line: String) -> String.Index? {
        let bytes = line.utf8
        guard bytes.contains(UInt8(ascii: "[")) else { return nil }
        let tail = bytes.lastIndex(of: UInt8(ascii: "]")).map { bytes[bytes.index(after: $0)...] } ?? bytes[...]
        var open = 0
        return tail.firstIndex { byte in
            if byte == UInt8(ascii: "[") { open += 1 }
            return open > 2
        }
    }

    /// Bare integer = milliseconds; otherwise `h:mm:ss.cc` (or `.mmm`).
    private static func isSafeASSTime(_ field: String) -> Bool {
        if let milliseconds = Int(field) { return (0...maxMilliseconds).contains(milliseconds) }

        let bytes = Array(field.utf8.prefix(maxTimingLength))
        var index = 0
        func separator(_ allowed: String) -> Bool {
            guard index < bytes.count, allowed.utf8.contains(bytes[index]) else { return false }
            index += 1
            return true
        }
        guard let hours = number(bytes, &index, digits: 1...maxFieldDigits), separator(":"),
              let minutes = number(bytes, &index, digits: 1...2), minutes < 60, separator(":"),
              let seconds = number(bytes, &index, digits: 1...2), seconds < 60, separator(",.:"),
              number(bytes, &index, digits: 2...3) != nil, index == field.utf8.count
        else { return false }
        return (hours * 60 + minutes) * 60 + seconds <= maxMilliseconds / 1000
    }

    // MARK: TTML

    /// Times may be written as character references, so the XML is parsed
    /// with the same parser and refused whole if unsafe or over budget.
    private static func checkTTML(_ text: String) throws {
        let checker = TTMLTimeChecker()
        let parser = XMLParser(data: Data(text.utf8))
        parser.delegate = checker
        withExtendedLifetime(checker) { _ = parser.parse() }
        guard checker.isSafe, !checker.isOverBudget else {
            throw QLAllError.malformed("TTML: a time value is out of range or there are too many")
        }
    }

    /// Regex cost of one time value (sum of squared digit-run lengths), or
    /// `nil` if a number is too long to convert safely.
    static func ttmlTimeWork(_ value: String) -> Int? {
        guard value.utf8.count <= 64 else { return nil }
        var work = 0
        var run = 0
        for byte in value.utf8 {
            guard isDigit(byte) else {
                run = 0
                continue
            }
            run += 1
            if run > maxAttributeDigits { return nil }
            work += 2 * run - 1 // odd numbers sum to the square of the run
        }
        return work
    }
}

private final class TTMLTimeChecker: NSObject, XMLParserDelegate {
    var isSafe = true
    private var work = 0
    private var cues = 0

    var isOverBudget: Bool {
        // ~0.2 µs per unit; a typical film costs about 100,000.
        work > 8_000_000 || cues > SubtitleDocument.cueLimit
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        if attributeDict["begin"] != nil { cues += 1 }
        for name in ["begin", "dur", "end"] {
            guard let value = attributeDict[name] else { continue }
            if let cost = SubtitleSanitizer.ttmlTimeWork(value) { work += cost } else { isSafe = false }
            if !isSafe || isOverBudget { parser.abortParsing() }
        }
    }
}
