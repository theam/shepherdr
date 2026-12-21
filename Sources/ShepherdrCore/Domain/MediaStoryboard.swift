import CoreMedia
import Foundation

/// Validate just the root document. Missing media or offline LFS objects do not hide a storyboard.
public actor StoryboardDiscovery {
    private struct Entry {
        let stamp: MediaFiles.Stamp
        let valid: Bool
    }
    private var cache = [URL: Entry]()
    public init() {}

    public func find(in directories: Set<String>) async -> Set<String> {
        var found = Set<String>(), seen = Set<URL>()
        for directory in directories where directory.hasPrefix("/") {
            if Task.isCancelled { break }
            let root = MediaFiles.canonicalRoot(URL(fileURLWithPath: directory, isDirectory: true))
            guard let url = MediaFiles.resolve(MediaRepository.path, in: root),
                  let stamp = MediaFiles.Stamp(url) else { continue }
            seen.insert(root)
            if cache[root]?.stamp != stamp {
                let valid = (try? await MediaRepository(root: root).read()) != nil
                cache[root] = Entry(stamp: stamp, valid: valid)
            }
            if cache[root]?.valid == true { found.insert(directory) }
        }
        cache = cache.filter { seen.contains($0.key) }
        return found
    }
}

/// A scene may depend on non-playable resources (a brief, rig, Blender scene, script…).
/// A link never grants permission to run it.
public struct MediaReference: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let path: String
    public let label: String
    public let sha256: String?

    public init(id: String = UUID().uuidString, path: String, label: String = "", sha256: String? = nil) {
        self.id = id
        self.path = path
        self.label = label
        self.sha256 = sha256
    }

    public var name: String { label.isEmpty ? (path as NSString).lastPathComponent : label }
    public var playable: MediaTake? {
        MediaKind.detect(path) == nil ? nil : MediaTake(id: id, path: path, label: label, sha256: sha256)
    }
}

/// A previous edit, distinct from an alternative take. The duration belongs to the scene
/// and the source in point belongs to the take. Keep both even if a take is later retrimmed.
public struct MediaSceneVersion: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let created: String
    public let shotID: String
    public let number: String
    public let title: String
    public let duration: MediaTime
    public let take: MediaTake?
    public let effects: [MediaEffect]?
    public let clipAudio: MediaClipAudio?
    public let advance: MediaAdvance?
    public let card: String?

    public init(_ scene: MediaShot) {
        id = UUID().uuidString
        created = Date().ISO8601Format()
        shotID = scene.id
        number = scene.code
        title = scene.title
        duration = scene.duration
        take = scene.selected
        effects = scene.effects
        clipAudio = scene.clipAudio
        advance = scene.advance
        card = scene.card
    }
}

extension MediaShot {
    public func owns(_ review: MediaReview) -> Bool {
        guard let target = review.shotID else { return false }
        return target == id || ancestors?.contains(target) == true
    }

    /// Keep a durable, newest-first cut history. A new alternative, a label edit or
    /// pinning the currently selected path alone is not a new edit.
    public mutating func recordEdit(from previous: Self) {
        let old = previous.selected, new = selected
        guard id == previous.id,
              previous.duration.cmTime != duration.cmTime || old?.id != new?.id || old?.path != new?.path ||
                (previous.effects ?? []) != (effects ?? []) || (previous.clipAudio ?? .auto) != (clipAudio ?? .auto) ||
                previous.card != card || (previous.advance ?? .manual) != (advance ?? .manual) || old?.inPoint.cmTime != new?.inPoint.cmTime ||
                (old?.sha256 != nil && old?.sha256 != new?.sha256) else { return }
        versions = [MediaSceneVersion(previous)] + (previous.versions ?? [])
    }
}

extension MediaProject {
    /// Old projects used either a production code or a UUID as the ID. Keep the ID intact.
    /// Decimal arithmetic on the suffix is deliberately separate from the stored string.
    public mutating func assignSceneNumbers() {
        var used = Set(shots.filter { $0.number != nil || UUID(uuidString: $0.id) == nil }.map { $0.code.lowercased() })
        var next = 1
        for index in shots.indices where shots[index].number == nil {
            if UUID(uuidString: shots[index].id) == nil {
                shots[index].number = shots[index].id
                continue
            }
            while used.contains(Self.number(next)) { next += 1 }
            shots[index].number = Self.number(next)
            used.insert(Self.number(next))
            next += 1
        }
    }

    private static func number(_ value: Int) -> String { value < 10 ? "s0\(value)" : "s\(value)" }

    public var nextSceneNumber: String {
        let codes = Set(shots.map { $0.code.lowercased() })
        let last = codes.compactMap { code -> Int? in
            guard code.first == "s" else { return nil }
            return Int(code.dropFirst().prefix(while: { $0.isASCII && $0.isNumber }))
        }.max() ?? 0
        var next = last == Int.max ? 1 : last + 1
        while codes.contains(Self.number(next)) { next += 1 }
        return Self.number(next)
    }

    /// One-based base 26: a … z, aa … az, ba …
    private static func suffix(_ index: Int) -> String {
        var result = "", n = index
        repeat {
            n -= 1
            result = String(UnicodeScalar(97 + n % 26)!) + result
            n /= 26
        } while n > 0
        return result
    }

    /// Preview and apply the same family-wide labels without constructing children
    /// on each keystroke. Repeated splits reletter siblings but never touch other scenes.
    public func splitNumbers(for id: String, into count: Int) -> [String] {
        guard let plan = division(id, count) else { return [] }
        return Array(plan.labels[plan.first..<(plan.first + count)])
    }

    private func division(_ id: String, _ count: Int) -> (first: Int, labels: [String])? {
        guard (2...999).contains(count), let index = shots.firstIndex(where: { $0.id == id }) else { return nil }
        let parent = shots[index]
        let origin = parent.ancestors?.first ?? parent.id
        let base = parent.splitBase ?? parent.code.lowercased()
        var taken = Set<String>(), before = 0, total = count
        for (i, shot) in shots.enumerated() where i != index {
            if shot.ancestors?.first == origin {
                total += 1
                if i < index { before += 1 }
            } else {
                taken.insert(shot.code.lowercased())
            }
        }
        var n = 1, labels: [String] = []
        while labels.count < total {
            let code = base + Self.suffix(n)
            if taken.insert(code.lowercased()).inserted { labels.append(code) }
            n += 1
        }
        return (before, labels)
    }

    /// Use the same split operation for a playhead cut and for an N-way division.
    /// Boundaries are relative to the parent scene, strictly increasing and exclusive.
    public func splitting(_ id: String, into count: Int) throws -> Self {
        guard (2...999).contains(count), let shot = shots.first(where: { $0.id == id }) else {
            throw MediaProblem("Choose a scene and a division between 2 and 999.")
        }
        let cuts = (1..<count).map { part in
            MediaTime(CMTimeMultiplyByRatio(shot.duration.cmTime, multiplier: Int32(part), divisor: Int32(count)))
        }
        return try splitting(id, at: cuts)
    }

    public func splitting(_ id: String, at boundaries: [MediaTime]) throws -> Self {
        var result = self
        result.assignSceneNumbers()
        guard let index = result.shots.firstIndex(where: { $0.id == id }), !boundaries.isEmpty,
              let plan = result.division(id, boundaries.count + 1) else {
            throw MediaProblem("Choose a scene and a point inside it.")
        }
        let parent = result.shots[index]
        let base = parent.splitBase ?? parent.code.lowercased()
        let lineage = (parent.ancestors ?? []) + [parent.id]
        let history = [MediaSceneVersion(parent)] + (parent.versions ?? [])
        var children = [MediaShot]()
        var start = CMTime.zero
        for stop in boundaries + [parent.duration] {
            guard stop.isValid, stop.cmTime > start, stop.cmTime <= parent.duration.cmTime else {
                throw MediaProblem("Split points must be in order and inside the scene.")
            }
            var part = parent
            part.id = UUID().uuidString
            part.ancestors = lineage
            part.splitBase = base
            part.versions = history
            part.duration = MediaTime(stop.cmTime - start)
            if start > .zero { part.effects?.removeAll { $0 == .fadeIn } }
            if stop.cmTime < parent.duration.cmTime {
                part.effects?.removeAll { $0 == .fadeOut }
                part.advance = .auto
            }
            for i in part.takes.indices where MediaKind.detect(part.takes[i].path) != .image {
                part.takes[i].inPoint = MediaTime(part.takes[i].inPoint.cmTime + start)
            }
            children.append(part)
            start = stop.cmTime
        }
        result.shots.replaceSubrange(index...index, with: children)

        // Repeatedly splitting a part also yields s02a, s02b, s02c. Unrelated numbers
        // are never reassigned. Reviews stay on their original ID and source clock.
        let family = result.shots.indices.filter { result.shots[$0].ancestors?.first == lineage.first }
        for (i, code) in zip(family, plan.labels) { result.shots[i].number = code }
        try result.validate()
        return result
    }
}
