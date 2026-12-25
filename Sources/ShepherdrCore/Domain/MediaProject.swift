import CoreMedia
import Foundation

/// A local or edit clock. Keep the time base a decoder gave us, even at frame rates like 24000/1001.
/// Seconds are for the ruler, user input and importing documents that only supply seconds.
public struct MediaTime: Codable, Hashable, Sendable {
    public let value: Int64
    public let timescale: Int32

    public init(value: Int64, timescale: Int32) {
        self.value = value
        self.timescale = timescale
    }

    public init(_ time: CMTime) {
        self = time.isNumeric ? MediaTime(value: time.value, timescale: time.timescale) : .zero
    }

    public init(seconds: Double) {
        let micros = Int64(exactly: (seconds * 1_000_000).rounded()) ?? 0
        self.init(value: micros, timescale: 1_000_000)
    }

    /// Jump to mm:ss, decimal seconds, an exact tick fraction, or a zero-based audio sample.
    public init?(position text: String, sampleRate: Int32? = nil) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") {
            guard let rate = sampleRate, let value = Int64(text.dropFirst()) else { return nil }
            self.init(value: value, timescale: rate)
        } else if text.contains("/") {
            let parts = text.split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2, let value = Int64(parts[0]), let scale = Int32(parts[1]) else { return nil }
            self.init(value: value, timescale: scale)
        } else {
            let parts = text.replacingOccurrences(of: ",", with: ".").split(separator: ":", omittingEmptySubsequences: false)
            guard let last = parts.last, let seconds = Double(last), seconds.isFinite, (0...86_400).contains(seconds) else { return nil }
            if parts.count == 1 { self.init(seconds: seconds) }
            else {
                guard parts.count == 2, seconds < 60, let minutes = Int(parts[0]), (0...1440).contains(minutes) else { return nil }
                self.init(seconds: Double(minutes * 60) + seconds)
            }
        }
        guard isValid else { return nil }
    }

    public static let zero = MediaTime(value: 0, timescale: 1)
    public var cmTime: CMTime { CMTime(value: value, timescale: timescale) }
    public var seconds: Double { Double(value) / Double(timescale) }
    var isValid: Bool { timescale > 0 && value >= 0 && seconds <= 86_400 }
}

/// A candidate for one occurrence. Imports may have a path without a pin. Choosing a local
/// revision or reviewing it records its digest. The same bytes can appear with different trims.
public struct MediaTake: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var path: String
    public var label: String
    public var inPoint: MediaTime
    public var sha256: String?
    public var warning: String?

    public init(id: String = UUID().uuidString, path: String, label: String = "",
                inPoint: MediaTime = .zero, sha256: String? = nil, warning: String? = nil) {
        self.id = id
        self.path = path
        self.label = label
        self.inPoint = inPoint
        self.sha256 = sha256
        self.warning = warning
    }

    public var name: String { label.isEmpty ? (path as NSString).lastPathComponent : label }

    /// Agents edit this file by hand. A path is enough to describe a take.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? path
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        inPoint = try c.decodeIfPresent(MediaTime.self, forKey: .inPoint) ?? .zero
        sha256 = try c.decodeIfPresent(String.self, forKey: .sha256)
        warning = try c.decodeIfPresent(String.self, forKey: .warning)
    }
}

public struct MediaShot: Codable, Hashable, Sendable, Identifiable {
    /// Stable identity for assignments and reviews. The editable scene number is for the director.
    public var id: String
    public var number: String?
    public var assets: [MediaReference]?
    public var versions: [MediaSceneVersion]?
    public var ancestors: [String]?
    public var splitBase: String?
    public var title: String
    public var notes: String
    public var group: String?
    public var duration: MediaTime
    public var takes: [MediaTake]
    public var selectedID: String?
    public var effects: [MediaEffect]?
    public var clipAudio: MediaClipAudio?
    public var advance: MediaAdvance?
    /// Explicit audience copy for a still or a sound cue. Empty means intentional black.
    public var card: String?
    public var generation: MediaGeneration?
    public var preparation: MediaPreparation?
    /// Someone speaks on camera and their lips must follow the voice. It belongs to the scene,
    /// so it survives a change of model. None until someone decides.
    public var lipSync: Bool?
    /// Every clip a run produced for this scene, newest first, with the terms it was made with.
    public var generations: [MediaGenerated]?

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        number = try c.decodeIfPresent(String.self, forKey: .number)
        assets = try c.decodeIfPresent([MediaReference].self, forKey: .assets)
        versions = try c.decodeIfPresent([MediaSceneVersion].self, forKey: .versions)
        ancestors = try c.decodeIfPresent([String].self, forKey: .ancestors)
        splitBase = try c.decodeIfPresent(String.self, forKey: .splitBase)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? number ?? id
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        group = try c.decodeIfPresent(String.self, forKey: .group)
        duration = try c.decode(MediaTime.self, forKey: .duration)
        takes = try c.decodeIfPresent([MediaTake].self, forKey: .takes) ?? []
        selectedID = try c.decodeIfPresent(String.self, forKey: .selectedID)
        effects = try c.decodeIfPresent([MediaEffect].self, forKey: .effects)
        clipAudio = try c.decodeIfPresent(MediaClipAudio.self, forKey: .clipAudio)
        advance = try c.decodeIfPresent(MediaAdvance.self, forKey: .advance)
        card = try c.decodeIfPresent(String.self, forKey: .card)
        generation = try c.decodeIfPresent(MediaGeneration.self, forKey: .generation)
        preparation = try c.decodeIfPresent(MediaPreparation.self, forKey: .preparation)
        lipSync = try c.decodeIfPresent(Bool.self, forKey: .lipSync)
        generations = try c.decodeIfPresent([MediaGenerated].self, forKey: .generations)
    }

    public init(id: String = UUID().uuidString, number: String? = nil, title: String, notes: String = "", group: String? = nil,
                duration: MediaTime = MediaTime(seconds: 4), takes: [MediaTake] = [], selectedID: String? = nil,
                assets: [MediaReference]? = nil, effects: [MediaEffect]? = nil, clipAudio: MediaClipAudio? = nil,
                advance: MediaAdvance? = nil, card: String? = nil) {
        self.id = id
        self.number = number
        self.assets = assets
        self.effects = effects
        self.clipAudio = clipAudio
        self.advance = advance
        self.card = card
        self.title = title
        self.notes = notes
        self.group = group
        self.duration = duration
        self.takes = takes
        self.selectedID = selectedID
    }

    public var selected: MediaTake? { takes.first { $0.id == selectedID } }
    public var visibleCard: String? {
        guard let selected else { return card }
        return MediaKind.detect(selected.path) == .audio ? card : nil
    }
    public var code: String { number ?? id }
}

/// The board is the edit list. A cut has one picture lane and an optional continuous soundtrack.
/// Use half-open ranges so the frame on a boundary always belongs to the incoming shot.
public struct MediaTimeline: Sendable {
    public struct Span: Sendable, Identifiable {
        public var id: String { shot.id }
        public let shot: MediaShot
        public let start: MediaTime
        public let end: MediaTime

        public func sourceTime(at position: MediaTime) -> MediaTime? {
            guard let take = shot.picture, position.cmTime >= start.cmTime, position.cmTime < end.cmTime else { return nil }
            if MediaKind.detect(take.path) == .image { return .zero }
            return MediaTime(take.inPoint.cmTime + (position.cmTime - start.cmTime))
        }
    }

    public let spans: [Span]
    public let duration: MediaTime

    public init(_ shots: [MediaShot]) {
        var next = MediaTime.zero
        spans = shots.map { shot in
            let start = next
            next = MediaTime(start.cmTime + shot.duration.cmTime)
            return Span(shot: shot, start: start, end: next)
        }
        duration = next
    }

    public func span(at time: MediaTime) -> Span? {
        var low = 0, high = spans.count
        while low < high {
            let mid = low + (high - low) / 2
            if spans[mid].end.cmTime <= time.cmTime { low = mid + 1 } else { high = mid }
        }
        return low < spans.count && spans[low].start.cmTime <= time.cmTime ? spans[low] : nil
    }
}

public struct MediaProject: Codable, Equatable, Sendable {
    public let schema: String
    public let id: String
    public var shots: [MediaShot]
    public var soundtrack: MediaTake?
    public var reviews: [MediaReview]

    public var settings: MediaSettings
    public var lyrics: [MediaLyric]
    /// Movies with transparency over the cut.
    public var graphics: [MediaGraphic] = []

    enum CodingKeys: String, CodingKey {
        case schema, id, settings, shots = "scenes", soundtrack, lyrics, graphics, reviews
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schema = try c.decode(String.self, forKey: .schema)
        id = try c.decode(String.self, forKey: .id)
        settings = try c.decodeIfPresent(MediaSettings.self, forKey: .settings) ?? .init()
        shots = try c.decode([MediaShot].self, forKey: .shots)
        soundtrack = try c.decodeIfPresent(MediaTake.self, forKey: .soundtrack)
        lyrics = try c.decodeIfPresent([MediaLyric].self, forKey: .lyrics) ?? []
        graphics = try c.decodeIfPresent([MediaGraphic].self, forKey: .graphics) ?? []
        reviews = try c.decodeIfPresent([MediaReview].self, forKey: .reviews) ?? []
    }

    /// A film without graphics keeps the document it had.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(schema, forKey: .schema)
        try c.encode(id, forKey: .id)
        try c.encode(settings, forKey: .settings)
        try c.encode(shots, forKey: .shots)
        try c.encodeIfPresent(soundtrack, forKey: .soundtrack)
        try c.encode(lyrics, forKey: .lyrics)
        if !graphics.isEmpty { try c.encode(graphics, forKey: .graphics) }
        try c.encode(reviews, forKey: .reviews)
    }

    public init(shots: [MediaShot] = [], soundtrack: MediaTake? = nil, reviews: [MediaReview] = [],
                settings: MediaSettings = .init(), lyrics: [MediaLyric] = []) {
        self.settings = settings
        self.lyrics = lyrics
        schema = "shepherdr.storyboard/1"
        id = UUID().uuidString
        self.shots = shots
        self.soundtrack = soundtrack
        self.reviews = reviews
    }

    /// The inputs consumed by the draft player. Editing a note or adding an alternative does
    /// not invalidate playback. Unpinned paths can also change on disk, checked independently.
    public var cut: Cut {
        let lyrics = visibleLyrics, graphics = visibleGraphics
        return Cut(shots: shots.map {
            Cut.Item(id: $0.id, number: $0.code == $0.id ? nil : $0.code, duration: $0.duration,
                     take: $0.picture, card: $0.card, effects: $0.effects ?? [], audio: $0.clipAudio ?? .auto)
        }, soundtrack: soundtrack, durationPolicy: settings.durationPolicy, lyrics: lyrics,
            lyricPosition: lyrics.isEmpty ? .bottom : settings.lyricPosition,
            graphics: graphics.isEmpty ? nil : graphics,
            frame: settings.frame == MediaClock.default.cmTime ? nil : settings.frameDuration)
    }

    public var unpinnedCount: Int {
        Set((shots.map(\.selected) + [soundtrack]).compactMap { take in
            take?.sha256 == nil ? take?.path : nil
        }).count
    }

    /// Resolve only the inputs in use. Do not hash every alternative in a large checkout.
    /// A failed or cancelled pass leaves the caller's document untouched.
    public func pinSelections(in root: URL) async throws -> Self {
        var result = self
        var stamps: [URL: MediaFiles.Stamp] = [:]
        func pin(_ take: MediaTake) async throws -> MediaTake {
            try Task.checkCancellation()
            let url = try await MediaFiles.verified(take, in: root)
            guard let stamp = MediaFiles.Stamp(url) else { throw MediaProblem("Missing input — \(take.path)") }
            if let previous = stamps[url], previous != stamp { throw MediaProblem("Input changed during pinning — \(take.path)") }
            stamps[url] = stamp
            var updated = take
            updated.sha256 = try await MediaFiles.digest(url)
            return updated
        }
        for i in shots.indices {
            guard let j = shots[i].takes.firstIndex(where: { $0.id == shots[i].selectedID }),
                  shots[i].takes[j].sha256 == nil else { continue }
            result.shots[i].takes[j] = try await pin(shots[i].takes[j])
        }
        if let soundtrack, soundtrack.sha256 == nil { result.soundtrack = try await pin(soundtrack) }
        guard stamps.allSatisfy({ MediaFiles.Stamp($0.key) == $0.value }) else {
            throw MediaProblem("An input changed while pinning the cut. Refresh and retry.")
        }
        return result
    }

    public struct Cut: Equatable, Encodable, Sendable {
        public struct Item: Equatable, Encodable, Sendable {
            public let id: String
            /// Slates render the scene number. A new label invalidates that preview.
            public let number: String?
            public let duration: MediaTime
            public let take: MediaTake?
            public let card: String?
            public let effects: [MediaEffect]
            public let audio: MediaClipAudio
        }
        public let shots: [Item]
        public let soundtrack: MediaTake?
        public let durationPolicy: MediaSettings.DurationPolicy
        public let lyrics: [MediaLyric]
        public let lyricPosition: MediaSettings.LyricPosition
        /// Absent unless used, so the identity of any other cut stays the same.
        public let graphics: [MediaGraphic]?
        public let frame: MediaTime?

        public var id: String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return MediaFiles.hash((try? encoder.encode(self)) ?? Data())
        }
    }

    public func validate() throws {
        func valid(_ take: MediaTake) -> Bool {
            take.id.isMediaID && MediaFiles.isRelative(take.path) && MediaKind.detect(take.path) != nil
                && take.inPoint.isValid && take.sha256?.isDigest != false
        }
        try validateSettings()
        try validateGraphics()
        guard schema == "shepherdr.storyboard/1", id.isMediaID,
              Set(shots.map(\.id)).count == shots.count, Set(reviews.map(\.id)).count == reviews.count,
              shots.reduce(0.0, { $0 + $1.duration.seconds }) <= 86_400 else {
            throw MediaProblem("Unsupported storyboard, duplicate identifiers or a cut longer than 24 hours.")
        }
        if let soundtrack, !valid(soundtrack) || MediaKind.detect(soundtrack.path) != .audio {
            throw MediaProblem("Choose a valid audio file in this project for the soundtrack.")
        }
        var numbers = Set<String>()
        for shot in shots {
            let assets = shot.assets ?? []
            let versions = shot.versions ?? []
            let ancestors = shot.ancestors ?? []
            guard (shot.card?.utf8.count ?? 0) <= 2_048,
                  Set(shot.effects ?? []).count == (shot.effects ?? []).count, shot.code.isMediaID, shot.code.trimmingCharacters(in: .whitespacesAndNewlines) == shot.code,
                  numbers.insert(shot.code.lowercased()).inserted,
                  shot.splitBase?.isMediaID != false, ancestors.allSatisfy(\.isMediaID), assets.filter({ $0.role == .concept }).count <= 1,
                  !ancestors.contains(shot.id), Set(ancestors).count == ancestors.count,
                  Set(assets.map(\.id)).count == assets.count, assets.allSatisfy({
                      $0.id.isMediaID && MediaFiles.isRelative($0.path) && $0.sha256?.isDigest != false
                  }),
                  Set(versions.map(\.id)).count == versions.count, versions.allSatisfy({
                      $0.id.isMediaID && $0.shotID.isMediaID && $0.number.isMediaID && $0.duration.isValid
                        && ($0.card?.utf8.count ?? 0) <= 2_048 && $0.duration.value > 0 && $0.take.map(valid) != false
                  }) else {
                throw MediaProblem("Invalid or duplicate scene number, reference or version in \(shot.code).")
            }
            let clips = shot.generations ?? []
            guard Set(clips.map(\.id)).count == clips.count, clips.allSatisfy({ $0.id.isMediaID && MediaFiles.isRelative($0.path) && MediaKind.detect($0.path) != nil }) else {
                throw MediaProblem("Invalid or duplicate generated clip in \(shot.code).")
            }
            guard ([shot.generation] + clips.map(\.generation)).allSatisfy({
                $0?.base?.isValid != false && $0?.voice?.isValid != false && $0?.process?.isMediaID != false && $0?.offset?.isValid != false
            }) else {
                throw MediaProblem("Invalid base clip, voice or process in the generation of \(shot.code).")
            }
            let options = shot.generation?.options ?? [:]
            guard options.count <= 32, options.allSatisfy({ $0.key.isMediaID && $0.value.isMediaID }) else {
                throw MediaProblem("Invalid generation options in \(shot.code). Use up to 32 short values.")
            }
            guard shot.id.isMediaID, !shot.title.isEmpty, shot.duration.isValid, shot.duration.value > 0,
                  shot.takes.allSatisfy(valid), Set(shot.takes.map(\.id)).count == shot.takes.count,
                  shot.selectedID == nil || shot.selected != nil else {
                throw MediaProblem("Invalid shot, duration, take or selection in \(shot.id).")
            }
        }
        for note in reviews {
            guard note.id.isMediaID, !note.text.isEmpty, note.text.utf8.count <= 16_384,
                  (note.comments ?? []).allSatisfy({ !$0.text.isEmpty && $0.text.utf8.count <= 16_384 }),
                  note.source.map({ valid($0) && $0.sha256 != nil }) ??
                    (note.shotID?.isMediaID == true && note.sceneTime == note.time && note.sceneNumber != nil
                        && (note.cutTime != nil || note.versionID != nil) && note.cutID != nil && (note.view == .scene || note.view == .finalCut)
                        && (note.frameSHA256 == nil || note.overlay != nil) && note.region == nil && note.end == nil),
                  note.overlay == nil || (note.overlay?.isValid == true && note.cutID != nil && note.region == nil
                    && (note.view == .scene || note.view == .finalCut)),
                  note.versionID?.isMediaID != false, note.time.isValid, note.sceneTime?.isValid != false, note.sceneNumber?.isMediaID != false,
                  note.end.map({ $0.isValid && $0.cmTime > note.time.cmTime }) != false,
                  note.region?.isValid != false, note.cutTime?.isValid != false,
                  note.cutID?.isDigest != false, note.frameSHA256?.isDigest != false,
                  note.replies.allSatisfy({ $0.reviewID == note.id }),
                  Set(note.replies.map(\.id)).count == note.replies.count else {
                throw MediaProblem("Invalid source revision, time or region in review \(note.id).")
            }
            for reply in note.replies { try reply.validate(project: id) }
        }
    }
}
