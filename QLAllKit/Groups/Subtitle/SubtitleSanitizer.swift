import Foundation

/// Makes subtitle text safe to hand to SwiftSubtitles.
///
/// The library checks its input with `assert`, which a release build compiles
/// out, and then converts times with `UInt(Double)`. That traps on a negative,
/// NaN, infinite or huge value, and a trap is not an error: nothing can catch
/// it and it takes the extension down. Its timing regexes are unanchored too,
/// and backtrack quadratically over a long run of digits — a 60 KB line of
/// them holds a core for minutes.
///
/// The package is used as shipped, so every time the library would convert is
/// read here first, by hand. A timing line it is going to match is replaced
/// by the same times written canonically (in range, a few dozen bytes, nothing
/// after them); a line it would choke on is replaced by one it rejects or
/// skips the ordinary way. Text lines pass through untouched.
///
/// Each format's rules follow where SwiftSubtitles 2.2.0 looks for a time.
/// They have to be re-read against the library when the pin moves.
enum SubtitleSanitizer {

    struct Result {
        var text: String
        /// MicroDVD only: the frame rate the file declares for itself.
        var frameRate: Double?
        /// The file had more cues than `SubtitleDocument.cueLimit`.
        var isTruncated = false
    }

    /// The lines a format's pass keeps, and how many cues they will make.
    /// Each pass stops at the cue limit: the library spends about a kilobyte
    /// and a regex match on every cue, however small the file made it.
    private struct Kept {
        var lines: [String] = []
        var cues = 0
        var isTruncated = false
        var frameRate: Double?

        var isFull: Bool { cues >= SubtitleDocument.cueLimit }
    }

    /// The longest time let through, in milliseconds: the same 31 years as
    /// `Double.plausibleSeconds`, far below anything `UInt` conversion minds.
    static let maxMilliseconds = 1_000_000_000 * 1000
    /// Digits in one field of a timestamp. Nine digits of hours is already
    /// absurd; longer runs are what the regexes backtrack over.
    static let maxFieldDigits = 9
    /// How far into a line its timing may reach.
    static let maxTimingLength = 200
    /// WebVTT: `<v …>` tags and characters of one cue's text the library's
    /// speaker regex is shown. It rescans the text from every tag.
    static let maxVoiceTags = 8
    static let maxCueLength = 4_000
    /// LRC: time tags on one line. Each becomes a cue carrying the lyric.
    static let maxTagsPerLine = 16
    /// MicroDVD: `|` line breaks in one cue and the length of its line. The
    /// library recounts the text so far at every break.
    static let maxLineBreaks = 16
    static let maxMicroDVDLine = 4_000
    /// MicroDVD frame rate when the file declares none — the library's default.
    static let defaultFrameRate = 24.0
    /// ASS: `[` with no `]` after it on one line. The library's section regex
    /// runs to the end of the line and back from each.
    static let maxOpenBrackets = 2
    /// TTML: length of a `begin`/`dur`/`end` value and digits in one number.
    /// Eighteen digits keep a sum of two below what `UInt` can hold.
    static let maxAttributeLength = 64
    static let maxAttributeDigits = 18
    /// TTML: the squared lengths of every number in those values, summed
    /// over the file — what the library's regexes cost on them, at up to a
    /// fifth of a microsecond each. A film of `00:00:00.000` times spends
    /// about a hundred thousand.
    static let maxAttributeWork = 8_000_000

    /// A line the library finds no time in, standing in for one it must not see.
    private static let rejected = "-"

    /// `nil` for a format that is not one of ours. Throws only for TTML,
    /// which is XML and cannot be edited a line at a time.
    static func sanitize(_ text: String, format: String) throws -> Result? {
        // The library drops a leading byte order mark from whatever it is
        // handed, twice for the line formats. With none left to drop, the
        // first line it reads is the first line that was checked here.
        let text = String(Substring(text.unicodeScalars.drop { $0 == "\u{FEFF}" }))
        if format == "ttml" {
            try checkTTML(text)
            return Result(text: text)
        }

        var lines: [String] = []
        // The library's own splitter: CR, LF, CRLF and the Unicode separators.
        text.enumerateLines { line, _ in lines.append(line) }

        let kept: Kept
        switch format {
        case "srt": kept = sanitizeSRT(lines)
        case "vtt": kept = sanitizeVTT(lines)
        case "sbv": kept = sanitizeSBV(lines)
        case "lrc": kept = sanitizeLRC(lines)
        case "ass", "ssa": kept = sanitizeASS(lines)
        case "sub": kept = sanitizeMicroDVD(lines)
        default: return nil
        }
        var safe = kept.lines.joined(separator: "\n")
        // Same reason, for a mark that a dropped line left at the front.
        if safe.unicodeScalars.first == "\u{FEFF}" { safe = "\n" + safe }
        return Result(text: safe, frameRate: kept.frameRate, isTruncated: kept.isTruncated)
    }

    // MARK: SRT, WebVTT, SBV

    private enum Timing {
        case srt, vtt, sbv

        /// What separates seconds from milliseconds.
        var fraction: [UInt8] {
            switch self {
            case .srt: return [UInt8(ascii: ",")]
            case .vtt: return [UInt8(ascii: "."), UInt8(ascii: ",")]
            case .sbv: return [UInt8(ascii: ".")]
            }
        }

        /// What separates the start time from the end time.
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

    /// SRT: number, timing, text, blank. The library trims each line and
    /// reads the second one of a block as the timing.
    private static func sanitizeSRT(_ lines: [String]) -> Kept {
        var kept = Kept()
        var position = 0
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else {
                position = 0
                kept.lines.append(line)
                continue
            }
            position += 1
            if position == 1, kept.isFull {
                kept.isTruncated = true
                break
            }
            guard position == 2 else {
                kept.lines.append(line)
                continue
            }
            let timing = timingLine(trimmed, .srt)
            if timing != nil { kept.cues += 1 }
            kept.lines.append(timing ?? rejected)
        }
        return kept
    }

    /// SBV: timing, text, blank.
    private static func sanitizeSBV(_ lines: [String]) -> Kept {
        var kept = Kept()
        var position = 0
        for line in lines {
            guard !line.isEmpty else {
                position = 0
                kept.lines.append(line)
                continue
            }
            position += 1
            guard position == 1 else {
                kept.lines.append(line)
                continue
            }
            if kept.isFull {
                kept.isTruncated = true
                break
            }
            let timing = timingLine(line, .sbv)
            if timing != nil { kept.cues += 1 }
            kept.lines.append(timing ?? rejected)
        }
        return kept
    }

    /// WebVTT: blocks separated by empty lines. The library skips the header
    /// and NOTE/STYLE/REGION blocks unread; in any other it tries the first
    /// line as the timing and, failing that, takes it for a cue identifier
    /// and tries the second. The identifier is not shown anywhere, so it is
    /// not kept: the timing regex would run over it.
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
                // Cue text. The rest of an overlong cue is left out, not
                // blanked: an empty line would start a new block.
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

    /// `start --> end` (`start,end` for SBV) at the head of `line`, rewritten
    /// with every field in range; `nil` when the line is not a timing.
    ///
    /// Whatever follows the end time — WebVTT cue settings, SRT coordinates —
    /// is dropped. The library never reads it, only scans it.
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

    /// `hh:mm:ss,mmm` at `index` as milliseconds, moving `index` past it.
    /// WebVTT may leave the hours out. Minutes and seconds past 59 are
    /// carried rather than refused, which is what the library's arithmetic
    /// did with them; its asserts never see them now.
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

    /// A whole run of ASCII digits at `index`, if its length is in `digits`.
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

    /// LRC: every line stands alone.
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

    /// How many `[mm:ss.xx]` tags a line carries — the library makes a cue of
    /// each — or `nil` for a line it must not see. Its asserts want seconds
    /// below 60, and a line of nothing but tags would multiply its lyric by
    /// their number. The test is looser than the library's regex, so it can
    /// only count, and refuse, more.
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
            // Sixty seconds or more. Only ASCII digits convert to a number;
            // the others read as zero.
            if ("6"..."9").contains(scalars[index + 4]), ("0"..."9").contains(scalars[index + 5]) {
                return nil
            }
            if tags > maxTagsPerLine { return nil }
        }
        return tags
    }

    // MARK: MicroDVD

    /// `{start}{end}text|more text`, one cue per line, times in frames. The
    /// library turns the first two `{…}` into `Double`s, so `{nan}`, `{-100}`
    /// and `{1e30}` all reach `UInt(_:)`. A cue with such a frame is dropped.
    ///
    /// The format carries no frame rate; by convention the first line is
    /// `{1}{1}23.976`. When it is there it sets the rate and is not a cue.
    private static func sanitizeMicroDVD(_ lines: [String]) -> Kept {
        var kept = Kept()
        var isFirst = true
        // What the library trims, and a byte order mark with it: once the
        // lines above are dropped it would pass for the file's own.
        let padding = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}"))
        for line in lines {
            var cue = line.trimmingCharacters(in: padding)
            guard !cue.isEmpty else { continue }
            if isFirst {
                isFirst = false
                kept.frameRate = declaredFrameRate(cue)
                if kept.frameRate != nil { continue }
            }
            if kept.isFull {
                kept.isTruncated = true
                break
            }

            if cue.utf8.count > maxMicroDVDLine { cue = String(cue.prefix(maxMicroDVDLine)) }
            var breaks = 0
            let cut = cue.utf8.firstIndex { byte in
                if byte == UInt8(ascii: "|") { breaks += 1 }
                return breaks > maxLineBreaks
            }
            if let cut { cue = String(cue[..<cut]) }

            let head = cue.utf8.firstIndex(of: UInt8(ascii: "|")).map { cue[..<$0] } ?? cue[...]
            let isSafe = frameItems(head).allSatisfy { item in
                ((Double(item) ?? 0) / (kept.frameRate ?? defaultFrameRate)).plausibleSeconds != nil
            }
            guard isSafe else { continue }
            kept.cues += 1
            kept.lines.append(cue)
        }
        return kept
    }

    private static func declaredFrameRate(_ cue: String) -> Double? {
        guard cue.hasPrefix("{1}{1}") else { return nil }
        let value = cue.dropFirst(6).trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: ",", with: ".")
        guard let rate = Double(value), (1...120).contains(rate) else { return nil }
        return rate
    }

    /// The first two `{…}` items of a cue, split exactly the way the library
    /// splits them: braces dropped, an empty item skipped.
    private static func frameItems(_ head: Substring) -> [String] {
        var items: [String] = []
        var current = ""
        for character in head {
            if character == "{" { continue }
            guard character == "}" else {
                current.append(character)
                continue
            }
            if !current.isEmpty { items.append(current) }
            if items.count == 2 { return items }
            current = ""
        }
        if !current.isEmpty { items.append(current) }
        return items
    }

    // MARK: SubStation Alpha

    /// The library reads the `Start` and `End` fields of every `Dialogue:`
    /// line, at the positions the `[Events]` section's `Format:` line gives.
    /// Here every `Format:` line counts, whatever its section, so a field is
    /// checked if the library could possibly read it as a time. A dialogue
    /// with a bad time becomes a comment; a blank would end the section.
    ///
    /// The library also splits the whole line at commas and joins the text
    /// field's pieces back with nothing between them, so every comma in the
    /// dialogue is lost. Those commas leave here as `commaStandIn`.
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

    /// A noncharacter, so no file has it: what a comma in SubStation Alpha
    /// dialogue is replaced with on the way into the library.
    /// Built from its number because a string literal may not spell one.
    static let commaStandIn = String(Unicode.Scalar(0xFDD0 as UInt16).map(Character.init) ?? "\u{E000}")

    /// What follows `name` when the line starts with it, compared byte for
    /// byte the way the library's regex does.
    private static func setting(_ name: String, in line: String) -> String? {
        guard line.utf8.starts(with: name.utf8) else { return nil }
        return String(Substring(line.utf8.dropFirst(name.utf8.count)))
    }

    /// Where to cut a line that has more than `maxOpenBrackets` `[` after
    /// its last `]`.
    private static func excessBracket(_ line: String) -> String.Index? {
        let bytes = line.utf8
        guard bytes.contains(UInt8(ascii: "[")) else { return nil }
        let tail = bytes.lastIndex(of: UInt8(ascii: "]")).map { bytes[bytes.index(after: $0)...] } ?? bytes[...]
        var open = 0
        return tail.firstIndex { byte in
            if byte == UInt8(ascii: "[") { open += 1 }
            return open > maxOpenBrackets
        }
    }

    /// The library takes a bare integer for milliseconds and anything else
    /// for `h:mm:ss.cc` (or `.mmm`).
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

    /// TTML's times are XML attributes, which can be written as character
    /// references, so they can only be judged the way the library meets
    /// them: parsed. The file is read once here with the same parser, and
    /// refused whole if any element carries a time the library must not see,
    /// or if there are more of them than it can get through: XML cannot be
    /// cut short the way the line formats are.
    private static func checkTTML(_ text: String) throws {
        let checker = TTMLTimeChecker()
        let parser = XMLParser(data: Data(text.utf8))
        parser.delegate = checker
        withExtendedLifetime(checker) { _ = parser.parse() }
        guard checker.isSafe else {
            throw QLAllError.malformed("TTML: a time value is out of range")
        }
        guard !checker.isOverBudget else {
            throw QLAllError.malformed("TTML: more time values than a subtitle file has")
        }
    }

    /// What the library's regexes will spend on one time value — the square
    /// of each number's length — or `nil` for a value it must not see. An
    /// offset such as `99999999999999999999s` is converted as it stands, and
    /// a `begin` plus a `dur` are added first.
    static func ttmlTimeWork(_ value: String) -> Int? {
        guard value.utf8.count <= maxAttributeLength else { return nil }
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
        work > SubtitleSanitizer.maxAttributeWork || cues > SubtitleDocument.cueLimit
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
