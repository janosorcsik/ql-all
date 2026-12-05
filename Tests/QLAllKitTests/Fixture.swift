import Foundation

/// A scratch directory per test, removed when the fixture goes away.
final class Fixture {
    let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("QLAllKitTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    @discardableResult
    func file(_ name: String, _ contents: String) throws -> URL {
        try file(name, Data(contents.utf8))
    }

    @discardableResult
    func file(_ name: String, _ data: Data) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    /// Runs a command-line tool in the fixture directory, for building
    /// archives with the system's own zip/tar/gzip.
    func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw CocoaError(.executableLoad, userInfo: [NSLocalizedDescriptionKey: "\(tool) failed"])
        }
    }
}

/// Bencode string: `<length>:<bytes>`.
func s(_ text: String) -> String { "\(text.utf8.count):\(text)" }

/// A `.torrent` whose `info` dictionary lists `files`; `root` adds keys beside `info`.
func torrent(files: String, root: String = "", name: String = "pack") -> String {
    "d\(root)4:infod5:files\(files)4:name\(s(name))12:piece lengthi16384e6:pieces0:ee"
}

/// Rows in an outline, folders included.
func rowCount<Node>(_ nodes: [Node], _ children: KeyPath<Node, [Node]>) -> Int {
    nodes.reduce(0) { $0 + 1 + rowCount($1[keyPath: children], children) }
}
