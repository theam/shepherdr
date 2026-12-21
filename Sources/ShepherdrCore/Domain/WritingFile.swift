import Darwin
import Foundation

/// A snapshot of a script, lyric sheet or note. The original bytes, not a date or
/// a normalized String, are the precondition for replacing a file an agent can edit.
public struct WritingFile: Sendable {
    public enum Format: Sendable {
        case markdown, plain, code

        private static let markdownExtensions = ["md", "markdown", "mdown", "mkd", "mkdn"]
        private static let plainExtensions = ["txt", "fountain", "lyrics", "lrc"]
        public static let extensions = markdownExtensions + plainExtensions
        private static let codeExtensions: Set<String> = [
            "swift", "m", "mm", "h", "hpp", "c", "cc", "cpp", "cs", "rs", "go", "java", "kt", "scala",
            "py", "pyi", "rb", "php", "lua", "pl", "r", "sh", "bash", "zsh", "fish", "sql", "graphql",
            "js", "mjs", "cjs", "jsx", "ts", "tsx", "vue", "svelte", "css", "scss", "less", "html", "htm",
            "xhtml", "xml", "svg", "json", "jsonc", "jsonl", "yaml", "yml", "toml", "ini", "cfg", "conf",
            "gradle", "xcconfig", "pbxproj", "plist", "strings", "metal", "glsl", "vert", "frag", "dart",
            "diff", "patch", "env", "tex", "cmake", "gd", "ex", "exs", "vtt", "srt", "csv", "tsv"
        ]
        private static let codeNames: Set<String> = [
            "makefile", "dockerfile", "gemfile", "rakefile", "podfile", "package.resolved",
            ".gitignore", ".gitattributes", ".editorconfig", ".env", ".npmrc", ".prettierrc", ".eslintrc"
        ]

        public init?(_ path: String) {
            let ext = (path as NSString).pathExtension.lowercased()
            if Self.markdownExtensions.contains(ext) { self = .markdown }
            else if Self.plainExtensions.contains(ext) { self = .plain }
            else if Self.codeExtensions.contains(ext) || Self.codeNames.contains((path as NSString).lastPathComponent.lowercased()) { self = .code }
            else { return nil }
        }
    }

    public let url: URL
    public let text: String
    public let stamp: MediaFiles.Stamp
    public let isWritable: Bool
    private let bytes: Data
    private let ending: String
    private static let bom = Data([0xef, 0xbb, 0xbf])
    private static let limit = 2 * 1024 * 1024

    /// A file URL may have an anchor. Never interpret a nonlocal file host, a
    /// percent-encoded slash or a remote web URL as an editable file on this Mac.
    public static func location(_ url: URL) -> URL? {
        guard url.isFileURL, ["", "localhost"].contains(url.host()?.lowercased() ?? ""),
              !url.path(percentEncoded: true).lowercased().contains("%2f"),
              !url.path.contains("\0"), Format(url.path) != nil else { return nil }
        // standardizedFileURL removes /private on macOS, introducing the
        // /var or /tmp symlink that our no-follow reader deliberately refuses.
        // Resolve just the parent. Never resolve a symlink at the file itself.
        let parent = MediaFiles.canonicalRoot(url.deletingLastPathComponent())
        return parent.appendingPathComponent(url.lastPathComponent, isDirectory: false)
    }

    /// Resolve explicitly clicked Markdown targets relative to the document, not
    /// the app's working directory. Opening Markdown never launches custom URLs.
    public static func link(_ target: String, from file: URL) -> URL? {
        guard file.isFileURL, !target.isEmpty, !target.hasPrefix("//"),
              target.rangeOfCharacter(from: .controlCharacters) == nil,
              let url = URL(string: target, relativeTo: file)?.absoluteURL else { return nil }
        switch url.scheme?.lowercased() {
        case "http", "https": return url.host() == nil ? nil : url
        case "mailto": return url
        case "file":
            guard ["", "localhost"].contains(url.host()?.lowercased() ?? ""),
                  !url.path.contains("\0"), !url.path(percentEncoded: true).lowercased().contains("%2f")
            else { return nil }
            return url
        default: return nil
        }
    }

    /// Automatic embeds have narrower access than a deliberate link click.
    /// No remote fetch, file: URL, parent traversal, hidden entry or symlink.
    public static func imageData(_ target: String, beside file: URL) -> Data? {
        guard file.isFileURL, let decoded = target.removingPercentEncoding else { return nil }
        let path = decoded.hasPrefix("./") ? String(decoded.dropFirst(2)) : decoded
        guard ["jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "tiff", "tif"].contains((path as NSString).pathExtension.lowercased()),
              let source = MediaFiles.resolve(path, in: file.deletingLastPathComponent()),
              let handle = try? MediaFiles.reader(source) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 8_000_001), data.count <= 8_000_000 else { return nil }
        return data
    }

    public init(reading url: URL) throws {
        guard let file = Self.location(url) else { throw MediaProblem("Choose a local Markdown or text file.") }
        guard let stamp = MediaFiles.Stamp(file) else { throw MediaProblem("The file is missing or isn’t a regular file.") }
        let bytes = try Self.read(file)
        guard stamp == MediaFiles.Stamp(file) else { throw Self.conflict }
        let content = bytes.dropFirst(bytes.starts(with: Self.bom) ? Self.bom.count : 0)
        guard !content.contains(0), let raw = String(data: content, encoding: .utf8) else {
            throw MediaProblem("The editor needs UTF-8 text. Open this file in its default app.")
        }
        guard !content.starts(with: "version https://git-lfs.github.com/spec/v1".utf8) else {
            throw MediaProblem("Only a Git LFS pointer is available. Fetch the original and reload.")
        }
        // TextKit inserts LF. Restore uniform CRLF or CR files on save. Leave
        // mixed endings untouched in the buffer, including the final newline.
        let withoutPairs = raw.replacingOccurrences(of: "\r\n", with: "")
        if raw.contains("\r\n"), !withoutPairs.contains("\n"), !withoutPairs.contains("\r") {
            ending = "\r\n"
        } else if raw.contains("\r"), !raw.contains("\n"), !raw.contains("\r\n") {
            ending = "\r"
        } else {
            ending = "\n"
        }
        text = ending == "\n" ? raw : raw.replacingOccurrences(of: ending, with: "\n")
        self.bytes = bytes
        self.stamp = stamp
        self.url = file
        isWritable = FileManager.default.isWritableFile(atPath: file.path)
    }

    private static var conflict: MediaProblem {
        MediaProblem("The file changed on disk. Save a copy or reload before saving.")
    }

    private static func read(_ file: URL) throws -> Data {
        let handle = try MediaFiles.reader(file)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw MediaProblem("This file exceeds 2 MiB. Open it in its default app.") }
        return data
    }

    public func encoded(_ draft: String) -> Data {
        var data = bytes.starts(with: Self.bom) ? Self.bom : Data()
        let content = ending == "\n" ? draft : draft.replacingOccurrences(of: "\n", with: ending)
        data.append(contentsOf: content.utf8)
        return data
    }

    public func hasSameContents(as other: Self) -> Bool { bytes == other.bytes }

    public func save(_ draft: String) throws -> Self {
        let data = encoded(draft)
        guard data.count <= Self.limit, !data.contains(0) else {
            throw MediaProblem("Save a copy. The editor supports up to 2 MiB of UTF-8 text without null characters.")
        }
        guard !draft.hasPrefix("version https://git-lfs.github.com/spec/v1") else {
            throw MediaProblem("This looks like a Git LFS pointer. Save a copy instead.")
        }
        let dir = open(url.deletingLastPathComponent().path, O_DIRECTORY | O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard dir >= 0 else { throw MediaProblem("The folder is unavailable.") }
        defer { close(dir) }
        guard flock(dir, LOCK_EX | LOCK_NB) == 0 else { throw MediaProblem("Another save is in progress. Try again.") }
        defer { _ = flock(dir, LOCK_UN) }
        var original = stat()
        guard fstatat(dir, url.lastPathComponent, &original, AT_SYMLINK_NOFOLLOW) == 0,
              original.st_mode & S_IFMT == S_IFREG, try Self.read(url) == bytes else { throw Self.conflict }
        if data == bytes { return self }
        guard isWritable, FileManager.default.isWritableFile(atPath: url.path) else {
            throw MediaProblem("This file is read-only. Save a copy instead.")
        }
        try MediaFiles.write(data, as: url.lastPathComponent, in: dir, exclusive: false,
                             permissions: original.st_mode & 0o777) {
            guard try Self.read(url) == bytes else { throw Self.conflict }
        }
        let saved = try Self(reading: url)
        guard saved.bytes == data else { throw Self.conflict }
        return saved
    }

    /// The recovery path never replaces an existing file, including the original.
    public func copy(_ draft: String, to destination: URL) throws {
        guard destination.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
        try encoded(draft).write(to: destination, options: .withoutOverwriting)
    }
}
