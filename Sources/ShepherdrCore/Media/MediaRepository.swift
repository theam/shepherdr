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
        /// The exact bytes, the common ancestor of the next merge.
        public let document: Data
    }

    /// The agent's list of generation tools. Absent or invalid means unknown, never an error.
    public func providers() -> MediaProviders? {
        guard let url = MediaFiles.resolve(MediaProviders.path, in: root), let data = try? readFile(url, limit: 1024 * 1024) else { return nil }
        return try? JSONDecoder().decode(MediaProviders.self, from: data)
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
        return Snapshot(project: project, revision: MediaFiles.hash(data), stamp: stamp, document: data)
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
        return try commit(project, frame: frame) { old in
            guard old.map(MediaFiles.hash) == revision else {
                throw MediaProblem("The project changed on disk. Save a copy of your edits or reload before saving.")
            }
            let data = try Self.encoded(project, preserving: old)
            return (data, MediaFiles.hash(data))
        }
    }

    public struct Sync: Sendable {
        public let project: MediaProject
        public let revision: String
        public let stamp: MediaFiles.Stamp?
        public let document: Data
        /// Someone else's version found on disk, before any merge.
        public let outside: Data?
        /// The director's version, when both sides couldn't be combined into a valid storyboard.
        public let setAside: Data?
    }

    /// Bring the disk and the editor together. The base is the last document both shared.
    /// Without `writing` the disk stays untouched and only its changes come in.
    public func synchronize(_ local: MediaProject, base: Data, writing: Bool, frame: Data? = nil) throws -> Sync {
        try local.validate()
        let missing = MediaProblem("storyboard.json is missing. Your copy stays on screen.")
        let result: Combined
        if writing {
            result = try commit(local, frame: frame) { disk in
                guard let disk else { throw missing }
                let combined = try Self.combine(local, base: base, disk: disk)
                return (combined.document, combined)
            }
        } else {
            guard let disk = try document() else { throw missing }
            var combined = try Self.combine(local, base: base, disk: disk)
            combined.document = disk
            result = combined
        }
        // Another writer can publish right after this read or write. Only a stamp of this
        // very document counts as seen; without one, the next check brings the newer file in.
        let stamp = MediaFiles.Stamp(root.appendingPathComponent(Self.path))
        let current = (try? document()) == result.document
        return Sync(project: result.project, revision: MediaFiles.hash(result.document), stamp: current ? stamp : nil,
                    document: result.document, outside: result.outside, setAside: result.setAside)
    }

    /// Put edits made during a write on top of its result.
    public static func rebase(_ local: MediaProject, from base: MediaProject, onto result: MediaProject) -> MediaProject {
        func json(_ project: MediaProject) throws -> Any { try JSONSerialization.jsonObject(with: encoded(project, preserving: nil)) }
        guard let merged = try? MediaMerge.merge(base: json(base), ours: json(local), theirs: json(result)),
              let data = try? JSONSerialization.data(withJSONObject: merged),
              let project = try? JSONDecoder().decode(MediaProject.self, from: data), (try? project.validate()) != nil else { return local }
        return project
    }

    /// Only for the moment of a delivery: a batch nobody received must not stay in the project.
    public func publish(_ packet: MediaBatch.Packet) throws {
        try inBatches { try MediaFiles.write(packet.document, as: "\(packet.code).json", in: $0, exclusive: false) }
    }

    public func withdraw(_ packet: MediaBatch.Packet) {
        try? inBatches { _ = unlinkat($0, "\(packet.code).json", 0) }
    }

    private func inBatches(_ body: (Int32) throws -> Void) throws {
        var folder = open(root.path, O_DIRECTORY | O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard folder >= 0 else { throw MediaProblem("The project folder is unavailable.") }
        defer { close(folder) }
        for name in MediaBatch.folder.split(separator: "/") {
            let next = try directory(String(name), in: folder)
            close(folder)
            folder = next
        }
        try body(folder)
    }

    /// The director chose the version on screen over a missing or invalid file.
    public func overwrite(_ project: MediaProject) throws -> String {
        try project.validate()
        return try commit(project, frame: nil) { _ in
            let data = try Self.encoded(project, preserving: nil)
            return (data, MediaFiles.hash(data))
        }
    }

    private struct Combined: Sendable {
        var project: MediaProject
        var document: Data
        var outside: Data?
        var setAside: Data?
    }

    private static func combine(_ local: MediaProject, base: Data, disk: Data) throws -> Combined {
        let mine = try encoded(local, preserving: base)
        guard disk != base else {
            // Without an edit, leave the file as its author formatted it.
            let old = try encoded(JSONDecoder().decode(MediaProject.self, from: base), preserving: base)
            return Combined(project: local, document: mine == old ? disk : mine)
        }
        let theirs: MediaProject
        do {
            theirs = try JSONDecoder().decode(MediaProject.self, from: disk)
            try theirs.validate()
        } catch {
            throw MediaProblem("storyboard.json has an error, so the last valid version stays on screen. \(reason(error))")
        }
        guard theirs.id == local.id else { throw MediaProblem("storyboard.json now holds another project. Reload to open it.") }
        let old = try JSONDecoder().decode(MediaProject.self, from: base)
        // Encode the three the same way, so an omitted default never counts as an edit.
        let shared = try JSONSerialization.jsonObject(with: encoded(old, preserving: base))
        let other = try JSONSerialization.jsonObject(with: encoded(theirs, preserving: disk))
        let merged = MediaMerge.merge(base: shared, ours: try JSONSerialization.jsonObject(with: mine), theirs: other)
        if MediaMerge.same(merged, other) { return Combined(project: theirs, document: disk, outside: disk) }
        if let merged {
            let data = try JSONSerialization.data(withJSONObject: merged, options: format)
            if let result = try? JSONDecoder().decode(MediaProject.self, from: data), (try? result.validate()) != nil {
                return Combined(project: result, document: data, outside: disk)
            }
        }
        return Combined(project: theirs, document: disk, outside: disk, setAside: mine)
    }

    private static func reason(_ error: Error) -> String {
        guard let error = error as? DecodingError else { return error.localizedDescription }
        func at(_ context: DecodingError.Context, _ key: CodingKey? = nil) -> String {
            (context.codingPath + (key.map { [$0] } ?? [])).map { $0.intValue.map(String.init) ?? $0.stringValue }.joined(separator: ".")
        }
        return switch error {
        case .keyNotFound(let key, let context): "Missing \(at(context, key))."
        case .typeMismatch(_, let context), .valueNotFound(_, let context): "Check \(at(context))."
        case .dataCorrupted(let context): context.codingPath.isEmpty ? "It isn’t valid JSON." : "Check \(at(context))."
        @unknown default: error.localizedDescription
        }
    }

    private func commit<T>(_ project: MediaProject, frame: Data?, _ content: (Data?) throws -> (Data, T)) throws -> T {
        let base = open(root.path, O_DIRECTORY | O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard base >= 0 else { throw MediaProblem("The project folder is unavailable.") }
        defer { close(base) }
        // The shepherdr command holds this lock for a moment on each write.
        var attempts = 0
        while flock(base, LOCK_EX | LOCK_NB) != 0 {
            attempts += 1
            guard errno == EWOULDBLOCK || errno == EINTR, attempts < 50 else {
                throw MediaProblem("Another writer is saving this project. Try again.")
            }
            usleep(20_000)
        }
        // A concurrent process launch can briefly retain the open file description.
        // Release ownership here instead of waiting for its last descriptor to close.
        defer { _ = flock(base, LOCK_UN) }
        let old = try document()
        let (updated, result) = try content(old)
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
        guard updated != old else { return result }
        // Check a second time after encoding. Other Shepherdr writers obey the directory lock.
        try MediaFiles.write(updated, as: Self.path, in: base, exclusive: old == nil) {
            guard try document() == old else { throw MediaProblem("The project changed on disk while saving. Try again.") }
        }
        return result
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
    private static let format: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]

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
        return try JSONSerialization.data(withJSONObject: merged, options: format)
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
