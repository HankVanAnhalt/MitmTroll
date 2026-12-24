import Foundation
import Testing
@testable import MitmTroll

/// Reads `text` as the start of an addon file.
func header(_ text: String) throws -> AddonHeader {
    let url = FileManager.default.temporaryDirectory.appending(path: "mitmtroll-test-\(UUID().uuidString).py")
    try text.write(to: url, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: url) }
    return AddonHeader(fileAt: url)
}

struct AddonHeaderTests {
    @Test func readsNameDescriptionAndHosts() throws {
        let header = try header("""
            #!name = Example
            #!desc = Rewrites the example API.
            #!hostname = api.example.com, *.cdn.example.com ,, example.org:8443

            from mitmproxy import http
            """)
        #expect(header.name == "Example")
        #expect(header.description == "Rewrites the example API.")
        #expect(header.hosts == ["api.example.com", "*.cdn.example.com", "example.org:8443"])
    }

    @Test func endsAtTheFirstLineThatIsNoComment() throws {
        let header = try header("""
            #!name = Example
            \"\"\"Docstring.\"\"\"
            #!hostname = too-late.example.com
            """)
        #expect(header.name == "Example")
        #expect(header.hosts.isEmpty)
    }

    @Test func skipsBlankLinesAndOtherCommentsAndIgnoresCase() throws {
        let header = try header("""
            # A plain comment

            #!HostName = a.example.com
            #! desc=No spaces
            """)
        #expect(header.hosts == ["a.example.com"])
        #expect(header.description == "No spaces")
    }

    @Test func readsWindowsLineEndingsAndAByteOrderMark() throws {
        let header = try header("\u{FEFF}#!name = Example\r\n#!hostname = a.example.com\r\n\r\nimport os\r\n")
        #expect(header.name == "Example")
        #expect(header.hosts == ["a.example.com"])
    }

    @Test func hostnameLinesAddUp() throws {
        let header = try header("""
            #!hostname = a.example.com
            #!hostname = b.example.com, c.example.com
            """)
        #expect(header.hosts == ["a.example.com", "b.example.com", "c.example.com"])
    }

    @Test func missingFileHasAnEmptyHeader() {
        let header = AddonHeader(fileAt: URL(filePath: "/nonexistent/addon.py"))
        #expect(header.name == nil)
        #expect(header.hosts.isEmpty)
    }
}

/// The patterns decide what gets decrypted, and what goes through the split tunnel: too
/// broad decrypts more than asked for, too narrow lets traffic past the addons.
struct HostPatternTests {
    /// Like mitmproxy, which uses Python's re.search with re.IGNORECASE.
    private func matches(_ patterns: [String], _ text: String) -> Bool {
        patterns.contains { pattern in
            let regex = try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
            return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
    }

    @Test func exactHostOnAnyPort() throws {
        let patterns = try header("#!hostname = api.example.com").allowHostPatterns
        #expect(matches(patterns, "api.example.com:443"))
        #expect(matches(patterns, "API.Example.com:8080"))
        #expect(!matches(patterns, "apixexample.com:443"), "dots must be literal")
        #expect(!matches(patterns, "evil.api.example.com:443"))
        #expect(!matches(patterns, "api.example.com.evil.com:443"))
    }

    @Test func wildcardMatchesSubdomainsOnly() throws {
        let patterns = try header("#!hostname = *.example.com").allowHostPatterns
        #expect(matches(patterns, "a.example.com:443"))
        #expect(matches(patterns, "a.b.example.com:443"))
        #expect(!matches(patterns, "example.com:443"))
        #expect(!matches(patterns, "a.example.com.evil.com:443"))
    }

    @Test func questionMarkMatchesOneCharacter() throws {
        let patterns = try header("#!hostname = api?.example.com").allowHostPatterns
        #expect(matches(patterns, "api1.example.com:443"))
        #expect(!matches(patterns, "api12.example.com:443"))
    }

    @Test func portLimitsDecryptionToThatPort() throws {
        let patterns = try header("#!hostname = example.com:8443").allowHostPatterns
        #expect(matches(patterns, "example.com:8443"))
        #expect(!matches(patterns, "example.com:443"))
    }

    @Test func splitTunnelMatchesHostNamesWithoutPorts() throws {
        let patterns = try header("#!hostname = api.example.com, *.cdn.example.com, example.org:8443").splitTunnelPatterns
        #expect(matches(patterns, "api.example.com"))
        #expect(matches(patterns, "a.b.cdn.example.com"))
        #expect(matches(patterns, "example.org"), "a host with a port is routed on every port")
        #expect(!matches(patterns, "cdn.example.com"))
        #expect(!matches(patterns, "x.api.example.com"))
        #expect(!matches(patterns, "api.example.com.evil.com"))
    }
}

struct AddonFilesTests {
    @Test func readsOneFilesFolder() throws {
        let header = try header("#!name = Example\n#!files = example\n#!files = example\n")
        #expect(header.files == "example")
        #expect(header.invalidFiles == nil)
        #expect(header.filesFolder == Paths.addonFiles.appending(path: "example"))
    }

    @Test func refusesNamesThatLeadOutOfTheConfdir() throws {
        for value in ["..", ".", "../..", "a/b", "/tmp", ".hidden", "~/x", "", "a\0b"] {
            let header = try header("#!files = \(value)\n")
            #expect(header.files == nil, "\(value)")
        }
        #expect(try header("#!files = ../..\n").invalidFiles == "../..")
    }

    @Test func refusesTwoFolders() throws {
        let header = try header("#!files = a\n#!files = b\n")
        #expect(header.files == nil)
        #expect(header.invalidFiles == "a, b")
    }

    @Test func deletesOnlyWhatsInTheFolder() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "mitmtroll-files-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = base.appending(path: "example")
        let outside = base.appending(path: "outside")
        try FileManager.default.createDirectory(at: folder.appending(path: "sub"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data(count: 10).write(to: folder.appending(path: "a.txt"))
        try Data(count: 5).write(to: folder.appending(path: "sub/b.txt"))
        try Data().write(to: outside.appending(path: "keep.txt"))
        // Links inside the folder are deleted as links; what they point to stays.
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "link"), withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "sub/link.txt"), withDestinationURL: outside.appending(path: "keep.txt"))

        let files = AddonFiles(folder: folder)
        #expect(files.summary() == .init(count: 2, bytes: 15))
        try files.deleteContents()
        #expect(files.summary() == .init(count: 0, bytes: 0))
        #expect(FileManager.default.fileExists(atPath: folder.path), "the folder itself stays")
        #expect(FileManager.default.fileExists(atPath: outside.appending(path: "keep.txt").path))
    }

    @Test func refusesAFolderThatIsALink() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "mitmtroll-files-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let target = base.appending(path: "target")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try Data().write(to: target.appending(path: "keep.txt"))
        let link = base.appending(path: "example")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        let files = AddonFiles(folder: link)
        #expect(files.summary() == nil)
        #expect(throws: AddonFiles.NotAFolder.self) { try files.deleteContents() }
        #expect(FileManager.default.fileExists(atPath: target.appending(path: "keep.txt").path))
        #expect(AddonFiles(folder: base.appending(path: "missing")).summary() == nil)
    }
}
