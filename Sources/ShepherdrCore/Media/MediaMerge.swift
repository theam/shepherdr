import Foundation

/// The director and an agent edit the same storyboard. Combine both sets of changes by ID
/// against the last document they shared. When both changed one value, the director's stays,
/// and the history keeps the other version.
enum MediaMerge {
    typealias Object = [String: Any]

    static func same(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil): true
        case let (a?, b?): (a as AnyObject).isEqual(b)
        default: false
        }
    }

    /// nil is an absent value, so a removal on one side is a change like any other.
    static func merge(base: Any?, ours: Any?, theirs: Any?) -> Any? {
        if same(ours, theirs) || same(theirs, base) { return ours }
        if same(ours, base) { return theirs }
        if let ours = ours as? Object, let theirs = theirs as? Object {
            // Half of one time and half of another would be a time nobody chose.
            guard ours["timescale"] == nil, ours["imageWidth"] == nil, same(ours["id"], theirs["id"]) else { return ours }
            let base = base as? Object ?? [:]
            var result = Object()
            for key in Set(ours.keys).union(theirs.keys) {
                result[key] = merge(base: base[key], ours: ours[key], theirs: theirs[key])
            }
            return result
        }
        if let ours = ours as? [Object], let theirs = theirs as? [Object] {
            return merge(base: base as? [Object] ?? [], ours: ours, theirs: theirs)
        }
        return ours
    }

    private static func merge(base: [Object], ours: [Object], theirs: [Object]) -> [Object] {
        func index(_ items: [Object]) -> [String: Object]? {
            let pairs = items.compactMap { item in (item["id"] as? String).map { ($0, item) } }
            guard pairs.count == items.count, Set(pairs.map(\.0)).count == pairs.count else { return nil }
            return Dictionary(uniqueKeysWithValues: pairs)
        }
        guard let old = index(base), let mine = index(ours), let other = index(theirs) else {
            // A log without IDs, such as replies. Two appends both stay.
            let count = base.count
            guard ours.count >= count, theirs.count >= count, same(Array(ours.prefix(count)), base),
                  same(Array(theirs.prefix(count)), base) else { return ours }
            return ours + theirs.dropFirst(count)
        }
        func ids(_ items: [Object]) -> [String] { items.compactMap { $0["id"] as? String } }
        let mineIDs = ids(ours), otherIDs = ids(theirs)
        let moved = mineIDs.filter { old[$0] != nil } != ids(base).filter { mine[$0] != nil }
        let first = moved ? mineIDs : otherIDs, second = moved ? otherIDs : mineIDs
        var order = first
        for (position, id) in second.enumerated() where !order.contains(id) {
            let before = second[..<position].last { order.contains($0) }
            order.insert(id, at: before.flatMap { order.firstIndex(of: $0) }.map { $0 + 1 } ?? 0)
        }
        return order.compactMap { id in
            // Removed on one side and edited on the other: keep the edit.
            if let was = old[id] {
                if mine[id] == nil, same(other[id], was) { return nil }
                if other[id] == nil, same(mine[id], was) { return nil }
                if mine[id] == nil || other[id] == nil { return mine[id] ?? other[id] }
            }
            return merge(base: old[id], ours: mine[id] ?? other[id], theirs: other[id] ?? mine[id]) as? Object
        }
    }
}

/// Every version of a storyboard this Mac has seen, whoever wrote it. It lives outside the
/// production folder, so an agent that rewrites the storyboard can't rewrite its history.
public actor MediaHistory {
    public enum Author: String, Sendable { case director = "you", outside }

    public struct Entry: Identifiable, Hashable, Sendable {
        public let id: String
        public let date: Date
        public let author: Author
        let sha: String
    }

    public static let limit = 200
    /// Consecutive edits by the director share one entry for this long.
    static let window: TimeInterval = 120
    private let folder: URL

    public init(folder: URL) { self.folder = folder }

    public static func folder(in base: URL, root: URL, project: String) -> URL {
        base.appendingPathComponent(MediaFiles.hash(Data((root.path + "\0" + project).utf8)), isDirectory: true)
    }

    /// Newest first.
    public func entries() -> [Entry] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.compactMap { name -> Entry? in
            guard name.hasSuffix(".json") else { return nil }
            let parts = name.dropLast(5).split(separator: "_")
            guard parts.count == 3, let time = Int64(parts[0]), let author = Author(rawValue: String(parts[1])) else { return nil }
            return Entry(id: name, date: Date(timeIntervalSince1970: Double(time) / 1000), author: author, sha: String(parts[2]))
        }.sorted { $0.id > $1.id }
    }

    public func load(_ entry: Entry) throws -> MediaProject {
        guard entries().contains(entry) else { throw MediaProblem("This version is no longer available.") }
        let project = try JSONDecoder().decode(MediaProject.self, from: Data(contentsOf: folder.appendingPathComponent(entry.id)))
        try project.validate()
        return project
    }

    /// Bytes that aren't a storyboard can't be a version, but they may hold someone's work.
    public func setAside(_ document: Data) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try document.write(to: folder.appendingPathComponent("invalid-\(MediaFiles.hash(document).prefix(12)).json"), options: .atomic)
    }

    public func record(_ document: Data, by author: Author, at date: Date = Date()) throws {
        let saved = entries(), sha = MediaFiles.hash(document)
        guard saved.first?.sha != sha else { return }
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var time = Int64(date.timeIntervalSince1970 * 1000), replaced: Entry?
        if let last = saved.first {
            let start = Int64(last.date.timeIntervalSince1970 * 1000)
            // Never fold the first entry of a history into a later edit: it is the original.
            if author == .director, last.author == .director, saved.count > 1, (0..<Self.window).contains(date.timeIntervalSince(last.date)) {
                time = start
                replaced = last
            } else { time = max(time, start + 1) }
        }
        let name = String(format: "%015lld_%@_%@.json", time, author.rawValue, sha)
        try document.write(to: folder.appendingPathComponent(name), options: .atomic)
        if let replaced { try? files.removeItem(at: folder.appendingPathComponent(replaced.id)) }
        for old in entries().dropFirst(Self.limit) { try? files.removeItem(at: folder.appendingPathComponent(old.id)) }
    }
}

/// What differs between two versions of a storyboard, for people to read.
public struct MediaDifference: Sendable, Equatable {
    public struct Change: Sendable, Equatable, Identifiable {
        public var id: String { (after ?? before)?.id ?? "" }
        public let before: MediaShot?
        public let after: MediaShot?
    }
    public let scenes: [Change]
    public let reordered: Bool
    public let other: [String]
    public var isEmpty: Bool { scenes.isEmpty && !reordered && other.isEmpty }

    public init(from old: MediaProject, to new: MediaProject) {
        let before = Dictionary(old.shots.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let after = Dictionary(new.shots.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func content(_ shot: MediaShot) -> MediaShot { var copy = shot; copy.versions = nil; return copy }
        scenes = new.shots.compactMap { shot in
            guard let was = before[shot.id] else { return Change(before: nil, after: shot) }
            return content(was) == content(shot) ? nil : Change(before: was, after: shot)
        } + old.shots.filter { after[$0.id] == nil }.map { Change(before: $0, after: nil) }
        reordered = old.shots.map(\.id).filter { after[$0] != nil } != new.shots.map(\.id).filter { before[$0] != nil }
        var other = [String]()
        if old.soundtrack != new.soundtrack { other.append("soundtrack") }
        if old.lyrics != new.lyrics { other.append("captions") }
        if old.graphics != new.graphics { other.append("graphics") }
        if old.settings != new.settings { other.append("settings") }
        if old.reviews != new.reviews { other.append("reviews") }
        self.other = other
    }
}
