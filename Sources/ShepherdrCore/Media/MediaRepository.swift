import Darwin
import Foundation

/// A project is adopted only on explicit save. The board, selections and reviews share one
/// commit point. Agents may edit the file or leave separate proposals without taking this lock.
public actor MediaRepository {
    public static let path = "storyboard.json"
    private static let limit = 16 * 1024 * 1024
    public nonisolated let root: URL

    public init(root: URL) {
        self.root = MediaFiles.canonicalRoot(root)
    }

    public struct Snapshot: Sendable {
        public let project: MediaProject
        public let revision: String
        public let stamp: MediaFiles.Stamp
    }

    public func read() throws -> Snapshot? {
        guard let url = try MediaFiles.existingFile(Self.path, in: root) else { return nil }
        let stamp = MediaFiles.Stamp(url)
        let data = try readFile(url, limit: Self.limit)
        guard let stamp, stamp == MediaFiles.Stamp(url) else {
            throw MediaProblem("The project changed while opening. Try again.")
        }
        let project = try JSONDecoder().decode(MediaProject.self, from: data)
        try project.validate()
        return Snapshot(project: project, revision: MediaFiles.hash(data), stamp: stamp)
    }

    public func catalog() throws -> MediaCatalog {
        try MediaCatalog.scan(root: root)
    }

    public struct Inbox: Sendable {
        public var proposals: [MediaPresentation] = []
        public var problems: [String] = []
    }

    /// Reading a proposal cannot open the viewer, follow a path or change a selection.
    public func inbox(for project: MediaProject) -> Inbox {
        var result = Inbox()
        let folder = root.appendingPathComponent("storyboard/inbox", isDirectory: true)
        let descriptor = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard descriptor >= 0 else { return result }
        defer { close(descriptor) }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        var seen = Set(project.reviews.flatMap(\.replies).map(\.id))
        let files = names.filter { $0.hasSuffix(".json") && MediaFiles.isRelative($0) }.sorted()
        if files.count > 500 { result.problems.append("Showing only the first 500 requests in the Slopcore Mode inbox.") }
        for name in files.prefix(500) {
            do {
                let data = try readFile(folder.appendingPathComponent(name), limit: 64 * 1024)
                let proposal = try JSONDecoder().decode(MediaPresentation.self, from: data)
                try proposal.validate(project: project.id)
                if let id = proposal.reviewID, !project.reviews.contains(where: { $0.id == id }) {
                    throw MediaProblem("Unknown review.")
                }
                if let id = proposal.shotID, !project.shots.contains(where: { $0.id == id }) {
                    throw MediaProblem("Unknown shot.")
                }
                if seen.insert(proposal.id).inserted { result.proposals.append(proposal) }
            } catch {
                result.problems.append("\(name) — \(error.localizedDescription)")
            }
        }
        return result
    }

    private func readFile(_ url: URL, limit: Int) throws -> Data {
        let handle = try MediaFiles.reader(url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw MediaProblem("\(url.lastPathComponent) exceeds the size limit.") }
        return data
    }

    private func document() throws -> Data? {
        guard let url = try MediaFiles.existingFile(Self.path, in: root) else { return nil }
        return try readFile(url, limit: Self.limit)
    }

    /// Directory descriptors pin each ancestor for writes. In particular a repository can't
    /// turn a Save into a write to an unrelated folder with a pre-existing symlink.
    private func directory(_ name: String, in parent: Int32) throws -> Int32 {
        guard mkdirat(parent, name, 0o755) == 0 || errno == EEXIST else {
            throw MediaProblem("Can’t create \(name) in the project.")
        }
        let descriptor = openat(parent, name, O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw MediaProblem("Expected an ordinary folder at \(name).") }
        return descriptor
    }

    public func save(_ project: MediaProject, replacing revision: String?, frame: Data? = nil) throws -> String {
        try project.validate()
        let base = open(root.path, O_DIRECTORY | O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard base >= 0 else { throw MediaProblem("The project folder is unavailable.") }
        defer { close(base) }
        guard flock(base, LOCK_EX | LOCK_NB) == 0 else {
            throw MediaProblem("Another writer is saving this project. Try again.")
        }
        // A concurrent process launch can briefly retain the open file description.
        // Release ownership here instead of waiting for its last descriptor to close.
        defer { _ = flock(base, LOCK_UN) }
        let old = try document()
        let conflict = MediaProblem("The project changed on disk. Save a copy of your edits or reload before saving.")
        guard old.map(MediaFiles.hash) == revision else { throw conflict }
        let updated = try Self.encoded(project, preserving: old)
        guard updated.count <= Self.limit else { throw MediaProblem("The project document exceeds 16 MiB.") }

        if let frame {
            let hash = MediaFiles.hash(frame)
            guard project.reviews.contains(where: { $0.frameSHA256 == hash }) else {
                throw MediaProblem("The evidence does not match the saved review.")
            }
            let sidecars = try directory("storyboard", in: base)
            defer { close(sidecars) }
            let frames = try directory("frames", in: sidecars)
            defer { close(frames) }
            let name = "\(hash).png"
            if let data = try? readFile(root.appendingPathComponent("storyboard/frames/\(name)"), limit: frame.count) {
                guard data == frame else { throw MediaProblem("Conflicting frame evidence on disk.") }
            } else {
                try MediaFiles.write(frame, as: name, in: frames, exclusive: true)
            }
        }
        // Check a second time after encoding. Other Shepherdr writers obey the directory lock.
        try MediaFiles.write(updated, as: Self.path, in: base, exclusive: old == nil) {
            guard try document() == old else { throw conflict }
        }
        return MediaFiles.hash(updated)
    }

    /// Escape hatch when the document was edited concurrently. Never replace another file.
    public func recover(_ project: MediaProject, to url: URL) throws {
        guard url.isFileURL, url.pathExtension.lowercased() == "json" else {
            throw MediaProblem("Choose a new local JSON file.")
        }
        try project.validate()
        try Self.encoded(project, preserving: nil).write(to: url, options: .withoutOverwriting)
    }

    /// Keep extension fields from a newer writer, matching reordered shots and takes by ID.
    /// Comparing the original to its typed encoding distinguishes extras from removed optionals.
    static func encoded(_ project: MediaProject, preserving original: Data?) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        let next = try encoder.encode(project)
        guard let original else { return next }
        let old = try JSONDecoder().decode(MediaProject.self, from: original)
        guard old.id == project.id else { throw MediaProblem("The project identity changed on disk.") }
        let merged = merge(try JSONSerialization.jsonObject(with: original),
                           try JSONSerialization.jsonObject(with: encoder.encode(old)),
                           try JSONSerialization.jsonObject(with: next))
        return try JSONSerialization.data(withJSONObject: merged, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    private static func merge(_ raw: Any, _ known: Any, _ next: Any) -> Any {
        if let raw = raw as? [String: Any], let known = known as? [String: Any], var result = next as? [String: Any] {
            if let id = known["id"] as? String, id != result["id"] as? String { return next }
            for (key, value) in raw {
                if let before = known[key], let after = result[key] {
                    result[key] = merge(value, before, after)
                } else if known[key] == nil && result[key] == nil {
                    result[key] = value
                }
            }
            return result
        }
        if let raw = raw as? [[String: Any]], let known = known as? [[String: Any]], let next = next as? [[String: Any]] {
            let byID = Dictionary(known.enumerated().compactMap { i, item in (item["id"] as? String).map { ($0, i) } },
                                  uniquingKeysWith: { first, _ in first })
            return next.enumerated().map { index, item -> Any in
                let i = (item["id"] as? String).flatMap { byID[$0] } ?? index
                guard raw.indices.contains(i), known.indices.contains(i) else { return item }
                return merge(raw[i], known[i], item)
            }
        }
        return next
    }
}
