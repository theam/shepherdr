import AVFoundation
import CryptoKit
import Darwin
import Foundation

public struct MediaProblem: LocalizedError, Sendable {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
}

/// Project documents are untrusted. Accept file names inside the chosen folder only. Don't
/// follow symlinks, interpret URLs, hydrate pointers, or let a QuickTime file open other files.
public enum MediaFiles {
    /// Resolve the user-selected directory once. Child paths must never follow symlinks.
    /// Foundation can preserve /var even when directory enumeration returns /private/var.
    public static func canonicalRoot(_ root: URL) -> URL {
        guard root.isFileURL, let path = realpath(root.path, nil) else { return root.standardizedFileURL }
        defer { free(path) }
        return URL(fileURLWithPath: String(cString: path), isDirectory: true)
    }

    public static func isRelative(_ path: String) -> Bool {
        !path.isEmpty && !path.contains("\\") && !path.contains(":")
            && path.rangeOfCharacter(from: .controlCharacters) == nil
            && path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
                !$0.isEmpty && !$0.hasPrefix(".")
            }
    }

    public static func resolve(_ path: String, in root: URL) -> URL? {
        try? existingFile(path, in: root)
    }

    /// Only a genuinely absent document allows creation of a new storyboard.
    /// A link, a directory in place of a file or an unreadable parent is an error.
    static func existingFile(_ path: String, in root: URL) throws -> URL? {
        guard root.isFileURL, isRelative(path) else { throw MediaProblem("Invalid project path.") }
        var dir = root
        let parts = path.split(separator: "/")
        for (index, part) in parts.enumerated() {
            dir.appendPathComponent(String(part), isDirectory: index + 1 < parts.count)
            var info = stat()
            guard lstat(dir.path, &info) == 0 else {
                if errno == ENOENT { return nil }
                throw MediaProblem("Unable to check \(path).")
            }
            guard (info.st_mode & S_IFMT) == (index + 1 == parts.count ? S_IFREG : S_IFDIR) else {
                throw MediaProblem("Expected a regular project file with no links — \(path)")
            }
        }
        return dir
    }

    public static func avAsset(_ url: URL) -> AVURLAsset {
        AVURLAsset(url: url, options: [
            AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
            AVURLAssetPreferPreciseDurationAndTimingKey: true
        ])
    }

    private static let pointer = Data("version https://git-lfs.github.com/spec/v1".utf8)

    public static func isPointer(_ url: URL) -> Bool {
        guard let data = try? prefix(url) else { return false }
        return data.starts(with: pointer)
    }

    private static func prefix(_ url: URL) throws -> Data {
        let handle = try reader(url)
        defer { try? handle.close() }
        return try handle.read(upToCount: 1024) ?? Data()
    }

    static func reader(_ url: URL) throws -> FileHandle {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw MediaProblem("Can’t open \(url.lastPathComponent) safely.") }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw MediaProblem("Expected an ordinary file.")
        }
        return handle
    }

    /// Stage and rename in the same pinned directory. Only use a single file name.
    static func write(_ data: Data, as name: String, in folder: Int32, exclusive: Bool,
                      permissions: mode_t? = nil, beforeRename: () throws -> Void = {}) throws {
        let temp = ".\(UUID().uuidString).tmp"
        let descriptor = openat(folder, temp, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, permissions ?? 0o644)
        guard descriptor >= 0 else { throw MediaProblem("Couldn’t create a temporary file in this folder.") }
        defer { unlinkat(folder, temp, 0) }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try file.write(contentsOf: data)
        if let permissions, fchmod(descriptor, permissions) != 0 {
            throw MediaProblem("Couldn’t preserve permissions for \(name).")
        }
        try file.synchronize()
        try file.close()
        try beforeRename()
        guard renameatx_np(folder, temp, folder, name, exclusive ? UInt32(RENAME_EXCL) : 0) == 0 else {
            throw MediaProblem("Couldn’t safely save \(name). Check permissions and reload.")
        }
    }

    public static func verified(_ take: MediaTake, in root: URL) async throws -> URL {
        guard MediaKind.detect(take.path) != nil, let url = resolve(take.path, in: root) else {
            throw MediaProblem("Missing or unavailable media in this folder — \(take.path)")
        }
        let data = try prefix(url)
        if data.starts(with: pointer) {
            throw MediaProblem("Only a Git LFS pointer is available. Fetch the original, then refresh.")
        }
        if data.isEmpty || data.range(of: Data("#EXTM3U".utf8)) != nil {
            throw MediaProblem("Empty files and playlists can’t be previewed.")
        }
        if let expected = take.sha256, try await digest(url) != expected {
            throw MediaProblem("The file has changed since this revision. Open the new bytes from Library to review them separately.")
        }
        return url
    }

    public static func digest(_ url: URL) async throws -> String {
        try await MediaDigests.shared.digest(url)
    }

    public static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Cheap invalidation for an open viewer and its thumbnails. Only a hash identifies a revision.
    public struct Stamp: Hashable, Sendable {
        private let device: dev_t
        private let inode: ino_t
        private let size: off_t
        private let changed: Int
        private let nanoseconds: Int

        public init?(_ url: URL) {
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            changed = info.st_ctimespec.tv_sec
            nanoseconds = info.st_ctimespec.tv_nsec
        }
    }
}

/// A bounded in-memory cache. Hash only inspected or explicitly pinned media, away from the UI.
private actor MediaDigests {
    static let shared = MediaDigests()
    private var hashes: [MediaFiles.Stamp: String] = [:]

    func digest(_ url: URL) throws -> String {
        try Task.checkCancellation()
        guard let stamp = MediaFiles.Stamp(url) else { throw MediaProblem("The original is missing.") }
        if let result = hashes[stamp] { return result }
        let handle = try MediaFiles.reader(url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let block = try handle.read(upToCount: 1024 * 1024), !block.isEmpty {
            try Task.checkCancellation()
            hash.update(data: block)
        }
        guard stamp == MediaFiles.Stamp(url) else {
            throw MediaProblem("The original changed during inspection. Refresh to load it again.")
        }
        let result = hash.finalize().map { String(format: "%02x", $0) }.joined()
        if hashes.count >= 512 { hashes.removeAll(keepingCapacity: true) }
        hashes[stamp] = result
        return result
    }
}
