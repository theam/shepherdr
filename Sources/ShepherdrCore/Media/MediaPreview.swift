// The macOS 15 SDK lacks AVAssetTrack's Sendable annotation. Tracks stay on
// the main actor after loading, including during composition and export checks.
@preconcurrency import AVFoundation
import Darwin
import Foundation

/// The transparency of a movie. ProRes says whether its colors already carry it.
public struct MediaAlpha: Sendable {
    public let straight: Bool

    init(_ track: AVAssetTrack) async throws {
        guard try await track.load(.mediaCharacteristics).contains(.containsAlphaChannel) else {
            throw MediaProblem("Its movie has no transparency. Render ProRes 4444 with alpha.")
        }
        let mode = try await track.load(.formatDescriptions).first.flatMap {
            CMFormatDescriptionGetExtension($0, extensionKey: kCMFormatDescriptionExtension_AlphaChannelMode)
        }
        straight = mode.map { !CFEqual($0, kCMFormatDescriptionAlphaChannelMode_PremultipliedAlpha) } ?? true
    }
}

extension MediaGraphic {
    /// Check a movie of this project and put it whole on the film.
    public static func load(_ path: String, in root: URL, at start: MediaTime) async throws -> Self {
        let url = try await MediaFiles.verified(MediaTake(path: path), in: root)
        let sha = try await MediaFiles.digest(url)
        let asset = MediaFiles.avAsset(url)
        defer { withExtendedLifetime(asset) {} }
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw MediaProblem("\(url.lastPathComponent) has no picture.") }
        _ = try await MediaAlpha(track)
        let range = try await track.load(.timeRange)
        return Self(label: url.deletingPathExtension().lastPathComponent, path: path, sha256: sha, start: start, duration: MediaTime(range.duration))
    }
}

/// One audition of a cut. Keep it alive while playing its item. Movies and sound
/// stay in place. Only stills and missing parts of shots need a private temporary movie.
@MainActor
public final class MediaPreview {
    /// One frame of this film.
    public let frameDuration: CMTime

    /// A shot can start between draft frames. Navigating into its cell must never land
    /// in a neighbouring shot. A very short slot may have no sample on the draft grid.
    public nonisolated static func position(in span: MediaTimeline.Span, near point: MediaTime? = nil, frame: CMTime = MediaClock.default.cmTime) -> MediaTime? {
        let first = MediaClock.snap(span.start.cmTime, to: frame, up: true)
        let after = MediaClock.snap(span.end.cmTime, to: frame, up: true)
        guard first < after else { return nil }
        let wanted = point.map { MediaClock.snap($0.cmTime, to: frame) } ?? first
        return MediaTime(min(max(first, wanted), after - frame))
    }

    public let item: AVPlayerItem
    /// The picture alone, without graphics or captions, to compare. Nil when there is nothing to
    /// take away. Paused frames, reviews and exports always use the complete one.
    public let clean: AVVideoComposition?
    public let complete: AVVideoComposition
    public let duration: MediaTime
    public let warnings: [String]
    private let stillsURL: URL?
    private let slates: [CMTimeRange]
    private let bed: (range: CMTimeRange, inPoint: CMTime)?
    private let audioCues: [CMTimeRange]
    private let inputs: Inputs
    let plan: MediaProject.Cut
    var root: URL { inputs.root }

    private init(item: AVPlayerItem, complete: AVVideoComposition, clean: AVVideoComposition?, frame: CMTime, duration: CMTime, warnings: [String], stillsURL: URL?,
                 slates: [CMTimeRange], bed: (CMTimeRange, CMTime)?, inputs: Inputs, plan: MediaProject.Cut, audioCues: [CMTimeRange]) {
        self.audioCues = audioCues
        self.plan = plan
        self.item = item
        self.complete = complete
        self.clean = clean
        frameDuration = frame
        self.duration = MediaTime(duration)
        self.warnings = warnings
        self.stillsURL = stillsURL
        self.slates = slates
        self.bed = bed
        self.inputs = inputs
    }

    deinit {
        if let stillsURL { try? FileManager.default.removeItem(at: stillsURL) }
    }

    /// A paused render is sampled from the actual composition (including transforms,
    /// holds and slates). Feedback separately identifies the decoded original sample.
    public func displayFrame(at position: MediaTime, clean showsClean: Bool = false) async throws -> CGImage {
        guard position.isValid, position.cmTime < duration.cmTime, !inputsChanged else {
            throw MediaProblem("The preview frame is no longer available.")
        }
        let generator = AVAssetImageGenerator(asset: item.asset)
        generator.videoComposition = showsClean ? clean ?? complete : complete
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let (image, actual) = try await generator.image(at: position.cmTime)
        try Task.checkCancellation()
        guard actual == position.cmTime, !inputsChanged else { throw MediaProblem("No matching render frame.") }
        return image
    }

    public func composedFrame(at time: MediaTime) async throws -> MediaFrame {
        let image = try await displayFrame(at: time)
        return MediaFrame(image: image, time: time, width: image.width, height: image.height)
    }

    /// The screen can show a title card while a scene plays a sound cue.
    public func playsAudioCue(at time: MediaTime) -> Bool {
        audioCues.contains { $0.containsTime(time.cmTime) }
    }

    /// Check on refresh. Includes missing inputs that arrived.
    public var inputsChanged: Bool { inputs.changed }

    /// Never map a mark on a placeholder to a picture that the viewer didn't actually see.
    public func showsSlate(at position: MediaTime) -> Bool {
        slates.contains { $0.containsTime(position.cmTime) }
    }

    /// Only map the portion actually inserted. The silent tail of a short bed has no source.
    public func soundtrackTime(at position: MediaTime) -> MediaTime? {
        guard let bed, bed.range.containsTime(position.cmTime) else { return nil }
        return MediaTime(bed.inPoint + position.cmTime)
    }

    private struct Inputs {
        let root: URL
        let files: [(path: String, stamp: MediaFiles.Stamp?)]

        init(root: URL, shots: [MediaShot], soundtrack: MediaTake?, graphics: [MediaGraphic]) {
            self.root = root
            let paths = Set((shots.map(\.picture) + [soundtrack]).compactMap { $0?.path } + graphics.map(\.path))
            files = paths.map { ($0, MediaFiles.resolve($0, in: root).flatMap(MediaFiles.Stamp.init)) }
        }

        var changed: Bool {
            files.contains { MediaFiles.resolve($0.path, in: root).flatMap(MediaFiles.Stamp.init) != $0.stamp }
        }
    }

    public static func build(root: URL, shots: [MediaShot], soundtrack: MediaTake?) async throws -> MediaPreview {
        try await build(root: root, project: MediaProject(shots: shots, soundtrack: soundtrack))
    }

    public static func build(root: URL, project: MediaProject) async throws -> MediaPreview {
        try project.validateSettings()
        let shots = project.shots, soundtrack = project.soundtrack
        let frame = project.settings.frame, lyrics = project.visibleLyrics, graphics = project.visibleGraphics
        try Task.checkCancellation()
        guard root.isFileURL else { throw MediaProblem("Choose a local folder for the preview.") }
        let root = MediaFiles.canonicalRoot(root)
        let inputs = Inputs(root: root, shots: shots, soundtrack: soundtrack, graphics: graphics)
        let composition = AVMutableComposition()
        guard let pictures = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let holds = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let music = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid),
              let sound = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw MediaProblem("Cannot create preview tracks.") }
        var warnings: [String] = []
        var stills: [PreviewStill] = []
        var audioCues = [CMTimeRange]()
        var edits: [any AVVideoCompositionInstructionProtocol] = []
        let composite = !lyrics.isEmpty || !graphics.isEmpty || shots.contains { $0.effects?.isEmpty == false }
        let timeline = MediaTimeline(shots)
        var duration = timeline.duration.cmTime

        var plain: [any AVVideoCompositionInstructionProtocol] = []
        var layers: [MediaInstruction.Layer] = []
        // Kept in order, and expanded once every graphic is known to open.
        var pieces: [(range: CMTimeRange, track: CMPersistentTrackID, fit: CGAffineTransform)] = []

        func edit(_ range: CMTimeRange, track: AVCompositionTrack, transform: CGAffineTransform = .identity) {
            if composite {
                pieces.append((range, track.trackID, transform))
                return
            }
            let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
            layer.setTransform(transform, at: range.start)
            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = range
            instruction.layerInstructions = [layer]
            edits.append(instruction)
        }

        func hold(_ range: CMTimeRange, _ label: String, image: URL? = nil, card: String? = nil) {
            stills.append(PreviewStill(range: range, label: label, image: image, card: card))
            edit(range, track: holds)
        }

        for span in timeline.spans {
            try Task.checkCancellation()
            let shot = span.shot
            let slot = CMTimeRange(start: span.start.cmTime, end: span.end.cmTime)
            guard shot.duration.isValid, slot.duration.isNumeric, slot.duration > .zero else {
                throw MediaProblem("\(shot.code) needs a positive duration.")
            }
            guard let take = shot.picture else {
                if let card = shot.card { hold(slot, "", card: card); continue }
                hold(slot, "\(shot.code)  /  NO TAKE")
                warnings.append("\(shot.code) has no selected take.")
                continue
            }
            if let warning = take.warning { warnings.append("\(shot.code) · \(warning)") }
            do {
                let url = try await MediaFiles.verified(take, in: root)
                let kind = MediaKind.detect(take.path)
                switch kind {
                case .image:
                    hold(slot, "\(shot.code)  /  UNREADABLE IMAGE", image: url)
                case .video, .audio:
                    let asset = MediaFiles.avAsset(url)
                    // A track holds a weak asset reference. Keep its owner through insertion.
                    defer { withExtendedLifetime(asset) {} }
                    let source = CMTimeRange(start: take.inPoint.cmTime, duration: slot.duration)
                    if kind == .video {
                        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                            throw MediaProblem("No readable picture track.")
                        }
                        let transform = try await fit(track)
                        let played = try await insert(source, from: track, into: pictures, at: slot.start)
                        if played.start > slot.start {
                            hold(CMTimeRange(start: slot.start, end: played.start), "\(shot.code)  /  BEFORE FIRST FRAME")
                            warnings.append("\(shot.code) starts before the first frame.")
                        }
                        edit(played, track: pictures, transform: transform)
                        if played.end < slot.end {
                            hold(CMTimeRange(start: played.end, end: slot.end), "\(shot.code)  /  END OF CLIP")
                            warnings.append("\(shot.code) ends before its slot. A slate fills the rest.")
                        }
                    } else {
                        hold(slot, "\(shot.code)  /  AUDIO", card: shot.card)
                    }
                    if shot.clipAudio == .mix || (soundtrack == nil && shot.clipAudio != .mute) {
                        do {
                            if let track = try await asset.loadTracks(withMediaType: .audio).first {
                                let audio = try await insert(source, from: track, into: sound, at: slot.start)
                                if kind == .audio { audioCues.append(audio) }
                            } else if kind == .audio {
                                warnings.append("\(shot.code) has no readable audio track.")
                            }
                        } catch { warnings.append("\(shot.code) audio · \(error.localizedDescription)") }
                    } else if kind == .audio {
                        warnings.append("\(shot.code) audio is muted.")
                    }
                case nil:
                    throw MediaProblem("Unsupported take.")
                }
            } catch {
                hold(slot, "\(shot.code)  /  UNAVAILABLE")
                warnings.append("\(shot.code) · \(error.localizedDescription)")
            }
        }

        // Keep the music independent. With a short bed, the rest of the picture can be silent.
        var bed: (CMTimeRange, CMTime)?
        if let soundtrack {
            do {
                let url = try await MediaFiles.verified(soundtrack, in: root)
                let asset = MediaFiles.avAsset(url)
                defer { withExtendedLifetime(asset) {} }
                guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
                    throw MediaProblem("No readable audio track.")
                }
                let start = soundtrack.inPoint.cmTime
                let whole = shots.isEmpty || project.settings.durationPolicy == .longest
                let available = try await track.load(.timeRange)
                let requested = CMTimeRange(start: start, duration: whole ? available.end - start : duration)
                // A picture-bounded section may be entirely before or after the music.
                // Keep the bed selected so Auto never enables clip sound in that gap.
                if whole || (start < available.end && requested.end > available.start) {
                    let played = try await insert(requested, from: track, into: music, at: .zero)
                    bed = (played, start)
                    if played.end > duration {
                        hold(CMTimeRange(start: duration, end: played.end), "")
                        duration = played.end
                    }
                }
            } catch {
                if shots.isEmpty { throw error }
                warnings.append("Soundtrack unavailable · \(error.localizedDescription)")
            }
        }
        try Task.checkCancellation()
        guard duration > .zero, MediaTime(duration).isValid else {
            throw MediaProblem("Choose a shot or soundtrack up to 24 hours long.")
        }
        var slates = stills.filter { $0.image == nil }.map(\.range)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("shepherdr-\(UUID()).mov")
        if !stills.isEmpty {
            do {
                let unreadable = try await PreviewStill.write(stills, until: duration, frame: frame, to: url)
                warnings += unreadable.map(\.label)
                slates += unreadable.map(\.range)
                let asset = MediaFiles.avAsset(url)
                defer { withExtendedLifetime(asset) {} }
                guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                    throw MediaProblem("Cannot load preview stills.")
                }
                try holds.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: track, at: .zero)
                try Task.checkCancellation()
            } catch {
                try? FileManager.default.removeItem(at: url)
                throw error
            }
        }
        if !graphics.isEmpty {
            layers = try await Self.place(graphics, in: composition, root: root, until: duration, frame: frame, warnings: &warnings)
        }
        for piece in pieces {
            let span = timeline.span(at: MediaTime(piece.range.start))
            func instruction(_ range: CMTimeRange, _ lyrics: [MediaLyric], _ layers: [MediaInstruction.Layer]) -> MediaInstruction {
                MediaInstruction(range: range, track: piece.track, fit: piece.fit, span: span, lyrics: lyrics,
                                 position: project.settings.lyricPosition, layers: layers)
            }
            // A stretch only asks for the graphics it shows, so the rest never decode.
            let stops = layers.flatMap { [$0.graphic.start.cmTime, $0.graphic.end] }
                .filter { $0 > piece.range.start && $0 < piece.range.end }.sorted()
            var from = piece.range.start
            for stop in stops + [piece.range.end] where stop > from {
                let range = CMTimeRange(start: from, end: stop)
                edits.append(instruction(range, lyrics, layers.filter { $0.graphic.start.cmTime <= from && $0.graphic.end > from }))
                from = stop
            }
            if !lyrics.isEmpty || !layers.isEmpty { plain.append(instruction(piece.range, [], [])) }
        }
        for track in [pictures, holds, sound, music] where track.segments.isEmpty { composition.removeTrack(track) }
        let video = AVMutableVideoComposition()
        video.renderSize = PreviewStill.size
        video.frameDuration = frame
        // The intermediate stills track can default to Composite NTSC when a
        // paused frame is decoded, while the 720p MP4 defaults to Rec. 709.
        // Give the player, image generator and exporter the same SDR target.
        video.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        video.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        video.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        if composite { video.customVideoCompositorClass = MediaCompositor.self }
        video.instructions = edits
        var clean: AVMutableVideoComposition?
        if !plain.isEmpty {
            clean = video.mutableCopy() as? AVMutableVideoComposition
            clean?.instructions = plain
        }
        let item = AVPlayerItem(asset: composition)
        item.videoComposition = video
        let preview = MediaPreview(item: item, complete: video, clean: clean, frame: frame, duration: duration, warnings: warnings,
                                   stillsURL: stills.isEmpty ? nil : url, slates: slates, bed: bed, inputs: inputs, plan: project.cut, audioCues: audioCues)
        guard !preview.inputsChanged else { throw MediaProblem("The inputs changed during assembly. Refresh the preview.") }
        return preview
    }

    /// Graphics that don't meet share a track, so a long film needs few decoders. A graphic that
    /// can't be used is left out with a warning, and never stops the film.
    private static func place(_ graphics: [MediaGraphic], in composition: AVMutableComposition, root: URL, until end: CMTime,
                              frame: CMTime, warnings: inout [String]) async throws -> [MediaInstruction.Layer] {
        var lanes: [(track: AVMutableCompositionTrack, end: CMTime)] = []
        var layers: [(order: Int, layer: MediaInstruction.Layer)] = []
        let inFilm = graphics.enumerated().filter { $0.element.start.cmTime < end }
        for (order, graphic) in inFilm.sorted(by: { $0.element.start.cmTime < $1.element.start.cmTime }) {
            try Task.checkCancellation()
            do {
                let url = try await MediaFiles.verified(MediaTake(id: graphic.id, path: graphic.path, sha256: graphic.sha256), in: root)
                let asset = MediaFiles.avAsset(url)
                defer { withExtendedLifetime(asset) {} }
                guard let source = try await asset.loadTracks(withMediaType: .video).first else { throw MediaProblem("No readable picture track.") }
                let alpha = try await MediaAlpha(source)
                let used = CMTimeRange(start: graphic.inPoint.cmTime, duration: min(graphic.end, end) - graphic.start.cmTime)
                let start = graphic.start.cmTime
                let fit = try await fit(source)
                let index = lanes.firstIndex { $0.end <= start }
                guard let track = index.map({ lanes[$0].track }) ??
                        composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                    throw MediaProblem("Cannot create its preview track.")
                }
                let played: CMTimeRange
                do { played = try await insert(used, from: source, into: track, at: start) }
                catch {
                    if index == nil { composition.removeTrack(track) }
                    throw error
                }
                if let index { lanes[index].end = played.end } else { lanes.append((track, played.end)) }
                if played.start > start || played.end < start + used.duration {
                    warnings.append("Graphic \(graphic.name) has no picture for its whole time.")
                }
                // Only the part with frames is asked for. Keyframes keep the clock of the whole graphic.
                guard let shown = graphic.within(start: .zero, end: MediaTime(played.end)) else { continue }
                layers.append((order, .init(graphic: shown, track: track.trackID, fit: fit, straight: alpha.straight)))
            } catch {
                if Task.isCancelled { throw error }
                warnings.append("Graphic \(graphic.name) left out · \(error.localizedDescription)")
            }
        }
        return layers.sorted { $0.order < $1.order }.map(\.layer)
    }

    /// Keep a track's real presentation offset. Neither a late-starting track nor a short one
    /// is allowed to move the next shot or slip out of sync with its sound.
    private static func insert(_ requested: CMTimeRange, from source: AVAssetTrack,
                               into destination: AVMutableCompositionTrack, at start: CMTime) async throws -> CMTimeRange {
        // A container can be composable while its codec is unavailable. Catch this here
        // so an unsupported take gets a slate and the rest of the draft stays playable.
        let (playable, range) = try await source.load(.isPlayable, .timeRange)
        guard playable else { throw MediaProblem("Unsupported codec. Try a local proxy.") }
        let available = requested.intersection(range)
        guard available.isValid, available.duration.isNumeric, available.duration > .zero else {
            throw MediaProblem("The selected interval falls outside the source.")
        }
        let offset = start + (available.start - requested.start)
        try destination.insertTimeRange(available, of: source, at: offset)
        return CMTimeRange(start: offset, duration: available.duration)
    }

    private static func fit(_ track: AVAssetTrack) async throws -> CGAffineTransform {
        let (size, orientation) = try await track.load(.naturalSize, .preferredTransform)
        let bounds = CGRect(origin: .zero, size: size).applying(orientation)
        guard !bounds.isEmpty, !bounds.isInfinite else { throw MediaProblem("Invalid picture dimensions.") }
        let canvas = PreviewStill.size
        let scale = min(canvas.width / bounds.width, canvas.height / bounds.height)
        return orientation.concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(translationX: canvas.width / 2 - bounds.midX * scale,
                                             y: canvas.height / 2 - bounds.midY * scale))
    }

    /// Export the same picture instructions and sound the director auditioned. Never replace
    /// an existing file or expose a partial movie at the requested destination.
    public func export(to url: URL, only part: CMTimeRange? = nil) async throws {
        let range = part ?? CMTimeRange(start: .zero, duration: duration.cmTime)
        let files = FileManager.default
        guard url.isFileURL, url.pathExtension.lowercased() == "mp4" else { throw MediaProblem("Choose an MP4 file.") }
        guard !files.fileExists(atPath: url.path) else { throw MediaProblem("Choose a new file name for the draft.") }
        guard !inputsChanged else { throw MediaProblem("A source changed. Refresh the preview before exporting.") }
        guard let exporter = AVAssetExportSession(asset: item.asset, presetName: AVAssetExportPreset1280x720) else {
            throw MediaProblem("MP4 draft export is unavailable.")
        }
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".shepherdr-\(UUID()).mp4")
        defer { try? files.removeItem(at: temporary) }
        exporter.videoComposition = complete
        exporter.timeRange = range
        exporter.metadata = []
        exporter.outputURL = temporary
        exporter.outputFileType = .mp4
        try Task.checkCancellation()
        let cancel: @MainActor @Sendable () -> Void = { exporter.cancelExport() }
        await withTaskCancellationHandler {
            await withCheckedContinuation { completed in
                exporter.exportAsynchronously { completed.resume() }
            }
        } onCancel: { Task { @MainActor in cancel() } }
        try Task.checkCancellation()
        guard exporter.status == .completed else { throw exporter.error ?? MediaProblem("Cannot export this cut.") }
        let output = MediaFiles.avAsset(temporary)
        guard let track = try await output.loadTracks(withMediaType: .video).first,
              try await track.load(.timeRange).end >= range.duration - frameDuration else {
            throw MediaProblem("The encoded picture ended early. No draft was saved.")
        }
        guard !inputsChanged else { throw MediaProblem("A source changed during export. Refresh and try again.") }
        try Task.checkCancellation()
        // Someone else could have exported to the same name during a long encode.
        guard renamex_np(temporary.path, url.path, UInt32(RENAME_EXCL)) == 0 else {
            throw MediaProblem("Could not save this draft. Choose a new name in a writable folder.")
        }
    }
}
