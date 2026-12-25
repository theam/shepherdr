import CoreMedia
import Foundation

/// Choices shared by the director, the player and agents editing the root document.
/// Presentation stops change transport, never the film clock or exported MP4.
public struct MediaSettings: Codable, Equatable, Sendable {
    public enum DurationPolicy: String, Codable, Sendable { case longest, picture }
    public enum LyricPosition: String, Codable, Sendable, CaseIterable { case bottom, center, top }
    public enum Playback: String, Codable, Sendable { case video, presentation }
    public var title: String
    public var durationPolicy: DurationPolicy
    public var lyricPosition: LyricPosition
    public var playback: Playback
    /// How long a frame of the film lasts. Absent, the draft plays at 30 frames per second.
    public var frameDuration: MediaTime?
    /// Absent means on. The plain captions and the graphics have separate switches.
    public var showsLyrics: Bool?
    public var showsGraphics: Bool?

    public init(title: String = "Untitled", durationPolicy: DurationPolicy = .longest,
                lyricPosition: LyricPosition = .bottom, playback: Playback = .video) {
        self.title = title
        self.durationPolicy = durationPolicy
        self.lyricPosition = lyricPosition
        self.playback = playback
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(title: c.decodeIfPresent(String.self, forKey: .title) ?? "Untitled",
                      durationPolicy: c.decodeIfPresent(DurationPolicy.self, forKey: .durationPolicy) ?? .longest,
                      lyricPosition: c.decodeIfPresent(LyricPosition.self, forKey: .lyricPosition) ?? .bottom,
                      playback: c.decodeIfPresent(Playback.self, forKey: .playback) ?? .video)
        frameDuration = try c.decodeIfPresent(MediaTime.self, forKey: .frameDuration)
        showsLyrics = try c.decodeIfPresent(Bool.self, forKey: .showsLyrics)
        showsGraphics = try c.decodeIfPresent(Bool.self, forKey: .showsGraphics)
    }
}

public enum MediaAdvance: String, Codable, Sendable { case manual, auto }
public enum MediaClipAudio: String, Codable, Sendable { case auto, mute, mix }
public enum MediaEffect: String, Codable, Sendable, CaseIterable { case monochrome, fadeIn, fadeOut }

/// Lines live on the master clock, including over the boundary between two scenes.
public struct MediaLyric: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var start: MediaTime
    public var duration: MediaTime
    public var text: String
    /// Words that light up at their moment. The line never moves.
    public var words: [MediaWord]?
    /// Where this line goes, when it isn't the place of the others.
    public var position: MediaSettings.LyricPosition?
    public var end: CMTime { start.cmTime + duration.cmTime }

    public init(id: String = UUID().uuidString, start: MediaTime, duration: MediaTime, text: String,
                words: [MediaWord]? = nil, position: MediaSettings.LyricPosition? = nil) {
        self.words = words
        self.position = position
        self.id = id
        self.start = start
        self.duration = duration
        self.text = text
    }

    public func within(_ span: MediaTimeline.Span) -> Self? {
        within(start: span.start, end: span.end)
    }

    func within(start lower: MediaTime, end upper: MediaTime) -> Self? {
        let a = max(lower.cmTime, start.cmTime), b = min(upper.cmTime, end)
        guard b > a else { return nil }
        let cut = a - start.cmTime
        return Self(id: id, start: MediaTime(a - lower.cmTime), duration: MediaTime(b - a), text: text, words: words?.map {
            MediaWord(text: $0.text, start: MediaTime($0.start.cmTime - cut), duration: $0.duration)
        }, position: position)
    }
}

extension MediaProject {
    func validateSettings() throws {
        guard !settings.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              settings.title.utf8.count <= 512 else { throw MediaProblem("Enter a title of 1–512 UTF-8 bytes.") }
        if let frame = settings.frameDuration {
            guard MediaClock.rates.contains(where: { $0.frame.cmTime == frame.cmTime }) else {
                throw MediaProblem("Choose \(MediaClock.rates.map(\.name).joined(separator: ", ")) frames per second.")
            }
        }
        var seen = Set<String>(), end = CMTime.zero
        for line in lyrics {
            guard line.id.isMediaID, seen.insert(line.id).inserted, line.start.isValid, line.duration.isValid,
                  line.duration.value > 0, line.start.cmTime >= end, line.end > line.start.cmTime,
                  line.end <= CMTime(value: 86_400, timescale: 1),
                  !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, line.text.utf8.count <= 2_048 else {
                throw MediaProblem("Check lyric \(line.id). Use distinct IDs and ordered, non-overlapping lines within 24 hours.")
            }
            end = line.end
        }
    }

    /// Rebase complete scenes onto a fresh clock. Only the bed and lyrics use
    /// absolute cut time. In-points on the individual takes are already local.
    public func section(scenes: [MediaShot], start: MediaTime, end: MediaTime, includeTail: Bool = false) -> Self {
        var section = MediaProject(shots: scenes, soundtrack: soundtrack, settings: settings)
        section.settings.durationPolicy = includeTail ? .longest : .picture
        section.settings.playback = .video
        section.lyrics = lyrics.compactMap { $0.within(start: start, end: end) }
        section.graphics = visibleGraphics.compactMap { $0.within(start: start, end: end) }
        if let music = soundtrack {
            section.soundtrack?.inPoint = MediaTime(music.inPoint.cmTime + start.cmTime)
        }
        return section
    }

    /// Each stop belongs to the outgoing scene. Moving it or trimming a take moves the stop.
    /// An audio-only tail is its own last step, even when there is no picture lane.
    public func steps(through duration: MediaTime) -> [MediaStep] {
        guard duration.cmTime > .zero else { return [] }
        let spans = MediaTimeline(shots).spans
        var result: [MediaStep] = [], start = MediaTime.zero, first: MediaShot?
        for span in spans {
            if first == nil { first = span.shot }
            let end = span.end.cmTime < duration.cmTime ? span.end : duration
            guard (settings.playback == .presentation && span.shot.advance != .auto) || end == duration else { continue }
            if end.cmTime > start.cmTime {
                result.append(MediaStep(number: first?.code, start: start, end: end))
            }
            if end == duration { return result }
            start = end
            first = nil
        }
        if start.cmTime < duration.cmTime { result.append(MediaStep(number: first?.code, start: start, end: duration)) }
        return result
    }
}

public struct MediaStep: Equatable, Sendable {
    public let number: String?
    public let start: MediaTime
    public let end: MediaTime
}
