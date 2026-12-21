import Foundation

/// File extensions identify candidates. Playback still depends on the container and codec.
public enum MediaKind: String, Codable, Hashable, Sendable {
    case video, image, audio

    public static func detect(_ path: String) -> MediaKind? {
        switch (path as NSString).pathExtension.lowercased() {
        case "mov", "mp4", "m4v", "webm", "mkv", "avi", "mpg", "mpeg", "mxf", "3gp": .video
        case "jpg", "jpeg", "png", "heic", "heif", "tiff", "tif", "webp", "gif", "bmp", "avif", "exr": .image
        case "wav", "wave", "aiff", "aif", "mp3", "m4a", "aac", "caf", "flac", "ogg", "opus": .audio
        default: nil
        }
    }
}

public struct MediaAsset: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let kind: MediaKind
    /// For an unhydrated LFS pointer these are the declared bytes and digest of the original.
    public let bytes: Int64
    public let lfsSHA256: String?
}

/// Disposable inventory of one checkout. Scene assignments are explicit in storyboard.json.
/// A scan never writes project state, runs repository tools or downloads media.
public struct MediaCatalog: Sendable {
    /// A script or a Blender project can be enough to start a board before the first render.
    public let hasFiles: Bool
    public let assets: [MediaAsset]
    /// Local scripts and lyric sheets are references, never playable takes.
    public let documents: [String]
    public let warnings: [String]

    /// Call off the main thread. Large media files only need directory metadata.
    public static func scan(root: URL) throws -> MediaCatalog {
        try Task.checkCancellation()
        guard root.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        let root = MediaFiles.canonicalRoot(root)
        let manager = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isAliasFileKey, .fileSizeKey]
        var skipped = 0
        guard try root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true,
              let entries = manager.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                                errorHandler: { _, _ in skipped += 1; return true }) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        var warnings: [String] = [], byPath: [String: MediaAsset] = [:], documents = [String]()
        var hasFiles = false, visited = 0
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        for case let url as URL in entries {
            try Task.checkCancellation()
            visited += 1
            guard visited <= 50_000 else {
                warnings.append("Stopped after 50,000 entries. Open a smaller folder to see more files.")
                break
            }
            let path = String(url.path.dropFirst(prefix.count))
            guard url.path.hasPrefix(prefix), MediaFiles.isRelative(path),
                  let file = try? url.resourceValues(forKeys: keys), file.isSymbolicLink != true, file.isAliasFile != true else {
                entries.skipDescendants()
                skipped += 1
                continue
            }
            if file.isDirectory == true {
                if ["node_modules", "__pycache__", "DerivedData"].contains(url.lastPathComponent)
                    || ["storyboard/frames", "storyboard/inbox"].contains(path) {
                    entries.skipDescendants()
                }
                continue
            }
            guard path != MediaRepository.path, file.isRegularFile == true, let size = file.fileSize else { continue }
            hasFiles = true
            if let format = WritingFile.Format(path), format != .code {
                documents.append(path)
                continue
            }
            guard let kind = MediaKind.detect(path) else { continue }
            let pointer = size <= 1_024 ? lfsPointer(at: url) : nil
            byPath[path] = MediaAsset(path: path, kind: kind, bytes: pointer?.size ?? Int64(size), lfsSHA256: pointer?.sha)
        }
        if skipped > 0 { warnings.append("Skipped \(skipped) unreadable or unsafe entries, including links.") }
        let assets = byPath.values.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        try Task.checkCancellation()
        documents.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        return MediaCatalog(hasFiles: hasFiles, assets: assets, documents: documents, warnings: warnings)
    }

    /// Try only small files, with a second bound in case a checkout is changing during the scan.
    private static func lfsPointer(at url: URL) -> (size: Int64, sha: String)? {
        guard let handle = try? MediaFiles.reader(url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 1_025), data.count <= 1_024 else { return nil }
        let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
        guard lines.first == "version https://git-lfs.github.com/spec/v1",
              let oid = lines.first(where: { $0.hasPrefix("oid sha256:") })?.dropFirst(11),
              oid.count == 64, oid.allSatisfy({ $0.isASCII && $0.isHexDigit }),
              let bytes = lines.first(where: { $0.hasPrefix("size ") })?.dropFirst(5),
              let size = Int64(bytes), size >= 0 else { return nil }
        return (size, oid.lowercased())
    }
}
