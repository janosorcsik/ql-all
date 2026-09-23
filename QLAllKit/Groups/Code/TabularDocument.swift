//
//  TabularDocument.swift
//  QLAllKit
//
//  Parses a CSV/TSV file into rows and columns.
//
//  This lives in the Code group rather than getting its own extension: the
//  appex already claims public.comma-separated-values-text and
//  public.tab-separated-values-text (a delimited file is, after all, still
//  "code" in the sense that the OS thinks of it as structured text), and a
//  table view is a strictly better reading of the same bytes than the
//  monospaced source the Code renderer otherwise shows. If anything here
//  fails, `CodePreviewRenderer` falls back to the plain source view — a
//  spreadsheet-shaped guess that turns out wrong is still just a text file.
//

import Foundation

public struct TabularDocument: Sendable {

    public struct Row: Sendable {
        public let cells: [String]
    }

    public let columns: [String]
    public let rows: [Row]
    public let hasHeader: Bool
    public let delimiter: Character
    public let isTruncated: Bool
    public let summary: String

    /// Same ceiling as the Code group; nothing here is refused for size alone
    /// below that.
    public static let sizeLimit = CodeDocument.sizeLimit
    /// Past this many data rows a table view stops being useful and starts
    /// being a scrollbar exercise.
    public static let rowLimit = 50_000
    /// Only the head of a bigger file is read; 50,000 rows rarely need more.
    static let windowBytes = 16 * 1024 * 1024
    /// One malformed row with a hundred thousand delimiters would otherwise
    /// widen every row — and the table — to match.
    static let columnLimit = 512
    /// A single cell is shown on one line; past this it is a blob, not data.
    static let cellLimit = 2_000

    public init(url: URL) throws {
        let size = try TextFileReader.fileSize(of: url)
        guard size > 0 else { throw QLAllError.empty }
        guard size <= Self.sizeLimit else {
            throw QLAllError.fileTooLarge(actual: size, limit: Self.sizeLimit)
        }
        var windowed = false
        let data: Data
        if size > Self.windowBytes {
            windowed = true
            data = TextFileReader.droppingRaggedLastLine(
                try TextFileReader.head(of: url, count: Self.windowBytes))
        } else {
            data = try TextFileReader.data(at: url, limit: Self.sizeLimit)
        }
        guard CodeDocument.looksTextual(data) else { throw QLAllError.notText }
        let decoded = try TextFileReader.decode(data, legacy: .windowsCP1252)

        let ext = url.pathExtension.lowercased()
        let delimiter: Character = ext == "tsv" ? "\t" : Self.detectDelimiter(in: decoded.text)

        // Header plus rowLimit data rows, plus one to know there were more.
        let parse = try Self.parse(decoded.text, delimiter: delimiter, maxRows: Self.rowLimit + 2)
        var parsed = parse.rows
        // Trailing blank line from a final newline parses as one empty
        // single-cell row; it is not data.
        if let last = parsed.last, last.count == 1, last[0].isEmpty {
            parsed.removeLast()
        }
        guard !parsed.isEmpty else { throw QLAllError.empty }

        let columnCount = parsed.map(\.count).max() ?? 0
        // One column is a list, not a table — the plain source view reads
        // better than a table with a single, pointless column.
        guard columnCount > 1 else { throw QLAllError.unsupported(url.lastPathComponent) }

        var truncated = windowed || parse.stoppedEarly
        if parsed.count > Self.rowLimit {
            truncated = true
            parsed = Array(parsed.prefix(Self.rowLimit))
        }

        let hasHeader = Self.detectHeader(rows: parsed)

        let columns: [String]
        let dataRows: [[String]]
        if hasHeader {
            columns = Self.padded(parsed[0], to: columnCount)
            dataRows = Array(parsed.dropFirst())
        } else {
            columns = (1...columnCount).map { "\($0)" }
            dataRows = parsed
        }

        self.columns = columns
        // Not padded: short rows cost nothing, and the table shows a missing
        // cell as an empty one.
        self.rows = dataRows.map { Row(cells: $0) }
        self.hasHeader = hasHeader
        self.delimiter = delimiter
        self.isTruncated = truncated

        let delimiterName: String
        switch delimiter {
        case "\t": delimiterName = "TSV"
        case ";": delimiterName = "CSV (;)"
        default: delimiterName = "CSV"
        }
        var parts = [delimiterName, Human.count(self.rows.count, "row"), Human.count(columnCount, "column")]
        if !hasHeader { parts.append("no header row") }
        if truncated { parts.append("showing the first \(Human.integer(self.rows.count)) rows") }
        self.summary = Human.fields(parts)
    }

    // MARK: Delimiter

    /// Counts candidate delimiters over the first few lines and picks the
    /// most frequent. Good enough: a real CSV/TSV is consistent from the
    /// first row, so a small sample already settles it.
    private static func detectDelimiter(in text: String) -> Character {
        let sample = text.prefix(4096)
        // An ordered list, not a dictionary: ties must resolve the same way
        // every launch, and dictionary order is seeded per process.
        let candidates: [Character] = [",", ";", "\t"]
        var best: Character = ","
        var bestCount = 0
        for candidate in candidates {
            let count = sample.reduce(0) { $1 == candidate ? $0 + 1 : $0 }
            if count > bestCount { best = candidate; bestCount = count }
        }
        return best
    }

    // MARK: RFC-4180 parsing

    /// A single-pass parser handling quoted fields, `""` as an escaped quote,
    /// embedded delimiters/newlines inside quotes, and both CRLF and LF line
    /// endings.
    ///
    /// Iterates Unicode *scalars*, not `Character`s. Swift's `Character` is an
    /// extended grapheme cluster, and Unicode defines CRLF (`\r\n`) as a
    /// single grapheme cluster — so a file with CRLF line endings (the
    /// default for CSVs exported from Excel or most Windows tooling) would
    /// never match either the `"\r"` or the `"\n"` case below: the combined
    /// cluster matches neither, falls into `default`, gets appended into the
    /// field as literal text, and the entire file collapses into one row.
    /// This was reported as "CSV doesn't render like TSV" — the specific TSV
    /// test file happened to use bare LF, so it never hit this. Scalars keep
    /// `\r` and `\n` distinct regardless of the file's line-ending style.
    ///
    /// Bounded in every direction a malformed file can push: `maxRows` rows,
    /// `columnLimit` cells per row, `cellLimit` characters per cell. A quote
    /// only opens a quoted field at the start of the field — a stray `"` in
    /// the middle of `5" floppy` is data, not a switch that swallows the rest
    /// of the file into one cell. A lone `\r` ends a row (classic Mac OS).
    private static func parse(_ text: String, delimiter: Character,
                              maxRows: Int) throws -> (rows: [[String]], stoppedEarly: Bool) {
        var rows: [[String]] = []
        var currentRow: [String] = []
        var currentField = String.UnicodeScalarView()
        var fieldLength = 0
        var fieldStarted = false
        var inQuotes = false

        let delimiterScalar = delimiter.unicodeScalars.first!
        var iterator = text.unicodeScalars.makeIterator()
        var pending = iterator.next()

        func append(_ scalar: Unicode.Scalar) {
            fieldStarted = true
            fieldLength += 1
            if fieldLength <= cellLimit {
                currentField.append(scalar)
            } else if fieldLength == cellLimit + 1 {
                currentField.append("…")
            }
        }
        func endField() {
            if currentRow.count < columnLimit { currentRow.append(String(currentField)) }
            currentField = String.UnicodeScalarView()
            fieldLength = 0
            fieldStarted = false
        }
        func endRow() throws -> Bool {
            endField()
            rows.append(currentRow)
            currentRow = []
            if rows.count % 1024 == 0 { try Task.checkCancellation() }
            return rows.count >= maxRows
        }

        while let scalar = pending {
            if inQuotes {
                if scalar == "\"" {
                    let next = iterator.next()
                    if next == "\"" {
                        append("\"")
                        pending = iterator.next()
                    } else {
                        inQuotes = false
                        pending = next
                    }
                } else {
                    append(scalar)
                    pending = iterator.next()
                }
                continue
            }

            switch scalar {
            case "\"" where !fieldStarted:
                inQuotes = true
                fieldStarted = true
            case delimiterScalar:
                endField()
            case "\r", "\n":
                var next = iterator.next()
                if scalar == "\r", next == "\n" { next = iterator.next() }
                if try endRow() { return (rows, next != nil) }
                pending = next
                continue
            default:
                append(scalar)
            }
            pending = iterator.next()
        }

        if fieldStarted || !currentRow.isEmpty {
            _ = try endRow()
        }
        return (rows, false)
    }

    // MARK: Header detection

    /// Only claims a header when there is real signal for one — a stray
    /// guess is worse than no guess, because it turns row 1 of the reader's
    /// data into a column title that never scrolls back into view.
    private static func detectHeader(rows: [[String]]) -> Bool {
        guard rows.count > 1, let first = rows.first, !first.isEmpty else { return false }

        func looksNumeric(_ cell: String) -> Bool {
            let trimmed = cell.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return false }
            return Double(trimmed) != nil
        }

        let sample = rows.dropFirst().prefix(3) // rows 2–4
        let firstHasNumeric = first.contains(where: looksNumeric)
        let sampleHasNumeric = sample.contains { $0.contains(where: looksNumeric) }
        if !firstHasNumeric && sampleHasNumeric { return true }

        let trimmedFirst = first.map { $0.trimmingCharacters(in: .whitespaces) }
        let allUnique = Set(trimmedFirst).count == trimmedFirst.count
        guard allUnique else { return false }

        let dataCells = rows.dropFirst().flatMap { $0 }
        guard !dataCells.isEmpty else { return false }
        let averageLength = Double(dataCells.reduce(0) { $0 + $1.count }) / Double(dataCells.count)
        return first.allSatisfy { Double($0.count) < averageLength }
    }

    // MARK: Utility

    private static func padded(_ row: [String], to count: Int) -> [String] {
        if row.count >= count { return Array(row.prefix(count)) }
        return row + Array(repeating: "", count: count - row.count)
    }
}
