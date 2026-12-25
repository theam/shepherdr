import CoreMedia
import Foundation
import Testing
@testable import ShepherdrCore

struct MediaProjectTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return MediaFiles.canonicalRoot(url)
    }

    private let sha = String(repeating: "b", count: 64)

    @Test func sceneNumbersAreTextSeparateFromIdentityAndGrowNaturally() throws {
        var board = MediaProject(shots: [
            MediaShot(id: "S01", title: "Opening"),
            MediaShot(title: "Orbit"),
            MediaShot(number: "s99", title: "Finale")
        ])
        board.assignSceneNumbers()
        #expect(board.shots.map(\.code) == ["S01", "s02", "s99"])
        #expect(board.nextSceneNumber == "s100")
        let sameID = board.shots[1].id
        board.shots[1].number = "002b"
        let text = try JSONEncoder().encode(board)
        let reopened = try JSONDecoder().decode(MediaProject.self, from: text)
        #expect(reopened.shots[1].code == "002b")
        #expect(reopened.shots[1].id == sameID)
        board.shots[1].number = "s01"
        #expect(throws: MediaProblem.self) { try board.validate() }
        var invalid = try #require(JSONSerialization.jsonObject(with: text) as? [String: Any])
        var rows = try #require(invalid["scenes"] as? [[String: Any]])
        rows[1]["number"] = 2
        invalid["scenes"] = rows
        let json = try JSONSerialization.data(withJSONObject: invalid)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(MediaProject.self, from: json) }
    }

    @Test func threeWaySceneSplitKeepsEveryClockSourceAndOriginalReview() throws {
        let image = MediaTake(path: "plate.png")
        let clip = MediaTake(path: "candidate.mp4", inPoint: MediaTime(value: 2, timescale: 5), sha256: sha)
        let parent = MediaShot(id: "fixed", number: "S02", title: "Window", duration: MediaTime(value: 1, timescale: 1),
                               takes: [image, clip], selectedID: clip.id, assets: [MediaReference(path: "scene.blend")])
        let note = MediaReview(text: "Keep it", shotID: parent.id, source: clip, time: clip.inPoint)
        let board = MediaProject(shots: [parent, MediaShot(id: "S03", title: "Next")], reviews: [note])
        let split = try board.splitting(parent.id, into: 3)
        #expect(split.shots.map(\.code) == ["s02a", "s02b", "s02c", "S03"])
        #expect(MediaTimeline(split.shots).duration.cmTime == MediaTimeline(board.shots).duration.cmTime)
        #expect(split.reviews == board.reviews)
        for (i, part) in split.shots.prefix(3).enumerated() {
            #expect(part.id != parent.id && part.owns(note))
            #expect(part.duration.cmTime == CMTime(value: 1, timescale: 3))
            #expect(part.selected?.inPoint.cmTime == clip.inPoint.cmTime + CMTime(value: Int64(i), timescale: 3))
            #expect(part.takes.first == image)
            #expect(part.assets == parent.assets && part.versions?.first?.take == clip)
        }
        #expect(split.splitNumbers(for: split.shots[1].id, into: 2) == ["s02b", "s02c"])
        let twice = try split.splitting(split.shots[1].id, into: 2)
        #expect(twice.shots.map(\.code) == ["s02a", "s02b", "s02c", "s02d", "S03"])
        #expect(twice.shots[3].id == split.shots[2].id)
        #expect(twice.shots[2].owns(note))
        #expect(twice.shots[2].versions?.map(\.shotID) == [split.shots[1].id, parent.id])
        #expect(throws: MediaProblem.self) { try board.splitting(parent.id, at: [parent.duration]) }
        #expect(throws: MediaProblem.self) { try board.splitting(parent.id, into: 0) }
        let many = try board.splitting(parent.id, into: 27)
        #expect(many.shots[26].code == "s02aa")
    }

    @Test func splitSkipsUnrelatedCodesAndHistoryOnlyRecordsChangesToTheEdit() throws {
        let take = MediaTake(path: "mock.mov", sha256: sha)
        let s = MediaShot(id: "S02", title: "Drift", takes: [take], selectedID: take.id)
        let board = MediaProject(shots: [s, MediaShot(id: "S02a", title: "Separate")])
        let two = try board.splitting(s.id, at: [MediaTime(value: 1001, timescale: 24000)])
        #expect(two.shots.map(\.code) == ["s02b", "s02c", "S02a"])
        #expect(two.shots[1].selected?.inPoint.cmTime == CMTime(value: 1001, timescale: 24000))
        var edit = s
        edit.title = "Renamed"
        edit.takes.append(MediaTake(path: "proposal.mov"))
        edit.recordEdit(from: s)
        #expect(edit.versions == nil)
        edit.takes[0].inPoint = MediaTime(seconds: 1.5)
        edit.recordEdit(from: s)
        #expect(edit.versions?.first?.take == s.selected)
        #expect(edit.versions?.first?.duration == s.duration)
    }

    @Test func boardDetectionRevalidatesDocumentsWithoutWalkingMedia() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let detector = StoryboardDiscovery(), paths = Set([root.path])
        #expect(await detector.find(in: paths).isEmpty)
        let repo = MediaRepository(root: root)
        _ = try await repo.save(MediaProject(), replacing: nil)
        #expect(await detector.find(in: paths) == paths)
        let url = root.appendingPathComponent(MediaRepository.path)
        try Data("{}".utf8).write(to: url, options: .atomic)
        #expect(await detector.find(in: paths).isEmpty)
        try FileManager.default.removeItem(at: url)
        #expect(MediaRepository.path == "storyboard.json")
        let nested = root.appendingPathComponent("board/bars.json")
        try FileManager.default.createDirectory(at: nested.deletingLastPathComponent(), withIntermediateDirectories: false)
        try Data(#"{"shots":[{"id":"S01","a":1,"b":4}]}"#.utf8).write(to: nested)
        #expect(await detector.find(in: paths).isEmpty)
        let minimal = Data(#"{"id":"talk","schema":"shepherdr.storyboard/1","scenes":[]}"#.utf8)
        try minimal.write(to: nested)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: nested)
        #expect(await detector.find(in: paths).isEmpty)
        try FileManager.default.removeItem(at: url)
        try minimal.write(to: url)
        #expect(await detector.find(in: paths) == paths)
        #expect(try await repo.read()?.project.settings.durationPolicy == .longest)
    }

    @Test func typedClocksRejectAmbiguousInputAndPreserveTimeBases() {
        #expect(MediaTime(position: "8192/12800") == MediaTime(value: 8192, timescale: 12800))
        #expect(MediaTime(position: "02:14.383") == MediaTime(seconds: 134.383))
        #expect(MediaTime(position: " 0,640 ") == MediaTime(seconds: 0.64))
        #expect(MediaTime(position: "#17017", sampleRate: 44100) == MediaTime(value: 17017, timescale: 44100))
        for invalid in ["", "/", "#42", "1/0", "1/2/3", "1:60", "1:01:02", "NaN", "-1", "inf", "1e90", "999:90"] {
            #expect(MediaTime(position: invalid) == nil)
        }
    }

    @Test func pinningReadsOnlySelectedInputsAndFailsAsAUnit() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = MediaTake(path: "a.mov"), b = MediaTake(path: "not-here.mp4")
        try Data("frame data".utf8).write(to: root.appendingPathComponent(a.path))
        var project = MediaProject(shots: [MediaShot(title: "Flight", takes: [a, b], selectedID: a.id)])
        #expect(project.unpinnedCount == 1)
        let pinned = try await project.pinSelections(in: root)
        #expect(pinned.unpinnedCount == 0)
        #expect(pinned.shots[0].selected?.sha256 == MediaFiles.hash(Data("frame data".utf8)))
        #expect(pinned.shots[0].takes[1].sha256 == nil)
        project.shots.append(MediaShot(title: "Bad", takes: [b], selectedID: b.id))
        await #expect(throws: MediaProblem.self) { try await project.pinSelections(in: root) }
        #expect(project.unpinnedCount == 2 && project.shots[0].selected?.sha256 == nil)
    }

    @Test func halfOpenEditClockPreservesSourceAndAudioTicksAcrossReorders() throws {
        let take = MediaTake(path: "clips/a.mov", inPoint: MediaTime(value: 8192, timescale: 12800), sha256: sha)
        let a = MediaShot(title: "Lead", duration: MediaTime(value: 7 * 1001, timescale: 30000))
        let b = MediaShot(title: "Tight", duration: MediaTime(value: 12 * 1001, timescale: 24000),
                          takes: [take], selectedID: take.id)
        let timeline = MediaTimeline([a, b])
        #expect(timeline.span(at: .zero)?.id == a.id)
        let cut = try #require(timeline.span(at: a.duration))
        #expect(cut.id == b.id)
        #expect(cut.sourceTime(at: a.duration)?.cmTime == take.inPoint.cmTime)
        let sample = MediaTime(value: 1681, timescale: 44100)
        let at = MediaTime(a.duration.cmTime + sample.cmTime)
        #expect(cut.sourceTime(at: at)?.cmTime == take.inPoint.cmTime + sample.cmTime)
        #expect(timeline.span(at: timeline.duration) == nil)
        #expect(cut.sourceTime(at: timeline.duration) == nil)
        var project = MediaProject(shots: [a, b])
        let first = project.cut.id
        project.reviews.append(MediaReview(text: "Keep it", shotID: b.id, source: take, time: take.inPoint))
        #expect(project.cut.id == first)
        project.shots.reverse()
        #expect(project.cut.id != first)
        #expect(project.reviews.first?.time == take.inPoint)
        #expect(project.reviews.first?.source?.sha256 == sha)
    }

    @Test func regionUsesDisplayPixelsEvenWhenDraggingBackwardsAndBeyondALetterbox() throws {
        let bounds = CGRect(x: 0, y: 120, width: 960, height: 540)
        let region = try #require(MediaRegion(from: CGPoint(x: 420, y: 370), to: CGPoint(x: 405, y: 350),
                                              in: bounds, width: 1920, height: 1080))
        #expect(region.isValid)
        #expect(region.rect(in: bounds) == CGRect(x: 405, y: 350, width: 15, height: 20))
        #expect(region.x == 810 && region.y == 460)
        let clipped = try #require(MediaRegion(from: CGPoint(x: 300, y: 200), to: CGPoint(x: -10, y: 80),
                                               in: bounds, width: 1920, height: 1080))
        #expect(clipped.x == 0 && clipped.y == 0)
        #expect(MediaRegion(from: .zero, to: CGPoint(x: 50, y: 440), in: bounds, width: 1920, height: 1080) == nil)
    }

    @Test func readOnlyOpenAndExplicitSavePinFeedbackAndEvidence() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = MediaRepository(root: root)
        let file = root.appendingPathComponent("source.mov")
        try Data("old".utf8).write(to: file)
        #expect(try await repo.read() == nil)
        _ = try await repo.catalog()
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["source.mov"])
        let evidence = Data("a clean frame".utf8)
        let take = MediaTake(path: "source.mov", sha256: try await MediaFiles.digest(file))
        let review = MediaReview(text: "Remove the gap", shotID: nil, source: take, time: MediaTime(value: 16, timescale: 25),
                                 frame: evidence)
        let project = MediaProject(reviews: [review])
        let revision = try await repo.save(project, replacing: nil, frame: evidence)
        let loaded = try #require(try await repo.read())
        #expect(loaded.revision == revision)
        #expect(loaded.project == project)
        let path = try #require(review.framePath)
        #expect(try Data(contentsOf: root.appendingPathComponent(path)) == evidence)
        let packet = try MediaBatch(reviews: [review]).packet(projectID: project.id)
        #expect(String(decoding: packet.document, as: UTF8.self).contains(review.id) && !packet.message.contains(review.id))
        #expect(!packet.message.contains(root.path))
        try await repo.publish(packet)
        let sent = root.appendingPathComponent("storyboard/batches/\(packet.code).json")
        #expect(try MediaFiles.hash(Data(contentsOf: sent)).hasPrefix(packet.code))
        await repo.withdraw(packet)
        #expect(!FileManager.default.fileExists(atPath: sent.path))
        try Data("new".utf8).write(to: file, options: .atomic)
        await #expect(throws: MediaProblem.self) { try await MediaFiles.verified(take, in: root) }
        #expect(try await repo.read()?.project.reviews.first == review)
    }

    @Test func aBatchSurvivesProcessArgumentNormalizationByteForByte() throws {
        let words = "Más luz 🎬\nCréditos \u{65}\u{301} · \"夜\""
        var scene = MediaShot(id: "Prólogo", title: "Noche")
        scene.generation = MediaGeneration(provider: "Vídeo", model: "m1", prompt: words, estimate: "2 €")
        let packet = try MediaBatch(reviews: [], generations: [MediaRun(scene, cutID: "")]).packet(projectID: "Película")
        // macOS can decompose Unicode in process arguments. The message has none to alter.
        #expect(packet.message.utf8.allSatisfy { $0 < 128 })
        let object = try #require(JSONSerialization.jsonObject(with: packet.document) as? [String: Any])
        let item = try #require((object["generations"] as? [[String: Any]])?.first)
        for (key, original) in ["prompt": words, "provider": "Vídeo", "sceneID": "Prólogo", "estimate": "2 €"] {
            #expect(try #require(item[key] as? String).utf8.elementsEqual(original.utf8))
        }
    }

    @Test func staleWritersAndUnrelatedProjectsNeverReplaceTheLatestHead() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = MediaRepository(root: root), b = MediaRepository(root: root)
        var project = MediaProject(shots: [MediaShot(title: "First")])
        let original = try await a.save(project, replacing: nil)
        project.shots[0].title = "Second"
        let second = try await b.save(project, replacing: original)
        await #expect(throws: MediaProblem.self) { try await a.save(project, replacing: original) }
        await #expect(throws: MediaProblem.self) { try await a.save(project, replacing: nil) }
        await #expect(throws: MediaProblem.self) { try await a.save(MediaProject(), replacing: second) }
        #expect(try await a.read()?.project == project)
    }

    @Test func sequentialSavesReleaseTheLockAndConcurrentEditsHaveOneWinner() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let repositories = (0..<4).map { _ in MediaRepository(root: root) }
        var project = MediaProject(shots: [MediaShot(title: "Starting point")])
        var revision = try await repositories[0].save(project, replacing: nil)
        for i in 1...16 {
            project.shots[0].title = "Edit \(i)"
            revision = try await repositories[i % repositories.count].save(project, replacing: revision)
        }
        let winners = await withTaskGroup(of: String?.self, returning: [String].self) { group in
            for (i, writer) in repositories.enumerated() {
                var draft = project
                draft.shots[0].title = "Candidate \(i)"
                group.addTask { [revision, draft] in try? await writer.save(draft, replacing: revision) }
            }
            var successful = [String]()
            for await result in group { if let result { successful.append(result) } }
            return successful
        }
        #expect(winners.count == 1)
        #expect(try await repositories[0].read()?.revision == winners.first)
    }

    @Test func unknownFieldsFollowShotIDsAndAnUnsetSelectionStaysUnset() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = MediaRepository(root: root)
        let take = MediaTake(path: "a.png")
        let first = MediaShot(id: "one", title: "One", takes: [take], selectedID: take.id)
        let project = MediaProject(shots: [first, MediaShot(id: "two", title: "Two")])
        _ = try await repo.save(project, replacing: nil)
        let file = root.appendingPathComponent(MediaRepository.path)
        var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        object["future"] = true
        var shots = try #require(object["scenes"] as? [[String: Any]])
        shots[0]["cast"] = ["Totem"]
        object["scenes"] = shots
        try JSONSerialization.data(withJSONObject: object).write(to: file)
        let current = try #require(try await repo.read())
        var updated = current.project
        updated.shots[0].selectedID = nil
        updated.shots.reverse()
        _ = try await repo.save(updated, replacing: current.revision)
        let after = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect(after["future"] as? Bool == true)
        let reordered = try #require(after["scenes"] as? [[String: Any]])
        #expect(reordered[0]["cast"] == nil)
        #expect(reordered[1]["cast"] as? [String] == ["Totem"])
        #expect(reordered[1]["selectedID"] == nil)
    }

    @Test func untrustedProjectCannotReadOrRedirectSavesThroughLinks() async throws {
        let root = try folder(), outside = try folder()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }
        try Data("secret".utf8).write(to: outside.appendingPathComponent("movie.mp4"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("production"), withDestinationURL: outside)
        #expect(MediaFiles.resolve("production/movie.mp4", in: root) == nil)
        for path in ["", "http://host/movie", "x//file", "./here", "../x", "/tmp/foo", ".env", "a/.git/x", "a\nb", "foo\\bar"] {
            #expect(!MediaFiles.isRelative(path))
        }
        let repo = MediaRepository(root: root)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("storyboard.json"),
                                                  withDestinationURL: outside.appendingPathComponent("movie.mp4"))
        await #expect(throws: MediaProblem.self) { try await repo.save(MediaProject(), replacing: nil) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path) == ["movie.mp4"])
        let playlist = root.appendingPathComponent("fake.mov")
        try Data("#EXTM3U\n#EXTINF:30,\nhttps://invalid.test/x".utf8).write(to: playlist)
        await #expect(throws: MediaProblem.self) { try await MediaFiles.verified(MediaTake(path: "fake.mov"), in: root) }
    }

    @Test func incomingRepliesAreInertDeduplicatedAndBoundToTheProjectAndNote() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = MediaRepository(root: root)
        let note = MediaReview(text: "Box", shotID: nil, source: MediaTake(path: "test.jpg", sha256: sha), time: .zero)
        var project = MediaProject(reviews: [note])
        let folder = root.appendingPathComponent("storyboard/inbox")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func proposal(_ name: String, _ path: String, _ id: String) throws {
            let item = ["projectID": id, "reviewID": note.id, "path": path, "sha256": sha, "message": "Alternative"]
            try JSONEncoder().encode(item).write(to: folder.appendingPathComponent("\(name).json"))
        }
        try proposal("a", "new.jpg", project.id)
        try proposal("b", "new.jpg", project.id)
        try proposal("c", "../outside.jpg", project.id)
        try proposal("d", "new.jpg", "different")
        let inbox = await repo.inbox(for: project)
        #expect(inbox.proposals.count == 1)
        #expect(inbox.problems.count == 2)
        let reply = try #require(inbox.proposals.first)
        #expect(reply.candidate?.sha256 == sha)
        #expect(try await repo.read() == nil)
        project.reviews[0].replies = [reply]
        try project.validate()
        #expect(await repo.inbox(for: project).proposals.isEmpty)
    }

    @Test func rejectsInvalidClockOrUnpinnedReviewBeforeSaving() {
        let shot = MediaShot(title: "Bad", duration: MediaTime(value: 2, timescale: 0))
        #expect(throws: MediaProblem.self) { try MediaProject(shots: [shot]).validate() }
        let review = MediaReview(text: "Bad", shotID: nil, source: MediaTake(path: "a.jpg"), time: .zero)
        #expect(throws: MediaProblem.self) { try MediaProject(reviews: [review]).validate() }
        let duplicate = MediaShot(title: "Same")
        #expect(throws: MediaProblem.self) { try MediaProject(shots: [duplicate, duplicate]).validate() }
    }
}

extension MediaProjectTests {
    @Test func presentationStopsFollowScenesAndLyricsStayOnMasterTime() throws {
        let scene = MediaShot(number: "08A", title: "Test", duration: MediaTime(seconds: 3),
                              effects: [.fadeIn, .fadeOut, .monochrome], clipAudio: .mix)
        let line = MediaLyric(start: MediaTime(seconds: 0.5), duration: MediaTime(seconds: 2), text: "Bridge")
        var board = MediaProject(shots: [scene], settings: .init(playback: .presentation), lyrics: [line])
        let split = try board.splitting(scene.id, into: 3)
        let spans = MediaTimeline(split.shots).spans
        #expect(spans.map { line.within($0)?.duration.seconds } == [0.5, 1, 0.5])
        #expect(spans.map { line.within($0)?.start.seconds } == [0.5, 0, 0])
        #expect(split.shots.map(\.advance) == [.auto, .auto, nil])
        #expect(split.shots.map(\.effects) == [[.fadeIn, .monochrome], [.monochrome], [.fadeOut, .monochrome]])
        #expect(split.shots.allSatisfy { $0.clipAudio == .mix })
        #expect(split.steps(through: scene.duration).count == 1)
        #expect(split.steps(through: MediaTime(seconds: 4)).map(\.end.seconds) == [3, 4])
        let old = board.cut.id
        board.shots[0].advance = .auto
        board.settings.title = "Renamed"
        #expect(board.cut.id == old)
        board.lyrics[0].text = "Changed"
        #expect(board.cut.id != old)
        board.lyrics.append(MediaLyric(start: MediaTime(seconds: 1), duration: MediaTime(seconds: 1), text: "Collision"))
        #expect(throws: MediaProblem.self) { try board.validate() }
        board.lyrics[1].start = MediaTime(seconds: 2.5)
        try board.validate()
        board.shots[0].effects = [.fadeIn, .fadeIn]
        #expect(throws: MediaProblem.self) { try board.validate() }
    }
}

extension MediaProjectTests {
    @Test func passiveToolScanHonorsProviderIdentityScopeAndDisablesWithoutRunningCommands() throws {
        let home = try folder(), root = try folder()
        defer { try? FileManager.default.removeItem(at: home); try? FileManager.default.removeItem(at: root) }
        let global = home.appendingPathComponent("alternate-codex")
        let config = root.appendingPathComponent(".codex")
        for dir in [global, config] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false) }
        let marker = root.appendingPathComponent("never")
        let toml = """
        # [mcp_servers.suno]
        [mcp_servers.runway]
        url = "https://dev.runwayml.com/mcp"
        [mcp_servers."music"]
        url = "https://api.suno.com/mcp"
        [mcp_servers.music.http_headers]
        Authorization = "SENSITIVE"
        [mcp_servers.elevenlabs]
        command = "/usr/bin/touch"
        args = ["\(marker.path)"]
        [mcp_servers.higgsfield]
        url = "https://mcp.higgsfield.ai/mcp"
        enabled = false # explicit
        [mcp_servers.secret]
        url = "https://mcp.runwayml.com/mcp?token=SENSITIVE"
        """
        try Data(toml.utf8).write(to: global.appendingPathComponent("config.toml"))
        try Data("[mcp_servers.studio]\nurl='https://mcp.runwayml.com/mcp'\n".utf8)
            .write(to: config.appendingPathComponent("config.toml"))
        let matches = MediaTool.scan(kind: "codex", root: root, home: home, codex: global)
        #expect(matches == [
            MediaTool(provider: .elevenLabs, scope: .user, status: .unverified),
            MediaTool(provider: .higgsfield, scope: .user, status: .disabled),
            MediaTool(provider: .runway, scope: .project, status: .configured),
            MediaTool(provider: .suno, scope: .user, status: .configured)
        ])
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        #expect(!String(describing: matches).contains("SENSITIVE"))
        #expect(MediaTool.scan(kind: "shell", root: root, home: home).isEmpty)
        #expect(MediaTool.scan(kind: "claude", root: root, home: home).isEmpty)
        let user = """
        {"mcpServers":{"x":{"url":"https://api.suno.com/mcp"}},"projects":{
          "\(root.path)":{"mcpServers":{"x":{"url":"https://api.elevenlabs.io/v1/mcp"}},
                          "disabledMcpjsonServers":["gen"]},
          "/other":{"mcpServers":{"a":{"url":"https://mcp.higgsfield.ai/mcp"}}}}}
        """
        let servers = """
        {"mcpServers":{"x":{"url":"https://api.suno.com/mcp"},"gen":{"url":"https://mcp.runwayml.com/mcp"},
                       "suno":{"url":"https://api.suno.com.evil.example/mcp"}}}
        """
        let file = root.appendingPathComponent(".mcp.json")
        try Data(user.utf8).write(to: home.appendingPathComponent(".claude.json"))
        try Data(servers.utf8).write(to: file)
        let claude = MediaTool.scan(kind: "Claude", root: root, home: home)
        #expect(claude == [
            MediaTool(provider: .elevenLabs, scope: .local, status: .configured),
            MediaTool(provider: .runway, scope: .project, status: .disabled),
            MediaTool(provider: .suno, scope: .project, status: .unverified)
        ])
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: home.appendingPathComponent(".claude.json"))
        #expect(MediaTool.scan(kind: "claude", root: root, home: home).count == 1)
    }
}
