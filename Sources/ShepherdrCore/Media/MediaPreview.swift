// The macOS 15 SDK lacks AVAssetTrack's Sendable annotation. Tracks stay on
// the main actor after loading, including during composition and export checks.
@preconcurrency import AVFoundation
import Darwin
import Foundation

/// One audition of a cut. Keep it alive while playing its item. Movies and sound
/// stay in place. Only stills and missing parts of shots need a private temporary movie.
@MainActor
public final class MediaPreview {
    public nonisolated static let frameDuration = PreviewStill.frameDuration

    /// A shot can start between draft frames. Navigating into its cell must never land
    /// in a neighbouring shot. A very short slot may have no sample on the draft grid.
    public nonisolated static func position(in span: MediaTimeline.Span, near point: MediaTime? = nil) -> MediaTime? {
        let rate = frameDuration.timescale
        let first = span.start.cmTime.convertScale(rate, method: .roundTowardPositiveInfinity)
        let after = span.end.cmTime.convertScale(rate, method: .roundTowardPositiveInfinity)
        guard first < after else { return nil }
        let wanted = point?.cmTime.convertScale(rate, method: .roundTowardZero) ?? first
        return MediaTime(min(max(first, wanted), after - frameDuration))
    }

    public let item: AVPlayerItem
    public let duration: MediaTime
    public let warnings: [String]
    private let stillsURL: URL?
    private let slates: [CMTimeRange]
    private let bed: (range: CMTimeRange, inPoint: CMTime)?
    private let audioCues: [CMTimeRange]
    private let inputs: Inputs
    let plan: MediaProject.Cut
    var root: URL { inputs.root }

    private init(item: AVPlayerItem, duration: CMTime, warnings: [String], stillsURL: URL?,
                 slates: [CMTimeRange], bed: (CMTimeRange, CMTime)?, inputs: Inputs, plan: MediaProject.Cut, audioCues: [CMTimeRange]) {
        self.audioCues = audioCues
        self.plan = plan
        self.item = item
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
    public func displayFrame(at position: MediaTime) async throws -> CGImage {
        guard position.isValid, position.cmTime < duration.cmTime, !inputsChanged else {
            throw MediaProblem("The preview frame is no longer available.")
        }
        let generator = AVAssetImageGenerator(asset: item.asset)
        generator.videoComposition = item.videoComposition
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

        init(root: URL, shots: [MediaShot], soundtrack: MediaTake?) {
            self.root = root
            let paths = Set((shots.map(\.selected) + [soundtrack]).compactMap { $0?.path })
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
        try Task.checkCancellation()
        guard root.isFileURL else { throw MediaProblem("Choose a local folder for the preview.") }
        let root = MediaFiles.canonicalRoot(root)
        let inputs = Inputs(root: root, shots: shots, soundtrack: soundtrack)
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
        let composite = !project.lyrics.isEmpty || shots.contains { $0.effects?.isEmpty == false }
        let timeline = MediaTimeline(shots)
        var duration = timeline.duration.cmTime

        func edit(_ range: CMTimeRange, track: AVCompositionTrack, transform: CGAffineTransform = .identity) {
            if composite {
                let span = timeline.span(at: MediaTime(range.start))
                edits.append(MediaInstruction(range: range, track: track.trackID, fit: transform,
                                              span: span, lyrics: project.lyrics, position: project.settings.lyricPosition))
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
            guard let take = shot.selected else {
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
                let unreadable = try await PreviewStill.write(stills, until: duration, to: url)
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
        for track in [pictures, holds, sound, music] where track.segments.isEmpty { composition.removeTrack(track) }
        let video = AVMutableVideoComposition()
        video.renderSize = PreviewStill.size
        video.frameDuration = PreviewStill.frameDuration
        // The intermediate stills track can default to Composite NTSC when a
        // paused frame is decoded, while the 720p MP4 defaults to Rec. 709.
        // Give the player, image generator and exporter the same SDR target.
        video.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        video.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        video.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        if composite { video.customVideoCompositorClass = MediaCompositor.self }
        video.instructions = edits
        let item = AVPlayerItem(asset: composition)
        item.videoComposition = video
        let preview = MediaPreview(item: item, duration: duration, warnings: warnings,
                                   stillsURL: stills.isEmpty ? nil : url, slates: slates, bed: bed, inputs: inputs, plan: project.cut, audioCues: audioCues)
        guard !preview.inputsChanged else { throw MediaProblem("The inputs changed during assembly. Refresh the preview.") }
        return preview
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
    public func export(to url: URL) async throws {
        let range = CMTimeRange(start: .zero, duration: duration.cmTime)
        let files = FileManager.default
        guard url.isFileURL, url.pathExtension.lowercased() == "mp4" else { throw MediaProblem("Choose an MP4 file.") }
        guard !files.fileExists(atPath: url.path) else { throw MediaProblem("Choose a new file name for the draft.") }
        guard !inputsChanged else { throw MediaProblem("A source changed. Refresh the preview before exporting.") }
        guard let exporter = AVAssetExportSession(asset: item.asset, presetName: AVAssetExportPreset1280x720) else {
            throw MediaProblem("MP4 draft export is unavailable.")
        }
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".shepherdr-\(UUID()).mp4")
        defer { try? files.removeItem(at: temporary) }
        exporter.videoComposition = item.videoComposition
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
              try await track.load(.timeRange).end >= range.duration - PreviewStill.frameDuration else {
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
