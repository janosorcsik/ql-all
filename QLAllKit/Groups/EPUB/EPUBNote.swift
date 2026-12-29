import AppKit

/// Finds the text of a footnote, for showing it beside the place that cites
/// it. Following the link instead takes the reader to another document, away
/// from the sentence being read.
enum EPUBNote {
    /// Longest note shown in the popover, in UTF-16 units; the rest is one click
    /// away in the book itself.
    static let maxLength = 2400
    /// At most this many characters is a note's number, not its text.
    private static let markerLength = 12
    /// A list item's bullet stands before the place its `id` points at.
    private static let bulletLength = 6

    /// Whether a link's own text reads as a note marker: `1`, `[12]`, `*`,
    /// `(a)`. For books that do not say which links are note references.
    static func looksLikeMarker(_ label: String) -> Bool {
        var text = Substring(label.trimmingCharacters(in: .whitespacesAndNewlines))
        if let first = text.first, let last = text.last, text.count >= 3,
           (first == "[" && last == "]") || (first == "(" && last == ")") {
            text = text.dropFirst().dropLast()
        }
        guard !text.isEmpty, text.count <= 4 else { return false }
        if text.allSatisfy(\.isNumber) { return true }
        if text.allSatisfy({ "*†‡§¶#".contains($0) }) { return true }
        return text.count == 1 && text.first!.isLetter && text.first!.isLowercase
    }

    /// The popover's title for a reference shown as `label`.
    static func title(for label: String) -> String {
        let number = label.filter(\.isNumber)
        return number.isEmpty || number.count > 4 ? "Note" : "Note \(number)"
    }

    /// The note `fragment` names in `rendered`, laid out for the popover, or
    /// `nil` when there is nothing there that reads as a note. `declared` is
    /// for a link the book itself marks as a note reference; the others are
    /// held to a note's usual shape.
    static func text(for fragment: String, in rendered: XHTMLAttributedBuilder.Rendered,
                     declared: Bool) -> NSAttributedString? {
        guard let found = range(of: fragment, in: rendered, declared: declared) else { return nil }
        let note = NSMutableAttributedString(attributedString: rendered.text.attributedSubstring(from: found.note))

        // The way back to the citing sentence is closing the popover.
        note.enumerateAttribute(XHTMLAttributedBuilder.linkRoleKey,
                                in: NSRange(location: 0, length: note.length), options: .reverse) { value, range, _ in
            if value as? String == XHTMLAttributedBuilder.LinkRole.backlink.rawValue {
                note.deleteCharacters(in: range)
            }
        }
        trim(note)
        // A note opens with its own number, linked back to the text. The
        // popover's title already says which note this is.
        if note.length > 0, note.attribute(.link, at: 0, effectiveRange: nil) != nil {
            var marker = NSRange()
            _ = note.attribute(.link, at: 0, longestEffectiveRange: &marker,
                               in: NSRange(location: 0, length: note.length))
            if marker.length < note.length, looksLikeMarker(note.mutableString.substring(with: marker)) {
                note.deleteCharacters(in: marker)
                trim(note)
            }
        }
        guard note.length > 0 else { return nil }
        if found.isCut {
            note.append(NSAttributedString(string: "\u{2026}",
                                           attributes: note.attributes(at: note.length - 1, effectiveRange: nil)))
        }

        let whole = NSRange(location: 0, length: note.length)
        // Nothing in the popover navigates.
        note.removeAttribute(.link, range: whole)
        // A note is a list item or a definition as often as a paragraph; in
        // the popover it is the only thing there, and starts at the margin.
        note.enumerateAttribute(.paragraphStyle, in: whole) { value, range, _ in
            guard let style = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle else { return }
            style.firstLineHeadIndent = 0
            style.headIndent = 0
            style.lineHeightMultiple = Design.compactLeading
            note.addAttribute(.paragraphStyle, value: style, range: range)
        }
        return note
    }

    static func range(of fragment: String, in rendered: XHTMLAttributedBuilder.Rendered,
                      declared: Bool) -> (note: NSRange, isCut: Bool)? {
        // An index links page numbers, which read exactly like note numbers.
        if rendered.pageBreaks.contains(fragment) { return nil }
        if !declared, looksLikePageID(fragment) { return nil }
        let string = rendered.text.string as NSString
        guard let start = rendered.anchors[fragment], start < string.length else { return nil }
        let paragraph = string.paragraphRange(for: NSRange(location: start, length: 0))
        // A note opens its paragraph; the place that cites one sits in the
        // middle of a sentence. This is what keeps an unmarked link from a
        // note back to the text from opening a popover.
        if !declared, start - paragraph.location > bulletLength { return nil }

        var end = min(max(rendered.anchorEnds[fragment] ?? start, start), string.length)
        if isMarker(string, from: start, to: end) {
            // The id is on the note's number, not around the note: it runs
            // to the next id of the same pattern (`fn-4` to `fn-5`), or to
            // the end of the paragraph where there is none.
            let pattern = skeleton(fragment)
            let next = rendered.anchors
                .filter { $0.value > start && $0.key != fragment && skeleton($0.key) == pattern }
                .values.min()
            if let next {
                end = min(next, string.length)
            } else {
                // The number may be a paragraph of its own (a `<dt>`), with
                // an empty line before the text.
                end = paragraph.upperBound
                var extensions = 0
                while isMarker(string, from: start, to: end), end < string.length, extensions < 3 {
                    end = string.paragraphRange(for: NSRange(location: end, length: 0)).upperBound
                    extensions += 1
                }
            }
        }
        guard !isMarker(string, from: start, to: end) || declared, end > start else { return nil }
        let isCut = end - start > maxLength
        if isCut {
            // Not through the middle of a character.
            end = string.rangeOfComposedCharacterSequence(at: start + maxLength).location
        }
        return (NSRange(location: start, length: end - start), isCut)
    }

    /// `page_145`, `pg12`, `PageBreak-7`: a page of the print edition, in a
    /// book that does not mark it as one.
    static func looksLikePageID(_ id: String) -> Bool {
        let lowered = id.lowercased()
        guard let prefix = ["pagebreak", "page", "pg"].first(where: lowered.hasPrefix) else { return false }
        var rest = lowered.dropFirst(prefix.count)
        if let first = rest.first, "-_.".contains(first) { rest = rest.dropFirst() }
        return !rest.isEmpty && rest.allSatisfy { $0.isNumber || "ivxlcdm".contains($0) }
    }

    private static func isMarker(_ string: NSString, from start: Int, to end: Int) -> Bool {
        guard end - start <= 4 * markerLength else { return false }
        let text = string.substring(with: NSRange(location: start, length: end - start))
        return text.trimmingCharacters(in: .whitespacesAndNewlines).count <= markerLength
    }

    /// An id with its numbers taken out: `FOOTNOTE-12` and `FOOTNOTE-13` are
    /// the same kind of thing, `FOOTNOTE-12` and `page_40` are not.
    private static func skeleton(_ id: String) -> String {
        var result = ""
        var inNumber = false
        for character in id {
            if character.isNumber {
                if !inNumber { result.append("#") }
                inNumber = true
            } else {
                result.append(character)
                inNumber = false
            }
        }
        return result
    }

    private static func trim(_ text: NSMutableAttributedString) {
        let blank = CharacterSet.whitespacesAndNewlines
        func isBlank(at index: Int) -> Bool {
            guard let scalar = Unicode.Scalar(text.mutableString.character(at: index)) else { return false }
            return blank.contains(scalar)
        }
        while text.length > 0, isBlank(at: text.length - 1) {
            text.deleteCharacters(in: NSRange(location: text.length - 1, length: 1))
        }
        var lead = 0
        while lead < text.length, isBlank(at: lead) { lead += 1 }
        if lead > 0 { text.deleteCharacters(in: NSRange(location: 0, length: lead)) }
    }
}
