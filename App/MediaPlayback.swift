// Keep loaded AVAssetTracks on the main actor, including with the macOS 15 SDK.
@preconcurrency import AVFoundation
import AudioToolbox
import Observation
import ShepherdrCore

/// One side of a comparison. A displayed still carries the decoder's actual presentation
/// time. Never use a slider estimate as the identity of a video frame.
@MainActor @Observable
final class MediaSource {
    let take: MediaTake
    let kind: MediaKind?
    private(set) var url: URL?
    private(set) var stamp: MediaFiles.Stamp?
    private(set) var verifiedSHA256: String?
    private(set) var player: AVPlayer?
    private(set) var duration: MediaTime = .zero
    private(set) var frame: MediaFrame?
    private(set) var peaks = [Float]()
    private(set) var sampleRate: Int32?
    private(set) var loading = true
    private(set) var decoding = false
    private(set) var error: String?
    @ObservationIgnored private var peaksTask: Task<Void, Never>?

    init(_ take: MediaTake) {
        self.take = take
        kind = MediaKind.detect(take.path)
    }

    var changed: Bool { url.map { MediaFiles.Stamp($0) != stamp } ?? false }
    var isEvidence: Bool { take.path.hasPrefix("storyboard/frames/") }

    func load(in root: URL) async throws {
        defer { loading = false }
        let before = MediaFiles.resolve(take.path, in: root).flatMap(MediaFiles.Stamp.init)
        let url = try await MediaFiles.verified(take, in: root)
        try Task.checkCancellation()
        self.url = url
        stamp = before
        guard before != nil, !changed else { throw MediaProblem("The file changed while opening. Refresh to try again.") }
        verifiedSHA256 = take.sha256
        if kind == .image {
            frame = try await MediaSamples.frame(url, at: .zero, maxSize: 4096)
            return
        }
        let asset = MediaFiles.avAsset(url)
        let length = try await asset.load(.duration)
        guard length.isNumeric, length > .zero, try await asset.load(.isPlayable) else {
            throw MediaProblem("This file can’t play here. Try a local proxy.")
        }
        duration = MediaTime(length)
        if kind == .audio {
            guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
                throw MediaProblem("No audio track in this file.")
            }
            if let format = try await track.load(.formatDescriptions).first,
               let rate = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee.mSampleRate,
               let value = Int32(exactly: rate), value > 0 { sampleRate = value }
            peaksTask = Task { [weak self] in
                let samples = try? await MediaSamples.waveform(url, bins: 1600)
                guard !Task.isCancelled else { return }
                self?.peaks = Self.displayPeaks(samples ?? [])
            }
        }
        try Task.checkCancellation()
        player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
    }

    func close() {
        peaksTask?.cancel()
        player?.pause()
    }

    @ObservationIgnored private var silentOutput = false

    /// A muted player can still wait for the output device. Refer to just the original
    /// picture track for silent playback. Frame inspection always uses the source file.
    func prepareOutput(pictureOnly: Bool, muted: Bool) async throws {
        guard kind == .video, let url, silentOutput != pictureOnly else { return }
        let asset = MediaFiles.avAsset(url)
        let item: AVPlayerItem
        if pictureOnly {
            let video = AVMutableComposition()
            guard let source = try await asset.loadTracks(withMediaType: .video).first,
                  let track = video.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw MediaProblem("Picture-only playback is unavailable for this clip.") }
            let (range, transform) = try await source.load(.timeRange, .preferredTransform)
            try track.insertTimeRange(range, of: source, at: range.start)
            track.preferredTransform = transform
            item = AVPlayerItem(asset: video)
        } else {
            item = AVPlayerItem(asset: asset)
        }
        try Task.checkCancellation()
        guard !changed else { throw MediaProblem("The source changed. Refresh before playing.") }
        player = AVPlayer(playerItem: item)
        player?.isMuted = muted
        silentOutput = pictureOnly
    }

    /// Scale once per source, never per visible shot. Quiet material should still show
    /// its rhythm on a 19-point filmstrip. This has no effect on playback gain.
    static func displayPeaks(_ samples: [Float]) -> [Float] {
        guard let peak = samples.max(), peak > 0 else { return samples }
        return samples.map { $0 / peak }
    }

    func invalidateFrame() {
        guard kind == .video else { return }
        frame = nil
        decoding = true
    }

    func position(_ position: MediaTime) -> MediaTime {
        var time = min(max(position.cmTime, .zero), duration.cmTime)
        if let sampleRate { time = time.convertScale(sampleRate, method: .roundHalfAwayFromZero) }
        return MediaTime(time)
    }

    /// The caller cancels an older decode when the scrubber moves. Don't let it publish
    /// either pixels or an error over the new frame.
    func inspect(_ time: MediaTime, step: Int = 0) async throws -> MediaTime {
        guard let url else { throw MediaProblem("The source is unavailable.") }
        guard !changed else { throw MediaProblem("The source changed. Refresh to open the new revision.") }
        guard kind != .image else { return .zero }
        let point = position(time)
        var actual = point
        if kind == .video {
            invalidateFrame()
            defer { if !Task.isCancelled { decoding = false } }
            let sample = try await MediaSamples.frame(url, at: point, maxSize: 2560, step: step)
            try Task.checkCancellation()
            guard !changed else { throw MediaProblem("The source changed during inspection. Refresh to try again.") }
            actual = sample.time
            frame = sample
        }
        error = nil
        player?.seek(to: actual.cmTime, toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: { _ in })
        return actual
    }

    func fail(_ message: String) {
        error = message
        loading = false
        decoding = false
    }

    func pinned() async throws -> MediaTake {
        guard !isEvidence else { throw MediaProblem("Open the original to edit or review this source.") }
        guard let url, !loading, error == nil, !changed else { throw MediaProblem("Source unavailable. Refresh before using this version.") }
        var result = take
        result.sha256 = try await MediaFiles.digest(url)
        guard !changed, take.sha256 == nil || result.sha256 == take.sha256 else {
            throw MediaProblem("Source changed while hashing. Refresh and retry.")
        }
        verifiedSHA256 = result.sha256
        return result
    }
}

@MainActor @Observable
final class MediaPlayback {
    private(set) var a: MediaSource?
    private(set) var b: MediaSource?
    private(set) var isCut = false
    private(set) var preview: MediaPreview?
    private(set) var built: MediaProject.Cut?
    private(set) var building = false
    private(set) var cutProblem: String?
    private(set) var stale = false
    /// The picture without graphics or captions, to compare. Only the view changes: reviews and
    /// exports keep the complete cut.
    var showsClean = false {
        didSet { if showsClean != oldValue { applyClean() } }
    }
    /// One frame of the film on screen, or of a draft while there is none.
    var cutFrame: CMTime { preview?.frameDuration ?? MediaClock.default.cmTime }
    private(set) var current = MediaTime.zero
    private(set) var playing = false
    private(set) var seeking = false
    private(set) var pictureOnly = false
    private(set) var waitingForPlayback = false
    var playbackIssue: String?
    private(set) var start: MediaTime?
    private(set) var end: MediaTime?
    var loop = false {
        didSet { player?.currentItem?.forwardPlaybackEndTime = loop ? end?.cmTime ?? .invalid : .invalid }
    }
    var region: MediaRegion?
    var listenB = false {
        didSet {
            a?.player?.isMuted = listenB
            b?.player?.isMuted = !listenB
        }
    }

    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var compareTask: Task<Void, Never>?
    @ObservationIgnored private var frameTask: Task<Void, Never>?
    @ObservationIgnored private var syncTask: Task<Void, Never>?
    @ObservationIgnored private var buildTask: Task<Void, Never>?
    @ObservationIgnored private var playTask: Task<Void, Never>?
    @ObservationIgnored private var failureTasks: [Task<Void, Never>] = []
    private var cutPlayer: AVPlayer?
    @ObservationIgnored private var reachedEnd = false
    @ObservationIgnored private var pendingFrames = 0
    @ObservationIgnored private var settleTask: Task<Void, Never>?
    private(set) var compareOffset = CMTime.zero
    /// Off, A moves alone and B stays on its frame. Playing always runs both.
    var linked = true
    /// Where B goes once A confirms its own sample, whatever the distance between them.
    private var heldB: MediaTime?
    private(set) var steps: [MediaStep] = []
    private(set) var holding = false
    var stepIndex: Int? {
        guard isCut, !steps.isEmpty else { return nil }
        return steps.firstIndex { current.cmTime < $0.end.cmTime } ?? steps.count - 1
    }

    private func transport(_ project: MediaProject) {
        steps = project.settings.playback == .presentation ? project.steps(through: duration) : []
        holding = false
    }

    func goToStep(_ index: Int, playImmediately: Bool) {
        guard isCut, !stale, !building, steps.indices.contains(index) else { return }
        let start = MediaClock.snap(steps[index].start.cmTime, to: cutFrame, up: true)
        guard start < steps[index].end.cmTime else {
            playbackIssue = "This step has no preview frame. Extend its duration or use automatic advance."
            return
        }
        seek(steps[index].start) { [weak self] in if playImmediately { self?.play() } }
    }

    func nextStep() {
        guard let index = stepIndex else { return }
        if index + 1 < steps.count { goToStep(index + 1, playImmediately: true) }
        else if holding { goToStep(0, playImmediately: true) }
    }


    var player: AVPlayer? { isCut ? cutPlayer : a?.player }
    var duration: MediaTime { (isCut ? preview?.duration : a?.duration) ?? .zero }
    var canStep: Bool { !isCut && a?.kind == .video && a?.url != nil && a?.loading == false && !seeking }
    var canInspectCut: Bool { isCut && !playing && !seeking && !building && !stale && preview != nil && cutProblem == nil }
    var canMark: Bool {
        guard !isCut, !playing, !seeking, let a, !a.loading, !a.decoding, !a.isEvidence, a.error == nil else { return false }
        return a.kind == .audio ? a.position(current) == current : a.frame?.time == current
    }
    var canReview: Bool {
        guard canMark, let a else { return false }
        return a.kind != .audio || current.cmTime < a.duration.cmTime || end != nil
    }

    var comparisonTime: MediaTime { heldB ?? MediaTime(current.cmTime + compareOffset) }
    var unmatched: Bool {
        guard let b, b.kind != .image, b.duration.value > 0 else { return false }
        return comparisonTime.value < 0 || comparisonTime.cmTime >= b.duration.cmTime
    }

    func reset() {
        stop()
        closeSources()
        buildTask?.cancel()
        cutPlayer = nil
        preview = nil
        built = nil
        isCut = false
        building = false
        pictureOnly = false
        cutProblem = nil
        stale = false
        current = .zero
    }

    private func closeSources() {
        settleTask?.cancel()
        pendingFrames = 0
        stopWatchingPlayback()
        playbackIssue = nil
        steps = []
        holding = false
        reachedEnd = false
        seeking = false
        loadTask?.cancel()
        frameTask?.cancel()
        compare(nil)
        a?.close()
        a = nil
        clearMarks()
    }

    func open(_ take: MediaTake?, in root: URL, at position: MediaTime? = nil, note: MediaReview? = nil,
              onReady: (() -> Void)? = nil) {
        stop()
        closeSources()
        isCut = false
        current = .zero
        guard let take else { return }
        current = position ?? take.inPoint
        let source = MediaSource(take)
        a = source
        seeking = true
        loadTask = Task {
            do {
                try await source.load(in: root)
                try Task.checkCancellation()
                let time = try await source.inspect(position ?? take.inPoint)
                try Task.checkCancellation()
                current = time
                if let note {
                    guard time.cmTime == note.time.cmTime,
                          note.end.map({ $0.cmTime <= source.duration.cmTime }) != false else {
                        throw MediaProblem("The reviewed position could not be verified.")
                    }
                    if let region = note.region,
                       region.imageWidth != source.frame?.width || region.imageHeight != source.frame?.height {
                        throw MediaProblem("The saved box doesn’t match this picture’s dimensions.")
                    }
                    region = note.region
                    if let until = note.end { start = time; end = until }
                }
                seeking = false
                syncComparison()
                onReady?()
            } catch {
                if !Task.isCancelled {
                    source.fail(error.localizedDescription)
                    seeking = false
                    syncComparison()
                }
            }
        }
    }

    func compare(_ take: MediaTake?, in root: URL? = nil, offset: CMTime? = nil, at position: MediaTime? = nil,
                 linked: Bool = true) {
        compareTask?.cancel()
        syncTask?.cancel()
        b?.close()
        b = nil
        listenB = false
        compareOffset = .zero
        heldB = nil
        self.linked = linked
        guard let root, let take, let a else { return }
        compareOffset = offset ?? (take.inPoint.cmTime - a.take.inPoint.cmTime)
        pause()
        heldB = position
        let other = MediaSource(take)
        b = other
        compareTask = Task {
            do {
                try await other.load(in: root)
                try Task.checkCancellation()
                other.player?.isMuted = !listenB
                // If B wins the load race, A still has to confirm its real sample.
                if !seeking { syncComparison() }
            } catch {
                if !Task.isCancelled { other.fail(error.localizedDescription) }
            }
        }
    }

    private func syncComparison() {
        guard let b, !b.loading, b.url != nil else { return }
        syncTask?.cancel()
        if let heldB {
            compareOffset = heldB.cmTime - current.cmTime
            self.heldB = nil
            if b.frame != nil && !b.decoding { return }
        }
        let point = comparisonTime
        guard !unmatched else { return }
        syncTask = Task {
            do { _ = try await b.inspect(point) }
            catch { if !Task.isCancelled { b.fail(error.localizedDescription) } }
        }
    }

    /// Slide B on its own. The new distance from A stays while both are linked.
    func moveB(to position: MediaTime) {
        guard !isCut, let b, !b.loading, b.error == nil, b.duration.value > 0 else { return }
        pause()
        let last = b.duration.cmTime - CMTime(value: 1, timescale: 600)
        heldB = MediaTime(max(.zero, min(position.cmTime, last)))
        b.invalidateFrame()
        if !seeking { syncComparison() }
    }

    func stepB(_ frames: Int) {
        guard !isCut, frames != 0, let b, !b.loading, b.error == nil else { return }
        guard abs(frames) == 1, !playing, !seeking, !b.decoding, let shown = b.frame else {
            let unit = b.kind == .audio ? CMTime(value: 1, timescale: 10) : cutFrame
            moveB(to: MediaTime(comparisonTime.cmTime + CMTimeMultiply(unit, multiplier: Int32(clamping: frames))))
            return
        }
        syncTask?.cancel()
        syncTask = Task {
            do {
                let actual = try await b.inspect(shown.time, step: frames)
                try Task.checkCancellation()
                compareOffset = actual.cmTime - current.cmTime
            } catch { if !Task.isCancelled { b.fail(error.localizedDescription) } }
        }
    }

    func place(a position: MediaTime, b other: MediaTime, linked: Bool) {
        guard !isCut, a?.loading == false, let b else { return }
        self.linked = linked
        stop()
        heldB = other
        b.invalidateFrame()
        seek(position)
    }

    /// Reuse an unchanged composition when moving between a source and its cut. While a new
    /// one builds the previous composition remains available, visibly marked as stale.
    func cut(_ project: MediaProject, root: URL, at position: MediaTime, rebuild: Bool = false) {
        stop()
        closeSources()
        isCut = true
        buildTask?.cancel()
        let plan = project.cut
        cutProblem = nil
        if !rebuild, let preview, built == plan, !preview.inputsChanged {
            building = false
            stale = false
            if cutPlayer == nil { setCutOutput(preview) }
            transport(project)
            seek(position)
            return
        }
        building = true
        stale = true
        buildTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(90))
                let result = try await MediaPreview.build(root: root, project: project)
                try Task.checkCancellation()
                guard !result.inputsChanged else { throw MediaProblem("Inputs changed during preview. Rebuild the draft.") }
                cutPlayer?.pause()
                if pictureOnly { setCutOutput(result) }
                else { cutPlayer = AVPlayer(playerItem: result.item) }
                preview = result
                applyClean()
                built = plan
                building = false
                stale = false
                if isCut { transport(project); seek(position) }
            } catch {
                if !Task.isCancelled {
                    building = false
                    cutProblem = error.localizedDescription
                }
            }
        }
    }

    func checkSources() {
        if let preview, !stale, preview.inputsChanged { stale = true }
        for source in [a, b].compactMap({ $0 }) where source.changed && source.error == nil {
            stop()
            source.fail("File changed on disk. Refresh to inspect the new revision.")
        }
        if !playing && (player?.status == .failed || player?.currentItem?.status == .failed) {
            stop()
            if isCut { cutProblem = "The draft couldn’t play." }
            else { a?.fail("The file couldn’t play. Try a local proxy.") }
        }
    }

    func seek(_ position: MediaTime, step: Int = 0, onArrival: (() -> Void)? = nil) {
        guard isCut || a?.loading == false else { return }
        let wasPlaying = playing
        if !linked, b != nil, heldB == nil { heldB = comparisonTime }
        stop()
        holding = false
        reachedEnd = false
        loadTask?.cancel()
        region = nil
        current = MediaTime(min(max(position.cmTime, .zero), duration.cmTime))
        frameTask?.cancel()
        if isCut, let cutPlayer {
            // Snap the draft ruler to its own frame grid. Source review always decodes
            // again on the original clock before allowing a mark.
            // A speaker cue can start between draft frames. Seek the player to the exact
            // boundary for audio, but inspect the first picture belonging to this step.
            let boundary = stepIndex.map { steps[$0].start }
            let requested = current
            if current.cmTime < duration.cmTime {
                let frame = MediaClock.snap(current.cmTime, to: cutFrame)
                if let boundary, frame < boundary.cmTime {
                    current = MediaTime(MediaClock.snap(boundary.cmTime, to: cutFrame, up: true))
                } else {
                    current = MediaTime(frame)
                }
            }
            seeking = true
            let time = requested.cmTime == boundary?.cmTime ? requested : current
            cutPlayer.currentItem?.forwardPlaybackEndTime = .invalid
            frameTask = Task {
                let arrived = await cutPlayer.seek(to: time.cmTime, toleranceBefore: .zero, toleranceAfter: .zero)
                guard !Task.isCancelled else { return }
                seeking = false
                if arrived { onArrival?() }
                else { cutProblem = "The player couldn’t confirm this draft position." }
            }
        } else if let a, !a.loading {
            syncTask?.cancel()
            if heldB == nil || wasPlaying { b?.invalidateFrame() }
            seeking = true
            let time = current
            frameTask = Task {
                defer {
                    if !Task.isCancelled {
                        seeking = false
                        syncComparison()
                        if a.error == nil { onArrival?() }
                    }
                }
                do {
                    let actual = try await a.inspect(time, step: step)
                    try Task.checkCancellation()
                    current = actual
                } catch {
                    if !Task.isCancelled { a.fail(error.localizedDescription) }
                }
            }
        }
    }

    /// Move by frames of the cut or the source, or tenths of a second of a sound. Steps that
    /// arrive while a frame is decoding add up, so a fast wheel never loses or queues any.
    func step(frames: Int) {
        guard frames != 0, player != nil else { return }
        if seeking {
            pendingFrames += frames
            settle()
            return
        }
        if playing { pause(); pendingFrames += frames; settle(); return }
        move(frames)
    }

    private func move(_ frames: Int) {
        let arrived: () -> Void = { [weak self] in self?.settle() }
        if !isCut && a?.kind == .video {
            // A source decodes one neighbour at a time. A longer jump lands by time.
            guard canStep else { return }
            if abs(frames) == 1 { seek(current, step: frames, onArrival: arrived) }
            else { seek(MediaTime(current.cmTime + CMTimeMultiply(cutFrame, multiplier: Int32(clamping: frames))), onArrival: arrived) }
        } else {
            let unit = isCut ? cutFrame : CMTime(value: 1, timescale: 10)
            var target = current.cmTime + CMTimeMultiply(unit, multiplier: Int32(clamping: frames))
            if isCut { target = min(target, duration.cmTime - unit) }
            seek(MediaTime(max(.zero, target)), onArrival: arrived)
        }
    }

    private func settle() {
        settleTask?.cancel()
        settleTask = Task { [weak self] in
            while let self, seeking {
                do { try await Task.sleep(for: .milliseconds(8)) } catch { return }
            }
            guard let self, !Task.isCancelled, pendingFrames != 0 else { return }
            let frames = pendingFrames
            pendingFrames = 0
            move(frames)
        }
    }

    func markIn() {
        guard canMark, current.cmTime < duration.cmTime else { return }
        start = current
        end = nil
        loop = false
        region = nil
    }

    func markOut(atEnd: Bool = false) {
        let out = atEnd ? duration : current
        guard canMark, let start, out.cmTime > start.cmTime else { return }
        end = out
        region = nil
        seek(start)
    }

    func clearMarks() {
        region = nil
        start = nil
        end = nil
        loop = false
    }

    func toggle() {
        if playing { pause() } else if holding { nextStep() } else { play() }
    }

    // An audio track can hold up the whole item before it becomes ready, even if
    // muted. Strip it from a copy of the edit list, leaving the export plan intact.
    private func setCutOutput(_ preview: MediaPreview) {
        let item: AVPlayerItem
        if pictureOnly {
            guard let copy = preview.item.asset.mutableCopy() as? AVMutableComposition else {
                cutPlayer = nil
                cutProblem = "Couldn’t prepare picture-only playback."
                return
            }
            for track in copy.tracks where track.mediaType == .audio { copy.removeTrack(track) }
            item = AVPlayerItem(asset: copy)
        } else {
            item = AVPlayerItem(asset: preview.item.asset)
        }
        item.videoComposition = preview.item.videoComposition
        cutPlayer = AVPlayer(playerItem: item)
        applyClean()
    }

    private func applyClean() {
        guard let preview, let item = cutPlayer?.currentItem, let clean = preview.clean else { return }
        item.videoComposition = showsClean ? clean : preview.complete
    }

    func toggleSound() {
        pictureOnly.toggle()
        playbackIssue = nil
        if isCut, let preview {
            stop()
            stopWatchingPlayback()
            setCutOutput(preview)
            seek(current)
        } else {
            // Recreate the cached cut with the same setting on the next visit.
            cutPlayer = nil
            stopWatchingPlayback()
            pause()
        }
    }

    private func stopWatchingPlayback() {
        for task in failureTasks { task.cancel() }
        failureTasks.removeAll()
    }

    /// An output failure can leave both the item and player at readyToPlay. The end
    /// notification carries the error that distinguishes this from a natural stop.
    private func watchPlayback(_ items: [AVPlayerItem]) {
        stopWatchingPlayback()
        failureTasks = items.map { item in
            let failures = NotificationCenter.default.notifications(named: AVPlayerItem.failedToPlayToEndTimeNotification,
                                                                     object: item)
            return Task { [weak self] in
                for await audioFailed in failures.map({ event in
                    let error = event.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError
                    let cause = error?.userInfo[NSUnderlyingErrorKey] as? NSError ?? error
                    return cause?.domain == NSOSStatusErrorDomain && cause?.code == Int(kAudioQueueErr_CannotStart)
                }) {
                    guard !Task.isCancelled, let self else { return }
                    pause()
                    reachedEnd = false
                    playbackIssue = audioFailed
                        ? "macOS couldn’t start audio. Check the output device or use the speaker button to play pictures only."
                        : "Playback stopped unexpectedly. Refresh or try a local proxy."
                    return
                }
            }
        }
    }

    func pause() {
        guard playing else { return }
        seek(current)
    }

    private func stop() {
        playTask?.cancel()
        player?.pause()
        b?.player?.pause()
        playing = false
        waitingForPlayback = false
    }

    private func play() {
        checkSources()
        guard player != nil, duration.value > 0, !seeking, a?.error == nil, b?.loading != true,
              !isCut || (!stale && cutProblem == nil) else { return }
        guard !pictureOnly || a?.kind != .audio else {
            playbackIssue = "Sound is off. Use the speaker button to play this audio track."
            return
        }
        playbackIssue = nil
        stopWatchingPlayback()
        frameTask?.cancel()
        syncTask?.cancel()
        region = nil
        let restart = reachedEnd || current.cmTime >= duration.cmTime ||
            (loop && (current.cmTime >= (end ?? duration).cmTime || current.cmTime < (start ?? .zero).cmTime))
        if restart {
            current = loop ? start ?? .zero : .zero
        }
        reachedEnd = false
        playing = true
        playTask = Task {
            do {
                try Task.checkCancellation()
                try await a?.prepareOutput(pictureOnly: pictureOnly, muted: listenB)
                try await b?.prepareOutput(pictureOnly: pictureOnly, muted: !listenB)
            } catch {
                if !Task.isCancelled {
                    pause()
                    playbackIssue = error.localizedDescription
                }
                return
            }
            guard !Task.isCancelled, let player else { return }
            watchPlayback([player.currentItem, comparisonPlayer?.currentItem].compactMap { $0 })
            let stopTime = stepIndex.map { steps[$0].end.cmTime }
            player.currentItem?.forwardPlaybackEndTime = stopTime ?? (loop ? end?.cmTime ?? .invalid : .invalid)
            var next = current
            // A paused cut has already awaited an exact seek. A source may still
            // be positioning its player underneath the independently decoded frame.
            var needsSeek = !isCut || restart
            repeat {
                await playPass(player, from: next, needsSeek: needsSeek, until: stopTime)
                guard !Task.isCancelled else { return }
                player.pause()
                b?.player?.pause()
                next = start ?? .zero
                needsSeek = true
            } while loop && !Task.isCancelled
            if let stopTime, !Task.isCancelled {
                // Freeze the last visible outgoing sample, not the incoming scene's first frame.
                let after = MediaClock.snap(stopTime, to: cutFrame, up: true)
                seek(MediaTime(max(.zero, after - cutFrame)))
                holding = true
            } else if !Task.isCancelled {
                seek(duration)
                // A video pauses on its last real sample, whose PTS is before duration.
                // The next Play should restart, even though the decoded clock moved back.
                reachedEnd = true
            }
        }
    }

    private var comparisonPlayer: AVPlayer? {
        pictureOnly && b?.kind == .audio ? nil : b?.player
    }

    /// Pulling currentTime or timeControlStatus from the main actor can stall the entire
    /// window during audio output negotiation. Follow actual presentation updates instead.
    private func playPass(_ player: AVPlayer, from time: MediaTime, needsSeek: Bool, until stopTime: CMTime?) async {
        guard let item = player.currentItem else { return }
        current = time
        waitingForPlayback = false
        let startup = Task {
            do { try await Task.sleep(for: .milliseconds(1200)) } catch { return }
            if playing && current.cmTime == time.cmTime { waitingForPlayback = true }
        }
        defer { startup.cancel() }
        if needsSeek {
            let arrived = await player.seek(to: time.cmTime, toleranceBefore: .zero, toleranceAfter: .zero)
            guard !Task.isCancelled else { return }
            guard arrived else {
                pause()
                playbackIssue = "The player couldn’t confirm this position. Try seeking again."
                return
            }
        }
        if let b, let other = comparisonPlayer {
            let arrived = await other.seek(to: b.position(comparisonTime).cmTime, toleranceBefore: .zero, toleranceAfter: .zero)
            guard !Task.isCancelled else { return }
            guard arrived else {
                pause()
                playbackIssue = "Couldn’t synchronize B. Try seeking again or close the comparison."
                return
            }
        }
        let (ticks, stream) = AsyncStream<CMTime>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let clock = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 60), queue: .main) {
            stream.yield($0)
        }
        let done = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                                                          object: item, queue: nil) { _ in stream.finish() }
        defer {
            NotificationCenter.default.removeObserver(done)
            player.removeTimeObserver(clock)
            stream.finish()
        }
        player.play()
        var waitingForB = time.cmTime + compareOffset < .zero
        if !waitingForB { comparisonPlayer?.play() }
        for await stamp in ticks {
            guard !Task.isCancelled else { return }
            guard stamp.isNumeric else { continue }
            if let stopTime, stamp >= stopTime { return }
            current = MediaTime(stamp)
            if waitingForPlayback && stamp != time.cmTime { waitingForPlayback = false }
            if waitingForB, comparisonTime.value >= 0, let other = comparisonPlayer {
                waitingForB = false
                other.seek(to: comparisonTime.cmTime, toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: { _ in })
                other.play()
            }
            if stamp >= (loop ? end ?? duration : duration).cmTime { return }
        }
    }
}
