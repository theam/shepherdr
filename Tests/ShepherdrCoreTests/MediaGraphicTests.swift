@preconcurrency import AVFoundation
import CoreImage
import ImageIO
import Testing
@testable import ShepherdrCore

/// Every frame of the test graphic carries its own number in squares, so a picture says
/// which source frame it shows.
@MainActor @Suite(.serialized)
struct MediaGraphicTests {
    nonisolated static let film = CMTime(value: 1, timescale: 24)
    private nonisolated static let cell = 48

    private func frame(_ number: Int, _ rate: CMTime = film) -> MediaTime {
        MediaTime(value: Int64(number) * rate.value, timescale: rate.timescale)
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    private func still(_ url: URL, _ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.itur_709))
        let context = try #require(CGContext(data: nil, width: 1280, height: 720, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(try #require(CGColor(colorSpace: space, components: [red, green, blue, 1])))
        context.fill(CGRect(x: 0, y: 0, width: 1280, height: 720))
        let file = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(file, try #require(context.makeImage()), nil)
        try #require(CGImageDestinationFinalize(file))
    }

    /// Straight alpha, no sound. One square is half transparent.
    nonisolated static func movie(_ url: URL, frames: Int, rate: CMTime = film, codec: AVVideoCodecType = .proRes4444, width: Int = 1280, height: Int = 720) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: codec, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]
        ])
        writer.movieTimeScale = rate.timescale
        input.mediaTimeScale = rate.timescale
        let pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height
        ])
        writer.add(input)
        try #require(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for number in 0..<frames {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(1)) }
            var made: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try #require(pixels.pixelBufferPool), &made)
            let buffer = try #require(made)
            CVBufferSetAttachment(buffer, kCVImageBufferAlphaChannelModeKey, kCVImageBufferAlphaChannelMode_StraightAlpha, .shouldPropagate)
            CVPixelBufferLockBaseAddress(buffer, [])
            let row = CVPixelBufferGetBytesPerRow(buffer)
            let base = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
            memset(base, 0, row * height)
            func fill(_ column: Int, _ bgra: [UInt8]) {
                for y in 0..<min(cell, height) { for x in (column * cell)..<((column + 1) * cell) where x < width {
                    for channel in 0..<4 { base[y * row + x * 4 + channel] = bgra[channel] }
                } }
            }
            // Bit 0 to 7 of the number, one that is always there, one half transparent, and how
            // that one and a half transparent white should look over blue.
            for bit in 0..<8 where number >> bit & 1 == 1 { fill(bit, [255, 255, 255, 255]) }
            fill(8, [255, 255, 255, 255])
            fill(9, [0, 0, 255, 128])
            fill(10, [127, 0, 128, 255])
            fill(11, [255, 128, 128, 255])
            CVPixelBufferUnlockBaseAddress(buffer, [])
            try #require(pixels.append(buffer, withPresentationTime: CMTimeMultiply(rate, multiplier: Int32(number))))
        }
        writer.endSession(atSourceTime: CMTimeMultiply(rate, multiplier: Int32(frames)))
        input.markAsFinished()
        await writer.finishWriting()
        try #require(writer.status == .completed)
    }

    /// Away from the main actor, where the other tests wait for their turn.
    private nonisolated static func read(_ image: CGImage) async throws -> Picture { try Picture(image) }

    /// The number in each frame of a movie, by its place at 24 fps. -1 without a graphic.
    private nonisolated static func numbers(in file: URL) async throws -> [Int: Int] {
        let asset = MediaFiles.avAsset(file)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let source = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(source)
        try #require(reader.startReading())
        var numbers = [Int: Int]()
        let context = CIContext()
        while let sample = source.copyNextSampleBuffer() {
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            let image = CIImage(cvPixelBuffer: buffer)
            let index = Int((CMSampleBufferGetPresentationTimeStamp(sample).seconds * 24).rounded())
            numbers[index] = try Picture(#require(context.createCGImage(image, from: image.extent))).number ?? -1
        }
        return numbers
    }

    private struct Picture: Sendable {
        let bytes: [UInt8]
        init(_ image: CGImage) throws {
            var data = [UInt8](repeating: 0, count: 1280 * 720 * 4)
            let space = try #require(CGColorSpace(name: CGColorSpace.itur_709))
            try data.withUnsafeMutableBytes { memory in
                let context = try #require(CGContext(data: memory.baseAddress, width: 1280, height: 720, bitsPerComponent: 8, bytesPerRow: 1280 * 4,
                                                     space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
                context.draw(image, in: CGRect(x: 0, y: 0, width: 1280, height: 720))
            }
            bytes = data
        }
        func pixel(_ x: Int, _ y: Int) -> [Int] { (0..<3).map { Int(bytes[(y * 1280 + x) * 4 + $0]) } }
        /// Nil without a graphic.
        var number: Int? {
            func on(_ column: Int) -> Bool { pixel(column * cell + cell / 2, cell / 2).allSatisfy { $0 > 200 } }
            return on(8) ? (0..<8).reduce(0) { $0 + (on($1) ? 1 << $1 : 0) } : nil
        }
    }

    private func film(_ root: URL, middle: String = "plug.png") throws -> MediaProject {
        func scene(_ id: String, _ path: String, _ frames: Int) -> MediaShot {
            let take = MediaTake(path: path)
            return MediaShot(id: id, title: id, duration: frame(frames), takes: [take], selectedID: take.id)
        }
        var project = MediaProject(shots: [scene("cable", "cable.png", 1040), scene("plug", middle, 50), scene("after", "cable.png", 30)])
        project.settings.frameDuration = MediaTime(Self.film)
        project.graphics = [MediaGraphic(id: "phrase", path: "phrase.mov", start: frame(1013), duration: frame(93))]
        return project
    }

    @Test func aPhraseOverThreeShotsIsTheSameFrameByFrameBackwardsAndInTheMovie() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try still(root.appendingPathComponent("cable.png"), 0, 0, 0.4)
        try still(root.appendingPathComponent("plug.png"), 0, 0.3, 0)
        try still(root.appendingPathComponent("other.png"), 0.3, 0, 0.3)
        try await Self.movie(root.appendingPathComponent("phrase.mov"), frames: 93)
        let project = try film(root)
        try project.validate()
        let preview = try await MediaPreview.build(root: root, project: project)
        #expect(preview.warnings.isEmpty)
        #expect(preview.frameDuration == Self.film)
        #expect(preview.clean != nil)

        func shown(_ preview: MediaPreview, _ number: Int, clean: Bool = false) async throws -> Int? {
            try await Self.read(preview.displayFrame(at: frame(number), clean: clean)).number
        }
        #expect(try await shown(preview, 1012) == nil)
        for number in 1013..<1106 { #expect(try await shown(preview, number) == number - 1013) }
        #expect(try await shown(preview, 1106) == nil)
        // Jump over the cut and back.
        #expect(try await shown(preview, 1040) == 27)
        #expect(try await shown(preview, 1039) == 26)
        #expect(try await shown(preview, 1039, clean: true) == nil)

        // Another take in the middle changes the picture and nothing of the phrase.
        let changed = try await MediaPreview.build(root: root, project: try film(root, middle: "other.png"))
        for number in [1039, 1040, 1041, 1089, 1090, 1105] { #expect(try await shown(changed, number) == number - 1013) }

        // The player: the layer the director watches while it runs and after a jump.
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        preview.item.add(output)
        let player = AVPlayer(playerItem: preview.item)
        for number in [1040, 1039, 1105] {
            #expect(await player.seek(to: frame(number).cmTime, toleranceBefore: .zero, toleranceAfter: .zero))
            var buffer: CVPixelBuffer?
            for _ in 0..<200 where buffer == nil {
                if output.hasNewPixelBuffer(forItemTime: frame(number).cmTime) {
                    buffer = output.copyPixelBuffer(forItemTime: frame(number).cmTime, itemTimeForDisplay: nil)
                } else { try await Task.sleep(for: .milliseconds(10)) }
            }
            let image = CIImage(cvPixelBuffer: try #require(buffer))
            #expect(try Picture(#require(CIContext().createCGImage(image, from: image.extent))).number == number - 1013)
        }

        let file = root.appendingPathComponent("film.mp4")
        // The stretch around the phrase: the whole film would keep the other tests waiting.
        try await preview.export(to: file, only: CMTimeRange(start: frame(1010).cmTime, end: frame(1110).cmTime))
        let numbers = try await Self.numbers(in: file)
        for number in 1010..<1110 { #expect(numbers[number - 1010] == ((1013..<1106).contains(number) ? number - 1013 : -1), "frame \(number)") }
    }

    @Test func straightAlphaKeyframesLayersAndMissingFiles() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try still(root.appendingPathComponent("blue.png"), 0, 0, 1)
        try await Self.movie(root.appendingPathComponent("a.mov"), frames: 24)
        try await Self.movie(root.appendingPathComponent("tall.mov"), frames: 24, width: 480, height: 960)
        try await Self.movie(root.appendingPathComponent("opaque.mov"), frames: 4, codec: .proRes422)
        let take = MediaTake(path: "blue.png")
        var project = MediaProject(shots: [MediaShot(id: "one", title: "One", duration: frame(24), takes: [take], selectedID: take.id)])
        project.settings.frameDuration = MediaTime(Self.film)
        project.graphics = [MediaGraphic(id: "a", path: "a.mov", start: .zero, duration: frame(24))]
        func picture(_ number: Int) async throws -> (Picture, MediaPreview) {
            let preview = try await MediaPreview.build(root: root, project: project)
            return (try await Self.read(preview.displayFrame(at: frame(number))), preview)
        }
        // The same colors, opaque and already mixed, are painted in the movie itself.
        func close(_ a: [Int], _ b: [Int]) -> Bool { zip(a, b).allSatisfy { abs($0 - $1) < 10 } }
        // Red at half opacity over blue: neither darker nor brighter at the edges of a straight matte.
        let (plain, _) = try await picture(5)
        let mixed = plain.pixel(9 * Self.cell + 24, 24)
        #expect(close(mixed, plain.pixel(10 * Self.cell + 24, 24)), "\(mixed) \(plain.pixel(10 * Self.cell + 24, 24))")
        #expect(plain.pixel(700, 400)[2] > 247)

        // The compositor doesn't change the tone of what goes through it.
        let direct = try await Self.read(MediaSamples.frame(root.appendingPathComponent("a.mov"), at: .zero, maxSize: 1280).image)
        #expect(close(plain.pixel(11 * Self.cell + 24, 24), direct.pixel(11 * Self.cell + 24, 24)))

        project.graphics[0].opacity = 0.5
        let faded = try await picture(5).0.pixel(8 * Self.cell + 24, 24)
        #expect(close(faded, plain.pixel(11 * Self.cell + 24, 24)), "\(faded) \(plain.pixel(11 * Self.cell + 24, 24))")

        // Moves half the picture in twelve frames.
        project.graphics[0].opacity = 1
        project.graphics[0].keyframes = [MediaKeyframe(at: .zero, y: 0), MediaKeyframe(at: frame(12), y: 0.5)]
        let moved = try await picture(6).0
        #expect(moved.number == nil && moved.pixel(8 * Self.cell + 24, 180 + 24)[0] > 200)

        // A portrait movie keeps its proportions, in the middle.
        project.graphics = [MediaGraphic(id: "tall", path: "tall.mov", start: .zero, duration: frame(24))]
        let tall = try await picture(0).0
        #expect(tall.pixel(460 + 8 * 36 + 18, 18)[0] > 200 && tall.pixel(440, 18)[0] < 20)

        // Higher layers go on top; one without a file or without transparency never stops the film.
        project.graphics = [MediaGraphic(id: "gone", path: "gone.mov", start: .zero, duration: frame(24), layer: 5),
                            MediaGraphic(id: "opaque", path: "opaque.mov", start: .zero, duration: frame(4)),
                            MediaGraphic(id: "a", path: "a.mov", start: .zero, duration: frame(24))]
        let (left, preview) = try await picture(3)
        #expect(left.number == 3)
        #expect(preview.warnings.count == 2 && preview.warnings.contains { $0.contains("gone") } && preview.warnings.contains { $0.contains("no transparency") })
        #expect(!preview.inputsChanged)
        try FileManager.default.copyItem(at: root.appendingPathComponent("a.mov"), to: root.appendingPathComponent("gone.mov"))
        #expect(preview.inputsChanged)
    }

    @Test func everyFrameRateShowsItsOwnFrames() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        for (name, rate) in MediaClock.rates {
            let path = "g\(name).mov"
            try await Self.movie(root.appendingPathComponent(path), frames: 20, rate: rate.cmTime)
            var project = MediaProject(shots: [MediaShot(id: "a", title: "A", duration: frame(13, rate.cmTime), card: "One"),
                                               MediaShot(id: "b", title: "B", duration: frame(20, rate.cmTime), card: "Two")])
            project.settings.frameDuration = rate
            project.graphics = [MediaGraphic(id: "g", path: path, start: frame(5, rate.cmTime), duration: frame(20, rate.cmTime))]
            let preview = try await MediaPreview.build(root: root, project: project)
            for number in [4, 5, 12, 13, 24, 25] {
                let shown = try await Self.read(preview.displayFrame(at: frame(number, rate.cmTime))).number
                #expect(shown == ((5..<25).contains(number) ? number - 5 : nil), "\(name) fps, frame \(number)")
            }
        }
    }

    @Test func anAnchorFollowsItsSceneOrLineAndSaysWhenItIsLost() throws {
        var project = MediaProject(shots: [MediaShot(id: "a", title: "A", duration: frame(48)), MediaShot(id: "b", title: "B", duration: frame(48))],
                                   lyrics: [MediaLyric(id: "line", start: frame(10), duration: frame(20), text: "La luna")])
        project.graphics = [MediaGraphic(id: "s", path: "s.mov", start: .zero, duration: frame(12), anchor: .init(kind: .scene, id: "b", offset: MediaTime(value: -6, timescale: 24))),
                            MediaGraphic(id: "l", path: "l.mov", start: .zero, duration: frame(12), anchor: .init(kind: .lyric, id: "line"))]
        try project.validate()
        #expect(project.placedGraphics.map(\.start.seconds) == [42.0 / 24, 10.0 / 24])
        project.shots[0].duration = frame(24)
        project.lyrics[0].start = frame(12)
        #expect(project.placedGraphics.map(\.start.seconds) == [18.0 / 24, 0.5])
        project.settleGraphics()
        // Its first part keeps the anchor of a divided scene.
        #expect(try project.splitting("b", into: 2).lostAnchors.isEmpty)
        project.shots.removeLast()
        project.lyrics = []
        #expect(project.lostAnchors.map(\.id) == ["s", "l"])
        #expect(project.placedGraphics.map(\.start.seconds) == [18.0 / 24, 0.5])
        let copy = try JSONDecoder().decode(MediaProject.self, from: JSONEncoder().encode(project))
        #expect(copy == project)
    }

    @Test func aGraphicCanStartBeforeTheFilmAndStillBeEdited() throws {
        var project = MediaProject(shots: [MediaShot(id: "a", title: "A", duration: frame(48))])
        var item = MediaGraphic(id: "g", path: "g.mov", start: .zero, duration: frame(24), anchor: .init(kind: .scene, id: "a", offset: MediaTime(value: -6, timescale: 24)))
        item.versions = [MediaGraphicVersion(id: "v", path: "old.mov", sha256: nil, inPoint: nil, created: nil)]
        project.graphics = [item]
        let placed = project.placedGraphics[0]
        #expect(placed.start.seconds == -0.25)
        project.graphics = [project.placing(placed, at: placed.start, following: placed.anchor)]
        try project.validate()
        #expect(project.placedGraphics[0].start.seconds == -0.25)
        // Following the film again, it loses what came before it and stays in step.
        project.graphics = [project.placing(placed, at: placed.start, following: nil)]
        try project.validate()
        let rest = project.graphics[0]
        #expect(rest.start.seconds == 0 && rest.inPoint.seconds == 0.25 && rest.duration.seconds == 0.75 && rest.versions?.count == 1)
    }

    @Test func aWordLightsUpWithoutMovingTheLine() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        var line = MediaLyric(id: "line", start: frame(0), duration: frame(48), text: "Y entonces, tu planeta tu luna", words: [
            MediaWord(text: "planeta", start: frame(20), duration: frame(10)), MediaWord(text: "tu", start: frame(30), duration: frame(4))
        ], position: .top)
        #expect(line.markedTokens == [3, 4])
        #expect(line.litToken(at: frame(19).cmTime) == nil && line.litToken(at: frame(20).cmTime) == 3 && line.litToken(at: frame(29).cmTime) == 3)
        var project = MediaProject(shots: [MediaShot(id: "a", title: "A", duration: frame(24), card: ""), MediaShot(id: "b", title: "B", duration: frame(24), card: "")], lyrics: [line])
        project.settings.frameDuration = MediaTime(Self.film)
        try project.validate()
        let preview = try await MediaPreview.build(root: root, project: project)
        let (before, lit, across) = (try await Self.read(preview.displayFrame(at: frame(19))), try await Self.read(preview.displayFrame(at: frame(23))),
                                     try await Self.read(preview.displayFrame(at: frame(24))))
        #expect(lit.bytes == across.bytes)
        var changed = Set<Int>(), moved = 0
        for y in 0..<720 { for x in 0..<1280 {
            let (a, b) = (before.pixel(x, y), lit.pixel(x, y))
            if a != b { changed.insert(y) }
            // Yellow keeps the red of the white letters, so a moved letter would change it.
            if abs(a[0] - b[0]) > 40 { moved += 1 }
        } }
        #expect(!changed.isEmpty && changed.allSatisfy { $0 < 200 } && moved == 0)
        // A scene on its own starts the words where they were.
        let part = project.section(scenes: [project.shots[1]], start: frame(24), end: frame(48))
        #expect(part.lyrics[0].litToken(at: frame(5).cmTime) == 3 && part.lyrics[0].litToken(at: frame(6).cmTime) == 4)
        line.words = [MediaWord(text: "cometa", start: .zero, duration: frame(2))]
        project.lyrics = [line]
        #expect(throws: MediaProblem.self) { try project.validate() }
    }

    @Test func aFilmWithoutGraphicsKeepsItsDocumentAndIdentity() throws {
        let project = MediaProject(shots: [MediaShot(id: "a", title: "A")])
        let text = String(decoding: try JSONEncoder().encode(project), as: UTF8.self)
        #expect(!text.contains("graphics") && !text.contains("frameDuration") && !text.contains("showsLyrics"))
        let cut = String(decoding: try JSONEncoder().encode(project.cut), as: UTF8.self)
        #expect(!cut.contains("graphics") && !cut.contains("frame"))
        var hidden = project
        hidden.graphics = [MediaGraphic(id: "g", path: "g.mov", start: .zero, duration: frame(2))]
        #expect(hidden.cut != project.cut)
        hidden.settings.showsGraphics = false
        #expect(hidden.cut == project.cut)
    }

    @Test func snappingIsExact() {
        let ntsc = CMTime(value: 1001, timescale: 24_000)
        #expect(MediaClock.snap(CMTime(value: 1001 * 86_000, timescale: 24_000), to: ntsc).value == 1001 * 86_000)
        #expect(MediaClock.snap(CMTime(value: 1001 * 86_000 - 1, timescale: 24_000), to: ntsc).value == 1001 * 85_999)
        #expect(MediaClock.snap(CMTime(value: 1001 * 86_000 + 1, timescale: 24_000), to: ntsc, up: true).value == 1001 * 86_001)
        #expect(MediaClock.snap(CMTime(value: 86_400_000_000, timescale: 1_000_000), to: Self.film) == CMTime(value: 86_400 * 24, timescale: 24))
    }

    @Test func dividingARunningSceneKeepsOneRunForBothParts() throws {
        var shot = MediaShot(id: "dance", title: "Dance", duration: frame(168))
        shot.number = "s02"
        shot.generation = MediaGeneration(provider: "Acme", model: "lips")
        shot.generation?.base = MediaInput(path: "renders/dance.mp4", inPoint: frame(9))
        shot.generation?.voice = MediaInput(path: "audio/voice.wav")
        // A proposal stays in the first part: approving a copy would pay for it twice.
        let proposed = try MediaProject(shots: [shot]).splitting("dance", at: [frame(74)])
        #expect(proposed.shots.map { $0.generation != nil } == [true, false])

        shot.generation?.markSent()
        let process = try #require(shot.generation?.process)
        let running = try MediaProject(shots: [shot]).splitting("dance", at: [frame(74)])
        #expect(running.shots.map(\.generation?.process) == [process, process])
        #expect(running.shots.map { $0.generation?.offset?.cmTime } == [.zero, frame(74).cmTime])
        #expect(running.shots.allSatisfy { $0.generation?.base == shot.generation?.base && $0.generation?.isRunning == true })
        // Another division starts from where that part was.
        let again = try running.splitting(running.shots[1].id, at: [frame(10)])
        #expect(again.shots.map { $0.generation?.offset?.cmTime } == [.zero, frame(74).cmTime, frame(84).cmTime])
        // A new attempt is for one scene alone.
        var retry = try #require(again.shots[2].generation)
        retry.markSent()
        #expect(retry.process != process && retry.offset == nil)
    }

    @Test func theInputsOfARunArePartOfWhatIsApproved() {
        var shot = MediaShot(id: "a", title: "A")
        shot.generation = MediaGeneration(provider: "Acme")
        let before = shot.generationFingerprint
        shot.generation?.voice = MediaInput(path: "voice.wav", inPoint: .zero)
        #expect(shot.generationFingerprint != before)
        shot.generation?.voice = nil
        #expect(shot.generationFingerprint == before)
    }

    @Test func theApprovedBatchCarriesTheClipAndVoiceOfTheRun() throws {
        var shot = MediaShot(id: "a", title: "A", duration: frame(168))
        shot.generation = MediaGeneration(provider: "Acme", model: "lips")
        shot.generation?.base = MediaInput(path: "dance.mp4", inPoint: frame(9))
        shot.generation?.voice = MediaInput(path: "voice.wav")
        let data = try MediaBatch(reviews: [], generations: [MediaRun(shot, cutID: "")]).packet(projectID: "demo").document
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let run = try #require((json["generations"] as? [[String: Any]])?.first)
        #expect((run["base"] as? [String: Any])?["path"] as? String == "dance.mp4")
        #expect((run["base"] as? [String: Any])?["inPoint"] != nil && run["duration"] != nil)
        #expect((run["voice"] as? [String: Any])?["path"] as? String == "voice.wav")
    }

    @Test func aFinishedRunWithoutARecordGetsOneBeforeTheNext() throws {
        let data = Data("""
        {"id":"a","title":"A","duration":{"value":2,"timescale":1},"selectedID":"t2","lipSync":true,
         "takes":[{"id":"t0","path":"old.mov"},{"id":"t1","path":"run.mp4","label":"v3"},{"id":"t2","path":"edit.mp4","label":"Recut"}],
         "generation":{"provider":"Acme","model":"v3","prompt":"Rain","sent":"2026-12-20T10:00:00Z","done":"2026-12-20T10:05:00Z"}}
        """.utf8)
        var shot = try JSONDecoder().decode(MediaShot.self, from: data)
        shot.keepFinishedRun()
        #expect(shot.generations?.map(\.path) == ["run.mp4"] && shot.generations?.first?.generation.prompt == "Rain")
        // What was asked for isn't what the clip has.
        #expect(shot.generations?.first?.lipSync == true && shot.generations?.first?.lipSyncApplied == nil)
        shot.keepFinishedRun()
        #expect(shot.generations?.count == 1)
    }
}
