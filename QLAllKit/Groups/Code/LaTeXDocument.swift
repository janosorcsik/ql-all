//
//  LaTeXDocument.swift
//  QLAllKit
//
//  Reads a .tex/.latex/.ltx file and slices out the part worth rendering.
//
//  There is no general-purpose native LaTeX engine to lean on (see docs/08
//  §9.6): every native option that isn't a full TeX distribution only does
//  math mode. So the *document* is interpreted by a small hand-rolled parser
//  (LaTeXAttributedBuilder) that understands a deliberately narrow subset —
//  sections, itemize, bold/italic/mono, links, size switches, \hfill, escaped
//  literals — and only hands *math spans* off to SwaTex. Everything this
//  struct does is happy-path extraction; the actual interpretation lives in
//  LaTeXAttributedBuilder so it can run on the main actor next to the other
//  AppKit-drawing builders (Markdown, XHTML).
//

import Foundation

public struct LaTeXDocument: Sendable {

    /// The interpreted slice: everything between \begin{document} and
    /// \end{document} (or end of file, if \end{document} is missing — better
    /// to render something than nothing over one missing line).
    public let body: String

    /// Line count of the *whole* file, matching what CodeDocument reports for
    /// plain source, so the header reads the same either way.
    public let lineCount: Int

    /// Reuses CodeDocument's number: LaTeX source is always small, this is
    /// generous headroom, not a real constraint.
    public static let sizeLimit = CodeDocument.sizeLimit

    public init(url: URL) throws {
        let name = url.lastPathComponent
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
        guard size > 0 else { throw QLAllError.empty }
        guard size <= Self.sizeLimit else {
            throw QLAllError.fileTooLarge(actual: size, limit: Self.sizeLimit)
        }

        let data = try TextFileReader.data(at: url, limit: Self.sizeLimit)
        guard CodeDocument.looksTextual(data) else { throw QLAllError.notText }
        let decoded = try TextFileReader.decode(data, legacy: .windowsCP1252)

        // Normalise line endings up front so every later scan can treat "\n"
        // as the one and only line separator — CRLF merges into a single
        // grapheme cluster in Swift, which bit the CSV parser earlier this
        // project (see docs/99-KNOWN-ISSUES.md); doing it once here means
        // the interpreter below never has to think about it again.
        let normalised = decoded.text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        guard let beginRange = normalised.range(of: "\\begin{document}") else {
            throw QLAllError.malformed("\(name): no \\begin{document}")
        }
        var content = String(normalised[beginRange.upperBound...])
        if let endRange = content.range(of: "\\end{document}") {
            content = String(content[..<endRange.lowerBound])
        }
        guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw QLAllError.empty
        }

        self.body = content
        self.lineCount = normalised.reduce(into: 1) { count, character in
            if character == "\n" { count += 1 }
        }
    }
}
