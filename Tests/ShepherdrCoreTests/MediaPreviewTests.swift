@preconcurrency import AVFoundation
import ImageIO
import Testing
@testable import ShepherdrCore

// Limit simultaneous AVFoundation exports on smaller, virtualized Mac runners.
@MainActor @Suite(.serialized)
struct MediaPreviewTests {
    // Use the same named space to create fixtures and read decoded frames.
    // Device RGB can differ between a display and a headless Mac.
    private func bitmap(_ width: Int, _ height: Int) throws -> CGContext {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        return try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue))
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    private func shot(_ path: String, _ seconds: Double, from: MediaTime = .zero) -> MediaShot {
        let take = MediaTake(path: path, inPoint: from)
        return MediaShot(title: path, duration: MediaTime(seconds: seconds), takes: [take], selectedID: take.id)
    }

    private func redImage(_ url: URL) throws {
        let canvas = try bitmap(16, 9)
        canvas.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: 16, height: 9))
        let file = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(file, try #require(canvas.makeImage()), nil)
        try #require(CGImageDestinationFinalize(file))
    }

    private func sound(_ url: URL) throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000))
        buffer.frameLength = buffer.frameCapacity
        let samples = try #require(buffer.floatChannelData)
        samples[0].initialize(repeating: 0.125, count: 48_000)
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
    }

    @Test func aGeneratedHoldCarriesItsColourSpaceBeforeComposition() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let image = root.appendingPathComponent("red.png")
        try redImage(image)
        let file = root.appendingPathComponent("hold.mov")
        let range = CMTimeRange(start: .zero, duration: CMTime(value: 15, timescale: 30))
        let hold = PreviewStill(range: range, label: "Red", image: image, card: nil)
        _ = try await PreviewStill.write([hold], until: range.end, frame: MediaClock.default.cmTime, to: file)
        // The exporter can inherit the source track's tags independently of the
        // composition. Check the actual writer output, before any playback.
        let asset = MediaFiles.avAsset(file)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let format = try #require(try await track.load(.formatDescriptions).first)
        func tag(_ key: CFString) -> String? {
            CMFormatDescriptionGetExtension(format, extensionKey: key) as? String
        }
        #expect(tag(kCMFormatDescriptionExtension_ColorPrimaries) == AVVideoColorPrimaries_ITU_R_709_2)
        #expect(tag(kCMFormatDescriptionExtension_TransferFunction) == AVVideoTransferFunction_ITU_R_709_2)
        #expect(tag(kCMFormatDescriptionExtension_YCbCrMatrix) == AVVideoYCbCrMatrix_ITU_R_709_2)
    }

    @Test func sourceTrimRotationAndFinalStillSurviveTheDraftExport() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try redImage(root.appendingPathComponent("red.png"))
        try await MediaSamplesTests().variableRateMovie(root.appendingPathComponent("portrait.mov"))
        let trim = MediaTime(value: 3_003, timescale: 30_000)
        let shots = [shot("red.png", 0.2), shot("portrait.mov", 0.5, from: trim), shot("red.png", 0.3)]
        let preview = try await MediaPreview.build(root: root, shots: shots, soundtrack: nil)
        #expect(preview.duration.cmTime == CMTime(value: 1, timescale: 1))
        #expect(!preview.showsSlate(at: MediaTime(seconds: 0.5002)))
        #expect(preview.showsSlate(at: MediaTime(seconds: 0.5003)))
        #expect(!preview.showsSlate(at: MediaTime(seconds: 0.7)))
        #expect(preview.warnings.count == 1)
        let rendered = try await preview.displayFrame(at: MediaTime(value: 3, timescale: 30))
        #expect(rendered.width == 1280 && rendered.height == 720)
        await #expect(throws: MediaProblem.self) { try await preview.displayFrame(at: preview.duration) }

        let video = try #require(preview.item.videoComposition)
        let edit = try #require(video.instructions.dropFirst().first as? AVVideoCompositionInstruction)
        let layer = try #require(edit.layerInstructions.first)
        var transform = CGAffineTransform.identity
        try #require(layer.getTransformRamp(for: edit.timeRange.start, start: &transform, end: nil, timeRange: nil))
        let displayed = CGRect(x: 0, y: 0, width: 128, height: 64).applying(transform)
        #expect(displayed == CGRect(x: 460, y: 0, width: 360, height: 720))
        let track = try #require(try await preview.item.asset.loadTracks(withMediaType: .video).first { $0.trackID == layer.trackID })
        let segment = try #require(try await track.load(.segments).first { !$0.isEmpty })
        #expect(segment.timeMapping.source.start == trim.cmTime)
        #expect(segment.timeMapping.target.start == MediaTime(seconds: 0.2).cmTime)

        let output = root.appendingPathComponent("draft.mp4")
        try await preview.export(to: output)
        let final = try await MediaSamples.frame(output, at: MediaTime(seconds: 0.95), maxSize: 64)
        #expect(final.width == 1280 && final.height == 720)
        let pixel = try bitmap(1, 1)
        pixel.draw(final.image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let bytes = try #require(pixel.data?.assumingMemoryBound(to: UInt8.self))
        let rgb = (red: bytes[0], green: bytes[1], blue: bytes[2])
        let paused = try sample(rendered)
        #expect(rgb.red > 220 && rgb.green < 30 && rgb.blue < 30,
                "Expected a red final hold. Decoded sRGB \(rgb), first paused hold \(paused)")
        // The first and last holds use the same picture. An implicit NTSC
        // profile on a paused hold can shift its colour relative to the MP4.
        let encoded = try sample(final.image)
        #expect(abs(paused.red - encoded.red) < 12 && abs(paused.green - encoded.green) < 12
                && abs(paused.blue - encoded.blue) < 12,
                "The paused hold \(paused) and encoded hold \(encoded) should match.")
        await #expect(throws: MediaProblem.self) { try await preview.export(to: output) }
    }

    @Test func aMusicBedReplacesClipSoundAndCanPlayWithoutPictures() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try sound(root.appendingPathComponent("source.wav"))
        try sound(root.appendingPathComponent("bed.wav"))
        let shots = [shot("source.wav", 0.5), shot("source.wav", 0.5)]
        let music = MediaTake(path: "bed.wav", inPoint: MediaTime(seconds: 0.25))
        let clips = try await MediaPreview.build(root: root, shots: shots, soundtrack: nil)
        let bed = try await MediaPreview.build(root: root, shots: shots, soundtrack: music)
        let alone = try await MediaPreview.build(root: root, shots: [], soundtrack: music)
        let original = try #require(try await clips.item.asset.loadTracks(withMediaType: .audio).first)
        #expect(try await original.load(.segments).count == 2)
        let soundtrack = try #require(try await bed.item.asset.loadTracks(withMediaType: .audio).first)
        let segments = try #require(try await soundtrack.load(.segments) as? [AVCompositionTrackSegment])
        #expect(segments.count == 1 && segments.first?.sourceURL?.lastPathComponent == "bed.wav")
        #expect(segments.first?.timeMapping.source.start == music.inPoint.cmTime)
        #expect(bed.duration.seconds == 1 && alone.duration.seconds == 0.75)
        #expect(bed.soundtrackTime(at: .zero)?.cmTime == music.inPoint.cmTime)
        #expect(bed.soundtrackTime(at: MediaTime(seconds: 0.5))?.cmTime == CMTime(value: 3, timescale: 4))
        #expect(bed.soundtrackTime(at: MediaTime(seconds: 0.75)) == nil)
        #expect(clips.soundtrackTime(at: .zero) == nil)
    }

    @Test func scenesAfterMusicEndStaySilentInThePreviewAndPresentation() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try sound(root.appendingPathComponent("song.wav"))
        try redImage(root.appendingPathComponent("still.png"))
        let a = shot("still.png", 1.15), b = shot("still.png", 0.25)
        let project = MediaProject(shots: [a, b], soundtrack: MediaTake(path: "song.wav"),
                                   settings: .init(playback: .presentation))
        let preview = try await MediaPreview.build(root: root, project: project)
        #expect(preview.warnings.isEmpty)
        #expect(preview.duration.seconds == 1.4 && preview.soundtrackTime(at: a.duration) == nil)
        let section = project.section(scenes: [b], start: a.duration, end: preview.duration)
        let scene = try await MediaPreview.build(root: root, project: section)
        #expect(scene.warnings.isEmpty && scene.duration.seconds == 0.25)
        #expect(try await scene.item.asset.loadTracks(withMediaType: .audio).isEmpty)
        let folder = root.appendingPathComponent("short-music")
        try await preview.exportPresentation(project, to: folder)
        let second = MediaFiles.avAsset(folder.appendingPathComponent("media/2.mp4"))
        #expect(try await second.loadTracks(withMediaType: .audio).isEmpty)
        #expect(abs(try await second.load(.duration).seconds - 0.25) < 0.04)
    }

    @Test func aCardTooTallToFitDoesNotSilentlyRenderBlank() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let card = MediaShot(title: "Long card", duration: MediaTime(seconds: 1), card: String(repeating: "line\n", count: 100))
        await #expect(throws: MediaProblem.self) {
            try await MediaPreview.build(root: root, shots: [card], soundtrack: nil)
        }
    }

    @Test func slatesPreserveUnavailableSlotsAndChangedInputsBlockExport() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("bad image".utf8).write(to: root.appendingPathComponent("invalid.png"))
        try Data("version https://git-lfs.github.com/spec/v1\n".utf8).write(to: root.appendingPathComponent("file.mov"))
        try redImage(root.appendingPathComponent("replaced.png"))
        var replaced = shot("replaced.png", 1)
        replaced.takes[0].sha256 = String(repeating: "0", count: 64)
        let shots = [shot("missing.mov", 1), shot("invalid.png", 1), shot("file.mov", 1), replaced,
                     MediaShot(title: "Unselected", duration: MediaTime(seconds: 1))]
        let preview = try await MediaPreview.build(root: root, shots: shots, soundtrack: nil)
        #expect(preview.duration.seconds == 5 && preview.warnings.count == shots.count)
        for i in shots.indices { #expect(preview.showsSlate(at: MediaTime(seconds: Double(i)))) }
        #expect(!preview.inputsChanged)
        try Data([1]).write(to: root.appendingPathComponent("missing.mov"))
        #expect(preview.inputsChanged)
        let output = root.appendingPathComponent("draft.mp4")
        await #expect(throws: MediaProblem.self) { try await preview.export(to: output) }
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }

    @Test func aSingleHoldCanSpanTheFullProjectClock() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let placeholder = MediaShot(title: "Full day", duration: MediaTime(seconds: 86_400))
        let preview = try await MediaPreview.build(root: root, shots: [placeholder], soundtrack: nil)
        #expect(try await preview.item.asset.load(.duration) == placeholder.duration.cmTime)
    }
}

extension MediaPreviewTests {
    /// Count white caption pixels and sample the centre independently of row orientation.
    private func sample(_ image: CGImage) throws -> (white: Int, red: Int, green: Int, blue: Int) {
        let w = 320, h = 180
        let canvas = try bitmap(w, h)
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let p = try #require(canvas.data?.assumingMemoryBound(to: UInt8.self))
        let whites = stride(from: 0, to: w * h * 4, by: 4).filter { p[$0] > 180 && p[$0 + 1] > 180 && p[$0 + 2] > 180 }
        let center = 4 * (w * (h / 2) + w / 2)
        return (whites.count, Int(p[center]), Int(p[center + 1]), Int(p[center + 2]))
    }

    @Test func timedWordsAndEffectsAreInBothPausedCompositionAndMovie() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try redImage(root.appendingPathComponent("red.png"))
        var clip = shot("red.png", 1)
        clip.effects = [.monochrome, .fadeIn, .fadeOut]
        let line = MediaLyric(start: MediaTime(seconds: 0.3), duration: MediaTime(seconds: 0.4), text: "UNA ÚLTIMA VEZ")
        let project = MediaProject(shots: [clip], lyrics: [line])
        let preview = try await MediaPreview.build(root: root, project: project)
        let first = try sample(try await preview.displayFrame(at: .zero))
        let mid = try sample(try await preview.displayFrame(at: MediaTime(value: 15, timescale: 30)))
        let after = try sample(try await preview.displayFrame(at: MediaTime(value: 21, timescale: 30)))
        #expect(first.white == 0 && first.red < 12)
        #expect(mid.white > 24 && mid.red > 30 && abs(mid.red - mid.green) < 9)
        #expect(after.white == 0 && after.red < mid.red)
        let output = root.appendingPathComponent("with-words.mp4")
        try await preview.export(to: output)
        let final = try sample(try await MediaSamples.frame(output, at: MediaTime(seconds: 0.5), maxSize: 640).image)
        #expect(final.white > 24 && abs(final.red - mid.red) < 18 && abs(final.red - final.green) < 12)
    }

    @Test func oneSongCanExtendAcrossScenesAndAReviewableBlackTailOrStopAtPictureEnd() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try sound(root.appendingPathComponent("bed.wav"))
        try sound(root.appendingPathComponent("clip.wav"))
        var clip = shot("clip.wav", 0.25)
        clip.clipAudio = .mix
        var silent = shot("clip.wav", 0.25)
        silent.clipAudio = .mute
        var project = MediaProject(shots: [clip, silent], soundtrack: MediaTake(path: "bed.wav", inPoint: MediaTime(seconds: 0.125)))
        let full = try await MediaPreview.build(root: root, project: project)
        let time = MediaTime(seconds: 0.75)
        #expect(full.duration.seconds == 0.875)
        #expect(full.showsSlate(at: time))
        #expect(full.soundtrackTime(at: time)?.seconds == 0.875)
        let tracks = try await full.item.asset.loadTracks(withMediaType: .audio)
        #expect(tracks.count == 2)
        var used = [Double]()
        for track in tracks {
            for segment in try await track.load(.segments) where !segment.isEmpty { used.append(segment.timeMapping.target.duration.seconds) }
        }
        #expect(used.sorted() == [0.25, 0.875])
        let black = try sample(try await full.displayFrame(at: MediaTime(value: 22, timescale: 30)))
        #expect(black.red < 10 && black.white == 0)
        project.settings.durationPolicy = .picture
        let short = try await MediaPreview.build(root: root, project: project)
        #expect(short.duration.seconds == 0.5)
        #expect(short.soundtrackTime(at: MediaTime(seconds: 0.5)) == nil)
        let muted = try await MediaPreview.build(root: root, shots: [silent], soundtrack: nil)
        #expect(try await muted.item.asset.loadTracks(withMediaType: .audio).isEmpty)
    }
}

extension MediaPreviewTests {
    @Test func offlineDeckHasRealStopsNoSpeakerNotesAndNoOverwrite() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try sound(root.appendingPathComponent("private-name.wav"))
        try redImage(root.appendingPathComponent("private-name.png"))
        var one = shot("private-name.png", 0.2)
        one.notes = "NEVER PUBLISH"
        one.advance = .auto
        let two = shot("private-name.png", 0.3)
        var three = shot("private-name.png", 0.5)
        three.effects = [.monochrome]
        let project = MediaProject(shots: [one, two, three], soundtrack: MediaTake(path: "private-name.wav"),
                                   settings: .init(title: "</script>NEVER PUBLISH", playback: .presentation),
                                   lyrics: [MediaLyric(start: MediaTime(seconds: 0.5), duration: MediaTime(seconds: 0.5),
                                                       text: "SECOND STEP")])
        let preview = try await MediaPreview.build(root: root, project: project)
        let deck = root.appendingPathComponent("show")
        var changes = [Int]()
        try await preview.exportPresentation(project, to: deck) { n, _ in changes.append(n) }
        #expect(changes == [1, 2])
        let html = try String(contentsOf: deck.appendingPathComponent("index.html"), encoding: .utf8)
        #expect(!html.contains("NEVER PUBLISH") && !html.contains("private-name") && html.contains("const total = 2"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: deck.appendingPathComponent("media").path).sorted() == ["1.mp4", "2.mp4"])
        for n in 1...2 {
            let url = deck.appendingPathComponent("media/\(n).mp4")
            let asset = MediaFiles.avAsset(url)
            #expect(abs(try await asset.load(.duration).seconds - 0.5) < 0.04)
            #expect(try await asset.loadTracks(withMediaType: .audio).count == 1)
            let pixel = try sample(try await MediaSamples.frame(url, at: MediaTime(seconds: 0.3), maxSize: 640).image)
            if n == 1 {
                #expect(pixel.red > 200 && pixel.green < 30 && pixel.blue < 30 && pixel.white == 0,
                        "Expected red without captions in step one. Decoded sRGB \(pixel)")
            } else {
                #expect(pixel.white > 24 && abs(pixel.red - pixel.green) < 10)
            }
        }
        await #expect(throws: MediaProblem.self) { try await preview.exportPresentation(project, to: deck) }
        var changed = project
        changed.lyrics.removeAll()
        let other = root.appendingPathComponent("stale")
        await #expect(throws: MediaProblem.self) { try await preview.exportPresentation(changed, to: other) }
        #expect(!FileManager.default.fileExists(atPath: other.path))
    }
}

extension MediaPreviewTests {
    @Test func embeddedPresentationIsSelfContainedAndDoesNotIncludeTheProject() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try sound(root.appendingPathComponent("private-name.wav"))
        let shots = ["One", "Two"].map {
            MediaShot(title: "Private title", notes: "</script>DO NOT SHARE",
                      duration: MediaTime(seconds: 0.5), card: $0)
        }
        let board = MediaProject(shots: shots, soundtrack: MediaTake(path: "private-name.wav"),
                                 settings: .init(title: "Private title", playback: .presentation))
        let preview = try await MediaPreview.build(root: root, project: board)
        let file = root.appendingPathComponent("talk.html")
        try await preview.exportPresentation(board, to: file, format: .singleHTML)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == ["private-name.wav", "talk.html"])
        let html = try String(contentsOf: file, encoding: .utf8)
        #expect(html.contains("const embedded = true") && html.contains("media-src blob:;"))
        #expect(!html.contains("DO NOT SHARE") && !html.contains("Private title") && !html.contains("private-name"))
        for i in 1...2 {
            let tag = #"<script type="application/octet-stream" id="clip-\#(i)">"#
            let start = try #require(html.range(of: tag)).upperBound
            let end = try #require(html[start...].range(of: "</script>")).lowerBound
            let bytes = try #require(Data(base64Encoded: String(html[start..<end])))
            let decoded = root.appendingPathComponent("decoded-\(i).mp4")
            try bytes.write(to: decoded)
            let asset = MediaFiles.avAsset(decoded)
            #expect(try await asset.loadTracks(withMediaType: .audio).count == 1)
            #expect(try await asset.loadTracks(withMediaType: .video).count == 1)
            #expect(abs(try await asset.load(.duration).seconds - 0.5) < 0.04)
        }
        await #expect(throws: MediaProblem.self) { try await preview.exportPresentation(board, to: file, format: .singleHTML) }
        let other = root.appendingPathComponent("not-html.mov")
        await #expect(throws: MediaProblem.self) { try await preview.exportPresentation(board, to: other, format: .singleHTML) }
        #expect(!FileManager.default.fileExists(atPath: other.path))
    }

    @Test func fractionalSpeakerBoundariesNeverFlashTheOutgoingCard() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try sound(root.appendingPathComponent("music.wav"))
        let a = MediaShot(number: "A", title: "Intro", duration: MediaTime(value: 28_003, timescale: 44_100), card: "")
        let b = MediaShot(number: "B", title: "Reveal", duration: MediaTime(seconds: 0.25), card: "AT LOCAL ZERO")
        let board = MediaProject(shots: [a, b], soundtrack: MediaTake(path: "music.wav"),
                                 settings: .init(playback: .presentation))
        let preview = try await MediaPreview.build(root: root, project: board)
        let deck = root.appendingPathComponent("steps")
        try await preview.exportPresentation(board, to: deck)
        for i in 1...3 {
            let url = deck.appendingPathComponent("media/\(i).mp4")
            let first = try await MediaSamples.frame(url, at: .zero, maxSize: 640)
            let colors = try sample(first.image)
            if i == 2 { #expect(colors.white > 24) } else { #expect(colors.white == 0) }
        }
        let piece = board.section(scenes: [b], start: a.duration, end: MediaTime(seconds: 0.88499))
        #expect(piece.soundtrack?.inPoint.cmTime == a.duration.cmTime)
    }
}
