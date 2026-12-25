import CoreMedia
import Foundation

/// One revision of a graphic's movie. Registering another keeps the earlier ones here.
public struct MediaGraphicVersion: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let path: String
    public let sha256: String?
    public let inPoint: MediaTime?
    public let created: String?
}

/// A declarative change over the graphic's own clock. Values between two marks are linear.
/// It holds numbers only: a storyboard never carries code to run.
public struct MediaKeyframe: Codable, Hashable, Sendable {
    /// From the start of the graphic.
    public var at: MediaTime
    /// Multiplies the opacity of the graphic.
    public var opacity: Double?
    /// Shift as a fraction of the picture, right and down.
    public var x: Double?
    public var y: Double?
    /// Around the center of the picture.
    public var scale: Double?

    public init(at: MediaTime, opacity: Double? = nil, x: Double? = nil, y: Double? = nil, scale: Double? = nil) {
        self.at = at
        self.opacity = opacity
        self.x = x
        self.y = y
        self.scale = scale
    }

    var isValid: Bool {
        func inside(_ value: Double?, _ range: ClosedRange<Double>) -> Bool { value.map(range.contains) ?? true }
        return at.isValid && inside(opacity, 0...1) && inside(x, -2...2) && inside(y, -2...2) && inside(scale, 0...10)
    }
}

/// What a graphic follows when the cut changes. The link is by ID, never by position.
public struct MediaAnchor: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case lyric, scene }
    public var kind: Kind
    public var id: String
    /// From the start of the line or scene. Negative when the graphic comes in earlier.
    public var offset: MediaTime

    public init(kind: Kind, id: String, offset: MediaTime = .zero) {
        self.kind = kind
        self.id = id
        self.offset = offset
    }

    var isValid: Bool { id.isMediaID && offset.timescale > 0 && abs(offset.seconds) <= 86_400 }
}

/// A movie with transparency over the picture, on the clock of the film. It crosses scenes and
/// knows nothing about takes, so replacing one never moves it.
public struct MediaGraphic: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var label: String
    public var path: String
    public var sha256: String?
    /// On the film. With an anchor, the last place it had, in case the anchor disappears.
    public var start: MediaTime
    public var duration: MediaTime
    /// Where the movie starts being used.
    public var inPoint: MediaTime
    /// Higher goes on top. Equal ones follow their order in the document.
    public var layer: Int
    public var opacity: Double
    public var hidden: Bool?
    public var anchor: MediaAnchor?
    public var keyframes: [MediaKeyframe]?
    /// Earlier movies, newest first.
    public var versions: [MediaGraphicVersion]?

    /// Exclusive: the frame that starts here no longer shows it.
    public var end: CMTime { start.cmTime + duration.cmTime }
    public var name: String { label.isEmpty ? id : label }

    public init(id: String = UUID().uuidString, label: String = "", path: String, sha256: String? = nil, start: MediaTime,
                duration: MediaTime, inPoint: MediaTime = .zero, layer: Int = 0, opacity: Double = 1,
                anchor: MediaAnchor? = nil, keyframes: [MediaKeyframe]? = nil) {
        self.id = id
        self.label = label
        self.path = path
        self.sha256 = sha256
        self.start = start
        self.duration = duration
        self.inPoint = inPoint
        self.layer = layer
        self.opacity = opacity
        self.anchor = anchor
        self.keyframes = keyframes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? path
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        sha256 = try c.decodeIfPresent(String.self, forKey: .sha256)
        start = try c.decode(MediaTime.self, forKey: .start)
        duration = try c.decode(MediaTime.self, forKey: .duration)
        inPoint = try c.decodeIfPresent(MediaTime.self, forKey: .inPoint) ?? .zero
        layer = try c.decodeIfPresent(Int.self, forKey: .layer) ?? 0
        opacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? 1
        hidden = try c.decodeIfPresent(Bool.self, forKey: .hidden)
        anchor = try c.decodeIfPresent(MediaAnchor.self, forKey: .anchor)
        keyframes = try c.decodeIfPresent([MediaKeyframe].self, forKey: .keyframes)
        versions = try c.decodeIfPresent([MediaGraphicVersion].self, forKey: .versions)
    }

    /// Go back to an earlier movie. The one in use takes its place in the list.
    public mutating func restore(_ version: MediaGraphicVersion) {
        guard let index = versions?.firstIndex(where: { $0.id == version.id }) else { return }
        versions?.remove(at: index)
        versions?.insert(MediaGraphicVersion(id: UUID().uuidString, path: path, sha256: sha256, inPoint: inPoint,
                                             created: Date().ISO8601Format()), at: 0)
        path = version.path
        sha256 = version.sha256
        inPoint = version.inPoint ?? .zero
    }

    /// The same frames on the clock of a section that starts and ends there.
    public func within(_ span: MediaTimeline.Span) -> Self? { within(start: span.start, end: span.end) }

    func within(start lower: MediaTime, end upper: MediaTime?) -> Self? {
        let a = max(lower.cmTime, start.cmTime), b = upper.map { min($0.cmTime, end) } ?? end
        guard b > a else { return nil }
        let cut = a - start.cmTime
        var part = self
        part.start = MediaTime(a - lower.cmTime)
        part.duration = MediaTime(b - a)
        part.inPoint = MediaTime(inPoint.cmTime + cut)
        part.anchor = nil
        part.versions = nil
        part.keyframes = keyframes?.map { mark in
            var mark = mark
            mark.at = MediaTime(mark.at.cmTime - cut)
            return mark
        }
        return part
    }

    struct Look: Equatable { var opacity = 1.0, x = 0.0, y = 0.0, scale = 1.0 }

    /// Every channel on its own, so a mark that only moves doesn't touch the opacity.
    func look(at time: CMTime) -> Look {
        let marks = (keyframes ?? []).sorted { $0.at.cmTime < $1.at.cmTime }, local = time - start.cmTime
        func value(_ key: (MediaKeyframe) -> Double?, _ fallback: Double) -> Double {
            var before: (CMTime, Double)?
            for mark in marks {
                guard let next = key(mark) else { continue }
                if mark.at.cmTime <= local { before = (mark.at.cmTime, next); continue }
                guard let (from, last) = before else { return next }
                return last + (next - last) * (local - from).seconds / (mark.at.cmTime - from).seconds
            }
            return before?.1 ?? fallback
        }
        return Look(opacity: opacity * value(\.opacity, 1), x: value(\.x, 0), y: value(\.y, 0), scale: value(\.scale, 1))
    }
}

/// A word of a line and when it lights up. It has the text and not an index, so rewording
/// the rest of the line keeps it.
public struct MediaWord: Codable, Hashable, Sendable {
    public var text: String
    /// From the start of the line.
    public var start: MediaTime
    public var duration: MediaTime

    public init(text: String, start: MediaTime, duration: MediaTime) {
        self.text = text
        self.start = start
        self.duration = duration
    }
}

extension MediaLyric {
    static func tokens(_ text: String) -> [String] { text.split(whereSeparator: \.isWhitespace).map(String.init) }

    private static func plain(_ word: String) -> String {
        word.trimmingCharacters(in: .punctuationCharacters.union(.symbols)).lowercased()
    }

    /// The position in the line of each marked word, in order. Nil if the line doesn't say one.
    var markedTokens: [Int]? {
        let tokens = Self.tokens(text).map(Self.plain)
        var next = 0, result = [Int]()
        for word in words ?? [] {
            guard let index = tokens[next...].firstIndex(of: Self.plain(word.text)) else { return nil }
            result.append(index)
            next = index + 1
        }
        return result
    }

    /// The word lit at this moment of the film.
    func litToken(at time: CMTime) -> Int? {
        guard let words, let tokens = markedTokens else { return nil }
        let local = time - start.cmTime
        return zip(words, tokens).reversed().first { word, _ in
            word.start.cmTime <= local && local < word.start.cmTime + word.duration.cmTime
        }?.1
    }

    /// After rewording or shortening the line, keep the marks that still fit.
    public mutating func dropLostWords() {
        guard let old = words, !hasValidWords else { return }
        words = []
        for word in old {
            let before = words
            words?.append(word)
            if !hasValidWords { words = before }
        }
        if words?.isEmpty == true { words = nil }
    }

    var hasValidWords: Bool {
        guard let words else { return true }
        return markedTokens != nil && words.allSatisfy {
            $0.start.isValid && $0.duration.isValid && $0.duration.value > 0 && $0.text.utf8.count <= 256
                && start.cmTime + $0.start.cmTime + $0.duration.cmTime <= end
        }
    }
}

/// The frame clock of the film. Exact at rates such as 24000/1001.
public enum MediaClock {
    public static let `default` = MediaTime(value: 1, timescale: 30)
    /// What the draft movie can carry for up to 24 hours.
    public static let rates: [(name: String, frame: MediaTime)] = [
        ("23.976", MediaTime(value: 1001, timescale: 24_000)), ("24", MediaTime(value: 1, timescale: 24)),
        ("25", MediaTime(value: 1, timescale: 25)), ("29.97", MediaTime(value: 1001, timescale: 30_000)),
        ("30", MediaTime(value: 1, timescale: 30)), ("50", MediaTime(value: 1, timescale: 50)),
        ("60", MediaTime(value: 1, timescale: 60))
    ]

    public static func name(of frame: CMTime) -> String {
        rates.first { $0.frame.cmTime == frame }?.name ?? String(format: "%.3f", 1 / frame.seconds)
    }

    /// The start of the frame on screen at this time, or of the first one at or after it.
    public static func snap(_ time: CMTime, to frame: CMTime, up: Bool = false) -> CMTime {
        guard time.isNumeric, time > .zero else { return .zero }
        let top = UInt64(time.value).multipliedFullWidth(by: UInt64(frame.timescale))
        let (count, rest) = (UInt64(time.timescale) * UInt64(frame.value)).dividingFullWidth(top)
        return CMTime(value: Int64(up && rest > 0 ? count + 1 : count) * frame.value, timescale: frame.timescale)
    }
}

extension MediaSettings {
    public var frame: CMTime { (frameDuration ?? MediaClock.default).cmTime }
}

extension MediaProject {
    /// Where an anchor is now. The parts of a divided scene still answer to its ID.
    public func origin(of anchor: MediaAnchor) -> CMTime? { origin(of: anchor, in: MediaTimeline(shots).spans) }

    /// Put a graphic at a moment of the film. What it follows only decides how it moves later.
    public func placing(_ item: MediaGraphic, at start: MediaTime, following anchor: MediaAnchor?) -> MediaGraphic {
        var item = item
        item.start = start
        item.anchor = anchor
        if let anchor, let origin = origin(of: anchor) {
            item.anchor?.offset = MediaTime(start.cmTime - origin)
            // The offset keeps a place before the film. The document's own start can't.
            if !start.isValid { item.start = .zero }
        } else if !start.isValid {
            // Nothing holds that place any more: leave out the part before the film, in step.
            guard var rest = item.within(start: .zero, end: nil) else { item.start = .zero; return item }
            rest.anchor = anchor
            rest.versions = item.versions
            return rest
        }
        return item
    }

    private func origin(of anchor: MediaAnchor, in spans: [MediaTimeline.Span]) -> CMTime? {
        switch anchor.kind {
        case .lyric: lyrics.first { $0.id == anchor.id }?.start.cmTime
        case .scene: (spans.first { $0.id == anchor.id } ?? spans.first { $0.shot.ancestors?.contains(anchor.id) == true })?.start.cmTime
        }
    }

    /// Every graphic at its place on the film, from the bottom layer to the top one.
    public var placedGraphics: [MediaGraphic] {
        guard !graphics.isEmpty else { return [] }
        let spans = MediaTimeline(shots).spans
        return graphics.enumerated().map { index, item in
            var item = item
            if let anchor = item.anchor, let origin = origin(of: anchor, in: spans) {
                let start = origin + anchor.offset.cmTime
                item.start = MediaTime(start)
            }
            return (index, item)
        }.sorted { ($0.1.layer, $0.0) < ($1.1.layer, $1.0) }.map(\.1)
    }

    /// Those that show. One that starts before the film loses that part and stays in step.
    var visibleGraphics: [MediaGraphic] {
        guard settings.showsGraphics != false else { return [] }
        return placedGraphics.filter { $0.hidden != true && $0.opacity > 0 }.compactMap { $0.within(start: .zero, end: nil) }
    }

    public func graphics(at time: MediaTime) -> [MediaGraphic] {
        visibleGraphics.filter { $0.start.cmTime <= time.cmTime && time.cmTime < $0.end }
    }

    var visibleLyrics: [MediaLyric] { settings.showsLyrics == false ? [] : lyrics }

    public var lostAnchors: [MediaGraphic] {
        let spans = MediaTimeline(shots).spans
        return graphics.filter { item in item.anchor.map { origin(of: $0, in: spans) == nil } ?? false }
    }

    /// Remember where the anchored graphics are, so losing the anchor leaves them in place.
    public mutating func settleGraphics() {
        let places = Dictionary(placedGraphics.map { ($0.id, $0.start) }, uniquingKeysWith: { first, _ in first })
        for i in graphics.indices where graphics[i].anchor != nil {
            if let place = places[graphics[i].id], place.isValid, place.cmTime != graphics[i].start.cmTime { graphics[i].start = place }
        }
    }

    /// A line or scene went away in another edit. Leave what followed it where it was.
    public mutating func keepLostPlaces(from old: MediaProject) {
        let places = Dictionary(old.placedGraphics.map { ($0.id, $0.start) }, uniquingKeysWith: { first, _ in first })
        let lost = Set(lostAnchors.map(\.id)).subtracting(old.lostAnchors.map(\.id))
        for i in graphics.indices where lost.contains(graphics[i].id) {
            if let place = places[graphics[i].id], place.isValid { graphics[i].start = place }
        }
    }

    func validateGraphics() throws {
        guard graphics.count <= 500, Set(graphics.map(\.id)).count == graphics.count else {
            throw MediaProblem("Use up to 500 graphics with distinct IDs.")
        }
        if let line = lyrics.first(where: { !$0.hasValidWords }) {
            throw MediaProblem("Check the words of lyric \(line.id). Each must appear in the line, in order, and end with it at the latest.")
        }
        for item in graphics {
            let versions = item.versions ?? []
            guard item.id.isMediaID, item.label.utf8.count <= 512, MediaFiles.isRelative(item.path), MediaKind.detect(item.path) == .video,
                  item.sha256?.isDigest != false, item.start.isValid, item.inPoint.isValid, item.duration.isValid, item.duration.value > 0,
                  item.end <= CMTime(value: 86_400, timescale: 1), (-1000...1000).contains(item.layer), (0...1).contains(item.opacity),
                  item.anchor?.isValid != false, (item.keyframes ?? []).count <= 1000, (item.keyframes ?? []).allSatisfy(\.isValid),
                  Set(versions.map(\.id)).count == versions.count, versions.allSatisfy({
                      $0.id.isMediaID && MediaFiles.isRelative($0.path) && $0.sha256?.isDigest != false && $0.inPoint?.isValid != false
                  }) else {
                throw MediaProblem("Check graphic \(item.name): its movie, times, layer, opacity, anchor or keyframes aren’t valid.")
            }
        }
    }
}
