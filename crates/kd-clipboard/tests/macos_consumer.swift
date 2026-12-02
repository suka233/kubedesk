// Independent AppKit consumer for the opt-in interprocess test.
import AppKit
import CryptoKit

enum ValidationError: Error { case mismatch(String) }
func require(_ condition: Bool, _ message: String) throws {
    if !condition { throw ValidationError.mismatch(message) }
}
func hash(_ url: URL) throws -> String {
    SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
}
func inventory(_ url: URL, _ relative: String) throws -> [(URL, String)] {
    var entries = [(url, relative)]
    if (try url.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true {
        for child in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey]) {
            entries += try inventory(child, relative + "/" + child.lastPathComponent)
        }
    }
    return entries
}

do {
    let board = NSPasteboard.general
    if CommandLine.arguments[1] == "image" {
        let bytes = board.data(forType: .png) ?? Data()
        try require(bytes.starts(with: [137,80,78,71,13,10,26,10]), "clipboard image is not PNG")
        try require(!(board.types ?? []).contains(.fileURL), "image was offered as a file")
        print("PNG verified: \(bytes.count) bytes; no file URL")
    } else {
        let source = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).resolvingSymlinksInPath()
        var actual = Set<String>()
        for item in board.pasteboardItems ?? [] {
            guard let value = item.string(forType: .fileURL), let supplied = URL(string: value) else {
                throw ValidationError.mismatch("missing file URL")
            }
            let root = supplied.resolvingSymlinksInPath()
            for (url, relative) in try inventory(root, root.lastPathComponent) {
                actual.insert(relative)
                let expected = source.appendingPathComponent(relative)
                let directory = (try url.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true
                let expectedDirectory = (try expected.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true
                try require(directory == expectedDirectory, "entry type changed: \(relative)")
                if !directory {
                    let digest = try hash(url)
                    try require(digest == hash(expected), "content hash changed: \(relative)")
                    print("SHA256 \(digest) \(relative)")
                }
            }
        }
        var expected = Set<String>()
        for child in try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
            for (_, relative) in try inventory(child, child.lastPathComponent) { expected.insert(relative) }
        }
        try require(!actual.isEmpty && actual == expected, "file names or tree changed")
        print("Files verified: \(actual.count) entries, matching names and contents")
    }
} catch {
    fputs("clipboard validation failed: \(error)\n", stderr)
    exit(1)
}
