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
    /// The concept is the scene's master picture, at most one. Frames belong to the shot,
    /// references guide a generation and sources (such as a .blend) produce it.
    public enum Role: String, Codable, Hashable, Sendable, CaseIterable { case concept, frame, reference, source }

    public let id: String
    public let path: String
    public let label: String
    public let sha256: String?
    public var role: Role?

    public init(id: String = UUID().uuidString, path: String, label: String = "", sha256: String? = nil, role: Role? = nil) {
        self.id = id
        self.path = path
        self.label = label
        self.sha256 = sha256
        self.role = role
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? path
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        sha256 = try c.decodeIfPresent(String.self, forKey: .sha256)
        role = try c.decodeIfPresent(String.self, forKey: .role).flatMap(Role.init)
    }

    /// Links made before roles existed fall where their file type suggests.
    public var kind: Role { role ?? (MediaKind.detect(path) == nil ? .source : .reference) }
    public var name: String { label.isEmpty ? (path as NSString).lastPathComponent : label }
    public var playable: MediaTake? {
        MediaKind.detect(path) == nil ? nil : MediaTake(id: id, path: path, label: label, sha256: sha256)
    }
}

/// How to produce a scene's clip. The approval to spend is never stored here: agents can
/// edit this file, so Shepherdr keeps approvals on this Mac, tied to these exact values.
public struct MediaGeneration: Codable, Hashable, Sendable {
    public static let blender = "Blender"
    /// Free form: the prompt describes an edit that the agent makes with its own tools, such as
    /// putting two clips together with a chroma key.
    public static let agent = "Agent"
    public var provider: String
    public var model: String?
    public var prompt: String?
    /// The agent's price for one run, with its unit, such as "35 credits".
    public var estimate: String?
    /// What else the model lets you choose, such as resolution, by the ID the agent reported.
    public var options: [String: String]?
    /// What the run starts from: the clip or picture it changes, and the voice its lips follow.
    public var base: MediaInput?
    public var voice: MediaInput?
    public var sent: String?
    public var done: String?
    public var problem: String?
    /// One per run that was sent. The scenes of a divided one share it, and with it a single charge.
    public var process: String?
    /// Where this scene starts in the clip of its run, when it was divided meanwhile.
    public var offset: MediaTime?

    public init(provider: String, model: String? = nil, prompt: String? = nil, estimate: String? = nil,
                options: [String: String]? = nil) {
        self.options = options
        self.provider = provider
        self.model = model
        self.prompt = prompt
        self.estimate = estimate
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provider = try c.decode(String.self, forKey: .provider)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        prompt = try c.decodeIfPresent(String.self, forKey: .prompt)
        estimate = try c.decodeIfPresent(String.self, forKey: .estimate)
        options = try c.decodeIfPresent([String: LooseText].self, forKey: .options)?.mapValues(\.text)
        base = try c.decodeIfPresent(MediaInput.self, forKey: .base)
        voice = try c.decodeIfPresent(MediaInput.self, forKey: .voice)
        sent = try c.decodeIfPresent(String.self, forKey: .sent)
        done = try c.decodeIfPresent(String.self, forKey: .done)
        problem = try c.decodeIfPresent(String.self, forKey: .problem)
        process = try c.decodeIfPresent(String.self, forKey: .process)
        offset = try c.decodeIfPresent(MediaTime.self, forKey: .offset)
    }

    /// A new attempt, with its own ID and for this scene alone.
    public mutating func markSent() {
        sent = Date().ISO8601Format()
        done = nil
        problem = nil
        process = UUID().uuidString
        offset = nil
    }

    public var isAgent: Bool { provider == Self.agent }
    /// Made on this Mac, so there is no price to approve.
    public var isLocal: Bool { provider == Self.blender || isAgent }
    /// Only the prompt says what an agent’s edit is.
    public var lacksBrief: Bool { isAgent && prompt?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false }
    public var isRunning: Bool { sent != nil && done == nil && problem == nil }
    /// Nobody ran it yet: it's there for the director to approve.
    public var isProposal: Bool { sent == nil && done == nil && problem == nil }
}

/// A file that goes into a run, from the point where it starts being used.
public struct MediaInput: Codable, Hashable, Sendable {
    public let path: String
    public let sha256: String?
    public let inPoint: MediaTime?

    public init(path: String, sha256: String? = nil, inPoint: MediaTime? = nil) {
        self.path = path
        self.sha256 = sha256
        self.inPoint = inPoint
    }

    public var name: String { (path as NSString).lastPathComponent }
    var isValid: Bool {
        MediaFiles.isRelative(path) && MediaKind.detect(path) != nil && sha256?.isDigest != false && inPoint?.isValid != false
    }
}

/// A clip that a run produced, and how. It stays when another clip replaces it in the cut.
public struct MediaGenerated: Codable, Hashable, Sendable, Identifiable {
    public let id: String
    public let path: String
    public let generation: MediaGeneration
    /// The run was asked for lip sync.
    public let lipSync: Bool?
    /// The lips of this very clip follow the voice, as reported by whoever made it. Asking for
    /// lip sync doesn't mean this clip has it.
    public let lipSyncApplied: Bool?

    public init(id: String = UUID().uuidString, path: String, generation: MediaGeneration, lipSync: Bool? = nil, lipSyncApplied: Bool? = nil) {
        self.lipSyncApplied = lipSyncApplied
        self.id = id
        self.path = path
        self.generation = generation
        self.lipSync = lipSync
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? path
        generation = try c.decode(MediaGeneration.self, forKey: .generation)
        lipSyncApplied = try c.decodeIfPresent(Bool.self, forKey: .lipSyncApplied)
        lipSync = try c.decodeIfPresent(Bool.self, forKey: .lipSync)
    }
}

/// Agents write 24 or true as often as "24" or "on".
private struct LooseText: Decodable {
    let text: String
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let value = try? c.decode(Bool.self) { text = value ? "on" : "off" }
        else if let value = try? c.decode(Int.self) { text = String(value) }
        else if let value = try? c.decode(Double.self) { text = String(value) }
        else { text = try c.decode(String.self) }
    }
}

/// The director asked the agent to get a scene ready to generate: its prompt, pictures, model
/// and price. It never covers the run itself, which still needs an approval.
public struct MediaPreparation: Codable, Hashable, Sendable {
    public var sent: String?
    public var done: String?
    public var message: String?
    public var problem: String?

    public init(sent: String? = nil) { self.sent = sent }
    public var isRunning: Bool { sent != nil && done == nil && problem == nil }
}

/// What the agent reports it can use, in storyboard/providers.json. Only the agent knows
/// which tools its session has.
public struct MediaProviders: Codable, Hashable, Sendable {
    public static let path = "storyboard/providers.json"
    /// Something the model lets you choose. Without a default, the provider decides.
    public struct Option: Codable, Hashable, Sendable, Identifiable {
        public let id: String
        public let name: String?
        public let values: [String]
        public let `default`: String?
        public init(id: String, name: String? = nil, values: [String], default: String? = nil) {
            self.id = id
            self.name = name
            self.values = values
            self.default = `default`
        }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            name = try c.decodeIfPresent(String.self, forKey: .name)
            values = try c.decode([LooseText].self, forKey: .values).map(\.text)
            `default` = try c.decodeIfPresent(LooseText.self, forKey: .default)?.text
        }
    }
    /// The price of one run with these choices. `lipSync` is on or off.
    public struct Price: Codable, Hashable, Sendable {
        public let options: [String: String]
        public let estimate: String
        public init(_ options: [String: String], _ estimate: String) {
            self.options = options
            self.estimate = estimate
        }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            options = try c.decode([String: LooseText].self, forKey: .options).mapValues(\.text)
            estimate = try c.decode(LooseText.self, forKey: .estimate).text
        }
    }
    public struct Model: Codable, Hashable, Sendable, Identifiable {
        public static let lipSyncKey = "lipSync"
        public let id: String
        public let name: String?
        /// One run with the defaults and no lip sync.
        public let estimate: String?
        /// None when the agent couldn't tell.
        public let lipSync: Bool?
        public let options: [Option]?
        public let prices: [Price]?
        public init(id: String, name: String? = nil, estimate: String? = nil, lipSync: Bool? = nil, options: [Option]? = nil, prices: [Price]? = nil) {
            self.id = id
            self.name = name
            self.estimate = estimate
            self.lipSync = lipSync
            self.options = options
            self.prices = prices
        }

        /// The choices this model also has, to carry over from another one.
        public func keeping(_ chosen: [String: String]?) -> [String: String]? {
            let kept = (chosen ?? [:]).filter { key, value in options?.contains { $0.id == key && $0.values.contains(value) } == true }
            return kept.isEmpty ? nil : kept
        }

        /// None rather than a guess: a price for other choices would mislead an approval.
        public func estimate(_ chosen: [String: String]?, lipSync wantsLipSync: Bool) -> String? {
            let known = options ?? [], chosen = chosen ?? [:]
            guard chosen.allSatisfy({ key, value in known.contains { $0.id == key && $0.values.contains(value) } }),
                  !wantsLipSync || lipSync != false else { return nil }
            var terms = Dictionary(known.compactMap { item in item.default.map { (item.id, $0) } }, uniquingKeysWith: { first, _ in first })
            terms.merge(chosen) { $1 }
            terms[Self.lipSyncKey] = wantsLipSync ? "on" : "off"
            let matches = (prices ?? []).filter { price in
                price.options.allSatisfy { terms[$0.key] == $0.value } && (!wantsLipSync || price.options[Self.lipSyncKey] != nil)
            }
            if let detail = matches.map(\.options.count).max() {
                let best = Set(matches.filter { $0.options.count == detail }.map(\.estimate))
                return best.count == 1 ? best.first : nil
            }
            let isDefault = chosen.allSatisfy { key, value in known.contains { $0.id == key && $0.default == value } }
            return isDefault && !wantsLipSync ? estimate : nil
        }
    }
    public struct Provider: Codable, Hashable, Sendable, Identifiable {
        public var id: String { name }
        public let name: String
        public let models: [Model]?
        public init(name: String, models: [Model]? = nil) {
            self.name = name
            self.models = models
        }
    }
    public let updated: String?
    public let providers: [Provider]
    public init(updated: String? = nil, providers: [Provider]) {
        self.updated = updated
        self.providers = providers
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
    public var concept: MediaReference? { assets?.first { $0.role == .concept } }
    public func assets(_ kind: MediaReference.Role) -> [MediaReference] { (assets ?? []).filter { $0.kind == kind } }

    /// What this scene shows in the cut. Without a take or a card, its concept picture.
    public var picture: MediaTake? {
        if let selected { return selected }
        guard card == nil, let concept = concept?.playable, MediaKind.detect(concept.path) == .image else { return nil }
        return concept
    }

    /// The cut already has a clip here. From then on changes go through reviews, and the agent
    /// decides whether they need another generation.
    public var hasClip: Bool {
        guard let selected else { return false }
        return MediaKind.detect(selected.path) == .video || generations?.contains { $0.path == selected.path } == true
    }

    /// A scene has one concept. A new one keeps the old as a reference.
    public mutating func assign(_ role: MediaReference.Role, to id: String) {
        guard var list = assets, let index = list.firstIndex(where: { $0.id == id }) else { return }
        if role == .concept { for i in list.indices where list[i].role == .concept { list[i].role = .reference } }
        list[index].role = role
        assets = list
    }

    /// The approval covers these exact values. Any later edit asks the director again.
    public var generationFingerprint: String? {
        guard let generation else { return nil }
        struct Terms: Encodable { let scene, provider: String; let model, prompt, estimate: String?; let duration: MediaTime; let inputs: [String]
            let lipSync: Bool?; let options: [String: String]?; let base, voice: MediaInput? }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let terms = Terms(scene: id, provider: generation.provider, model: generation.model, prompt: generation.prompt,
                          estimate: generation.estimate, duration: duration, inputs: (assets ?? []).map { "\($0.kind.rawValue) \($0.path)" },
                          lipSync: lipSync == true ? true : nil, options: generation.options?.isEmpty == false ? generation.options : nil,
                          base: generation.base, voice: generation.voice)
        return (try? encoder.encode(terms)).map(MediaFiles.hash)
    }

    /// Finished runs made before clips had a record live only in `generation`. Write the record
    /// before another run takes that place, so it's never lost how the clip was made.
    public mutating func keepFinishedRun() {
        guard let run = generation, let sent = run.sent, run.done != nil else { return }
        let clips = generations ?? []
        guard !clips.contains(where: { $0.generation.sent == sent }) else { return }
        let known = Set(clips.map(\.path)), free = takes.filter { !known.contains($0.path) }
        let named = free.last { !$0.label.isEmpty && ($0.label == run.model || $0.label == run.provider) }
        guard let take = named ?? free.first(where: { $0.id == selectedID }) else { return }
        generations = [MediaGenerated(path: take.path, generation: run, lipSync: lipSync)] + clips
    }

    /// The record of the clip in the cut.
    public var generatedSelection: MediaGenerated? { selected.flatMap { take in generations?.first { $0.path == take.path } } }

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
        var parent = result.shots[index]
        // Still one run and one charge: every part waits for the same clip.
        if parent.generation?.isRunning == true, parent.generation?.process == nil { parent.generation?.process = UUID().uuidString }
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
            part.preparation = nil
            part.duration = MediaTime(stop.cmTime - start)
            if start > .zero { part.effects?.removeAll { $0 == .fadeIn } }
            if stop.cmTime < parent.duration.cmTime {
                part.effects?.removeAll { $0 == .fadeOut }
                part.advance = .auto
            }
            for i in part.takes.indices where MediaKind.detect(part.takes[i].path) != .image {
                part.takes[i].inPoint = MediaTime(part.takes[i].inPoint.cmTime + start)
            }
            if part.generation?.isRunning == true {
                let offset = part.generation?.offset?.cmTime ?? .zero
                part.generation?.offset = MediaTime(offset + start)
            } else if !children.isEmpty, part.generation?.sent == nil {
                // Approving a copy of the same proposal would pay for it twice.
                part.generation = nil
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
