// CSV/TSV as a table. On any failure `CodePreviewRenderer` falls back to the
// plain source view.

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

    public static let sizeLimit = CodeDocument.sizeLimit
    public static let rowLimit = 50_000
    /// Only the head of a bigger file is read.
    static let windowBytes = 16 * 1024 * 1024
    /// Stops one malformed row from widening the whole table.
    static let columnLimit = 512
    static let cellLimit = 2_000

    public init(url: URL) throws {
        let size = try TextFileReader.fileSize(of: url)
        guard size > 0 else { throw QLAllError.empty }
        var windowed = false
        let data: Data
        if size > Self.windowBytes {
            windowed = true
            data = CodeDocument.trimmingRaggedEnd(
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
        // A final newline parses as one empty single-cell row.
        if let last = parsed.last, last.count == 1, last[0].isEmpty {
            parsed.removeLast()
        }
        guard !parsed.isEmpty else { throw QLAllError.empty }

        let columnCount = parsed.map(\.count).max() ?? 0
        // One column reads better as plain source.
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
        // Not padded: the table shows a missing cell as empty.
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

    private static func detectDelimiter(in text: String) -> Character {
        let sample = text.prefix(4096)
        // Ordered so `max(by:)` resolves ties to "," deterministically.
        let candidates: [Character] = [",", ";", "\t"]
        return candidates
            .map { delimiter in (delimiter, sample.count { $0 == delimiter }) }
            .max { $0.1 < $1.1 }!.0
    }

    // MARK: RFC-4180 parsing

    /// Iterates scalars, not `Character`s, because `\r\n` is one grapheme.
    /// Bounded by `maxRows`, `columnLimit` and `cellLimit`. A quote only opens
    /// a quoted field at its start, so `5" floppy` is data. A lone `\r` ends
    /// a row (classic Mac OS).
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

    /// Conservative: a wrong guess hides row 1 as a column title.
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

    private static func padded(_ row: [String], to count: Int) -> [String] {
        if row.count >= count { return Array(row.prefix(count)) }
        return row + Array(repeating: "", count: count - row.count)
    }
}
