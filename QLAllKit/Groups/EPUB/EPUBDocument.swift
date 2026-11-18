import Foundation

/// A parsed EPUB, far enough to show a table of contents and read the text.
///
/// An EPUB is a zip with a fixed skeleton:
///
///   * `META-INF/container.xml` names the package document (the OPF).
///   * The OPF carries the metadata, a *manifest* of every file in the book,
///     and a *spine* giving the reading order.
///   * The table of contents is either an EPUB 3 navigation document (a
///     manifest item with `properties="nav"`) or an EPUB 2 NCX file.
///
/// Everything is pulled with `LibArchive`, which reads the system libarchive.
/// The reader is sequential, so this takes three passes: find the OPF path,
/// read the OPF, then read the nav/NCX, cover and spine documents in one go.
/// Three walks over a few megabytes is cheaper than any zip library we could
/// have added as a dependency.
public struct EPUBDocument: Sendable {
    /// One entry in the table of contents.
    public struct Chapter: Sendable {
        public let title: String
        /// Archive-relative path of the XHTML document, already resolved
        /// against the OPF's directory.
        public let path: String
        /// Fragment after `#`, when the entry points inside a document.
        public let fragment: String?
        public let depth: Int
    }

    public let title: String
    public let authors: [String]
    public let publisher: String?
    public let language: String?
    public let published: String?
    public let identifier: String?

    /// Table of contents, flattened but carrying `depth` so the outline view
    /// can rebuild the nesting.
    public let chapters: [Chapter]
    /// Reading order, as archive-relative paths.
    public let spine: [String]
    /// Raw bytes of the cover image, when the book declares one.
    public let coverImage: Data?
    /// XHTML source of every spine document, keyed by archive path.
    public let documents: [String: Data]
    /// The book's raster and vector images, keyed by archive path. Bounded:
    /// what does not fit the budget is simply absent, and the reader shows
    /// the image's alt text instead.
    public let images: [String: Data]

    /// EPUBs are zips of text and images; anything past this is not a book we
    /// need to preview in a hurry.
    public static let sizeLimit = 256 * 1024 * 1024
    /// One image, and all images together. Text is read first and kept out of
    /// this budget, so a picture book cannot crowd the words out.
    static let imageEntryLimit = 16 * 1024 * 1024
    static let imageTotalLimit = 96 * 1024 * 1024
    /// Time allowed for reading the archive, all four passes together. A
    /// real book takes a fraction of a second; four separate budgets would
    /// let an archive built to be slow hold the preview four times as long.
    static let openBudget: Duration = .seconds(10)

    static let rightsPaths = ["META-INF/rights.xml", "META-INF/sinf.xml", "META-INF/license.lcpl"]

    /// Which rights management locked the book, as far as the files beside
    /// `encryption.xml` give it away. Each scheme leaves its own: Readium LCP
    /// a licence document, Apple a `sinf.xml`, Adobe its ADEPT `rights.xml`.
    static func protectionScheme(files: [String: Data]) -> String? {
        func mentions(_ path: String, _ words: [String]) -> Bool {
            guard let data = files[path] else { return false }
            let text = String(decoding: data.prefix(64 * 1024), as: UTF8.self).lowercased()
            return words.contains(where: text.contains)
        }
        if files["META-INF/license.lcpl"] != nil
            || mentions("META-INF/encryption.xml", ["readium.org", "license.lcpl"]) {
            return "Readium LCP"
        }
        if files["META-INF/sinf.xml"] != nil { return "Apple FairPlay" }
        if mentions("META-INF/rights.xml", ["adept", "adobe"]) { return "Adobe DRM" }
        return nil
    }

    public init(url: URL) throws {
        let size = try TextFileReader.fileSize(of: url)
        if size > Self.sizeLimit {
            throw QLAllError.fileTooLarge(actual: size, limit: Self.sizeLimit)
        }

        // One deadline for every pass below. A pass that runs into it
        // returns what it has; whatever it did not reach counts as missing.
        let deadline = ContinuousClock.now + Self.openBudget
        func missing(_ what: String) -> QLAllError {
            ContinuousClock.now >= deadline
                ? .malformed("EPUB: the archive took too long to read")
                : .malformed("EPUB: \(what) is missing")
        }

        // Pass 1 — the container tells us where the package document lives,
        // and `encryption.xml`, when there is one, which files are ciphertext.
        // The other three only say whose lock it is.
        let meta = try LibArchive.extract(
            at: url,
            paths: Set(["META-INF/container.xml", "META-INF/encryption.xml"] + Self.rightsPaths),
            maxEntryBytes: 1024 * 1024,
            deadline: deadline
        )
        guard let containerData = meta["META-INF/container.xml"] else {
            throw missing("META-INF/container.xml")
        }
        let encrypted = meta["META-INF/encryption.xml"].map(EncryptionParser.encryptedPaths) ?? []
        guard let opfPath = ContainerParser.rootfile(in: containerData) else {
            throw QLAllError.malformed("EPUB: the container names no package document")
        }

        // Pass 2 — the package document.
        guard let opfData = try LibArchive.extract(at: url, paths: [opfPath],
                                                   maxEntryBytes: 16 * 1024 * 1024,
                                                   deadline: deadline)[opfPath] else {
            throw missing(opfPath)
        }
        let package = PackageParser.parse(opfData)
        guard !package.spine.isEmpty else {
            throw QLAllError.malformed("EPUB: the package has an empty spine")
        }

        // Hrefs inside the OPF are relative to the OPF's own directory.
        let base = (opfPath as NSString).deletingLastPathComponent
        func resolve(_ href: String) -> String {
            Self.archivePath(href.removingPercentEncoding ?? href, relativeTo: base)
        }

        let spinePaths = package.spine.compactMap { package.manifest[$0]?.href }.map(resolve)
        // Font obfuscation lists fonts only. When the text itself is listed
        // the book is DRM-protected, and its chapters would show as noise.
        if !spinePaths.isEmpty, spinePaths.allSatisfy(encrypted.contains) {
            throw QLAllError.protected(Self.protectionScheme(files: meta))
        }
        let navPath = package.navigationHref.map(resolve)
        let coverPath = package.coverHref.map(resolve)

        // Pass 3 — the navigation document, the cover and the text, together.
        var wanted = Set(spinePaths)
        if let navPath { wanted.insert(navPath) }
        if let coverPath { wanted.insert(coverPath) }
        try Task.checkCancellation()
        let payload = try LibArchive.extract(at: url, paths: wanted,
                                             maxEntryBytes: 32 * 1024 * 1024,
                                             maxTotalBytes: 256 * 1024 * 1024,
                                             deadline: deadline)

        var chapters: [Chapter] = []
        if let navPath, let navData = payload[navPath] {
            let navBase = (navPath as NSString).deletingLastPathComponent
            if package.navigationIsNCX {
                chapters = NavigationParser.parseNCX(navData, base: navBase)
            } else {
                chapters = NavigationParser.parseNav(navData, base: navBase)
            }
        }
        // Some books ship a broken or absent TOC. Falling back to the spine is
        // better than showing an empty sidebar, and the document titles are
        // usually good enough to navigate by.
        if chapters.isEmpty {
            chapters = spinePaths.enumerated().map { index, path in
                Chapter(
                    title: TitleExtractor.title(of: payload[path]) ?? "Section \(index + 1)",
                    path: path,
                    fragment: nil,
                    depth: 0
                )
            }
        }

        // Pass 4 — the pictures, with a budget of their own.
        try Task.checkCancellation()
        let imagePaths = Set(package.manifest.values
            .filter { $0.mediaType.hasPrefix("image/") }
            .map { resolve($0.href) })
            .subtracting(encrypted)
        let imagePayload = try LibArchive.extract(at: url, paths: imagePaths,
                                                  maxEntryBytes: Self.imageEntryLimit,
                                                  maxTotalBytes: Self.imageTotalLimit,
                                                  deadline: deadline)

        // No file-name fallback: the Quick Look panel already shows it.
        self.title = package.title ?? ""
        self.authors = package.authors
        self.publisher = package.publisher
        self.language = package.language
        self.published = package.published
        self.identifier = package.identifier
        self.chapters = chapters
        self.spine = spinePaths
        self.coverImage = coverPath.flatMap { payload[$0] }
        let spineSet = Set(spinePaths)
        self.documents = payload.filter { spineSet.contains($0.key) && !encrypted.contains($0.key) }
        self.images = imagePayload
    }

    /// Joins `href` onto `base` and resolves `.` and `..`, the way a browser
    /// resolves a relative URL.
    ///
    /// Not `NSString.standardizingPath`: it only resolves `..` in absolute
    /// paths, so `OEBPS/nav/../Text/ch1.xhtml` came back unchanged, matched
    /// no spine entry, and every table-of-contents link written with `../`
    /// opened an empty chapter. It also expands a leading `~`. A `..` that
    /// would climb above the archive root is dropped.
    static func archivePath(_ href: String, relativeTo base: String) -> String {
        var components: [Substring] = []
        let joined = href.hasPrefix("/") || base.isEmpty ? href : base + "/" + href
        for component in joined.split(separator: "/", omittingEmptySubsequences: true) {
            switch component {
            case ".": continue
            case "..": if !components.isEmpty { components.removeLast() }
            default: components.append(component)
            }
        }
        return components.joined(separator: "/")
    }

    /// One-line description for the preview header.
    public var summary: String {
        var parts: [String] = []
        if !authors.isEmpty { parts.append(authors.joined(separator: ", ")) }
        if let publisher { parts.append(publisher) }
        if let published { parts.append(String(published.prefix(4))) }
        parts.append(Human.count(spine.count, "section"))
        return Human.fields(parts)
    }
}

// MARK: - container.xml

private enum ContainerParser {
    /// `<rootfiles><rootfile full-path="OEBPS/content.opf" .../></rootfiles>`
    static func rootfile(in data: Data) -> String? {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = true
        parser.parse()
        return delegate.path
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var path: String?

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName: String?,
            attributes: [String: String]
        ) {
            guard path == nil, elementName == "rootfile" else { return }
            // media-type is advisory; some books get it wrong, so take the
            // first rootfile if nothing declares itself as the package.
            if let full = attributes["full-path"] {
                path = (full.removingPercentEncoding ?? full)
                parser.abortParsing()
            }
        }
    }
}

// MARK: - encryption.xml

private enum EncryptionParser {
    /// Archive paths of everything the book declares encrypted:
    /// `<EncryptedData><CipherData><CipherReference URI="OEBPS/ch1.xhtml"/>`.
    /// The URIs are relative to the archive root.
    static func encryptedPaths(in data: Data) -> Set<String> {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = true
        parser.parse()
        return delegate.paths
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var paths = Set<String>()

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName: String?,
            attributes: [String: String]
        ) {
            guard elementName == "CipherReference", let uri = attributes["URI"] else { return }
            paths.insert(EPUBDocument.archivePath(uri.removingPercentEncoding ?? uri, relativeTo: ""))
        }
    }
}

// MARK: - The package document (OPF)

private struct Package {
    struct Item {
        let href: String
        let mediaType: String
        let properties: String
    }

    var title: String?
    var authors: [String] = []
    var publisher: String?
    var language: String?
    var published: String?
    var identifier: String?
    var manifest: [String: Item] = [:]
    var spine: [String] = []
    var navigationHref: String?
    var navigationIsNCX = false
    var coverHref: String?
}

private enum PackageParser {
    static func parse(_ data: Data) -> Package {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = true
        parser.parse()
        return delegate.finish()
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        private var package = Package()
        private var text = ""
        private var element = ""
        /// EPUB 2 points at its cover through `<meta name="cover" content="id"/>`.
        private var coverID: String?
        /// `<spine toc="ncx-id">` names the EPUB 2 navigation document.
        private var ncxID: String?

        func finish() -> Package {
            // EPUB 3 first: a manifest item flagged `nav` is the real TOC.
            if let nav = package.manifest.first(where: { $0.value.properties.contains("nav") }) {
                package.navigationHref = nav.value.href
                package.navigationIsNCX = false
            } else if let ncxID, let ncx = package.manifest[ncxID] {
                package.navigationHref = ncx.href
                package.navigationIsNCX = true
            } else if let ncx = package.manifest.first(where: { $0.value.mediaType == "application/x-dtbncx+xml" }) {
                package.navigationHref = ncx.value.href
                package.navigationIsNCX = true
            }

            if let item = package.manifest.first(where: { $0.value.properties.contains("cover-image") }) {
                package.coverHref = item.value.href
            } else if let coverID, let item = package.manifest[coverID] {
                package.coverHref = item.href
            } else if let guess = package.manifest.values.first(where: {
                $0.mediaType.hasPrefix("image/")
                    && $0.href.lowercased().contains("cover")
            }) {
                // Plenty of books declare no cover at all but ship one under an
                // obvious name; guessing beats a blank icon.
                package.coverHref = guess.href
            }
            return package
        }

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName: String?,
            attributes: [String: String]
        ) {
            element = elementName
            text = ""
            switch elementName {
            case "item":
                guard let id = attributes["id"], let href = attributes["href"] else { return }
                package.manifest[id] = Package.Item(
                    href: href,
                    mediaType: attributes["media-type"] ?? "",
                    properties: attributes["properties"] ?? ""
                )
            case "itemref":
                if let idref = attributes["idref"] { package.spine.append(idref) }
            case "spine":
                ncxID = attributes["toc"]
            case "meta":
                if attributes["name"]?.lowercased() == "cover" { coverID = attributes["content"] }
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            text += string
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName: String?
        ) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            defer { text = "" }
            guard !value.isEmpty else { return }
            switch elementName {
            case "title" where package.title == nil: package.title = value
            case "creator": package.authors.append(value)
            case "publisher" where package.publisher == nil: package.publisher = value
            case "language" where package.language == nil: package.language = value
            case "date" where package.published == nil: package.published = value
            case "identifier" where package.identifier == nil: package.identifier = value
            default: break
            }
        }
    }
}

// MARK: - Navigation (EPUB 3 nav / EPUB 2 NCX)

enum NavigationParser {
    static func parseNav(_ data: Data, base: String) -> [EPUBDocument.Chapter] {
        let delegate = NavDelegate(base: base)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = true
        parser.parse()
        return delegate.chapters
    }

    static func parseNCX(_ data: Data, base: String) -> [EPUBDocument.Chapter] {
        let delegate = NCXDelegate(base: base)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = true
        parser.parse()
        return delegate.chapters
    }

    /// Turn an href from a navigation document into an archive path plus the
    /// optional fragment.
    static func resolve(_ href: String, base: String) -> (path: String, fragment: String?) {
        let decoded = href.removingPercentEncoding ?? href
        let parts = decoded.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let file = String(parts.first ?? "")
        let fragment = parts.count > 1 ? String(parts[1]) : nil
        return (EPUBDocument.archivePath(file, relativeTo: base), fragment)
    }

    /// EPUB 3: `<nav epub:type="toc"><ol><li><a href="...">Title</a>…`
    private final class NavDelegate: NSObject, XMLParserDelegate {
        var chapters: [EPUBDocument.Chapter] = []
        private let base: String
        private var depth = -1
        private var pendingHref: String?
        private var text = ""
        /// Books often ship several navs (toc, landmarks, page-list). Only the
        /// first one, or the one typed `toc`, is the table of contents.
        private var insideTOC = false
        private var sawTOC = false

        init(base: String) { self.base = base }

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName: String?,
            attributes: [String: String]
        ) {
            switch elementName {
            case "nav":
                let type = attributes["type"] ?? attributes["epub:type"] ?? ""
                insideTOC = type.contains("toc") || (type.isEmpty && !sawTOC)
                if insideTOC { sawTOC = true }
            case "ol" where insideTOC:
                depth += 1
            case "a" where insideTOC:
                pendingHref = attributes["href"]
                text = ""
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if pendingHref != nil { text += string }
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName: String?
        ) {
            switch elementName {
            case "a" where insideTOC:
                defer { pendingHref = nil; text = "" }
                guard let href = pendingHref else { return }
                let title = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !title.isEmpty else { return }
                let target = NavigationParser.resolve(href, base: base)
                chapters.append(EPUBDocument.Chapter(
                    title: title,
                    path: target.path,
                    fragment: target.fragment,
                    depth: max(0, depth)
                ))
            case "ol" where insideTOC:
                depth -= 1
            case "nav":
                insideTOC = false
            default:
                break
            }
        }
    }

    /// EPUB 2: `<navMap><navPoint><navLabel><text>…</text></navLabel><content src="…"/>`
    private final class NCXDelegate: NSObject, XMLParserDelegate {
        var chapters: [EPUBDocument.Chapter] = []
        private let base: String
        private var depth = -1
        private var label: String?
        private var text = ""
        private var collecting = false

        init(base: String) { self.base = base }

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName: String?,
            attributes: [String: String]
        ) {
            switch elementName {
            case "navPoint":
                depth += 1
                label = nil
            case "text":
                collecting = true
                text = ""
            case "content":
                // Only inside a `navPoint`: the `pageList` and `navList`
                // that follow the map have `content` elements of their own.
                guard depth >= 0, let src = attributes["src"], let title = label else { return }
                let target = NavigationParser.resolve(src, base: base)
                chapters.append(EPUBDocument.Chapter(
                    title: title,
                    path: target.path,
                    fragment: target.fragment,
                    depth: max(0, depth)
                ))
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if collecting { text += string }
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName: String?
        ) {
            switch elementName {
            case "text":
                collecting = false
                let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if label == nil, !value.isEmpty { label = value }
            case "navPoint":
                depth -= 1
                label = nil
            default:
                break
            }
        }
    }
}

// MARK: - Fallback titles

private enum TitleExtractor {
    /// Fish the `<title>` out of an XHTML document, for books with no TOC.
    static func title(of data: Data?) -> String? {
        guard let data else { return nil }
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = true
        parser.parse()
        return delegate.title
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var title: String?
        private var collecting = false
        private var text = ""

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName: String?,
            attributes: [String: String]
        ) {
            if elementName == "title" { collecting = true; text = "" }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if collecting { text += string }
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName: String?
        ) {
            guard elementName == "title", collecting else { return }
            collecting = false
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            title = value.isEmpty ? nil : value
            parser.abortParsing()
        }
    }
}
