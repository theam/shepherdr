import Foundation
@testable import ShepherdrCore
import Testing

struct MediaSyncTests {
    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return MediaFiles.canonicalRoot(root)
    }

    private func board() -> MediaProject {
        MediaProject(shots: [MediaShot(id: "a", title: "A"), MediaShot(id: "b", title: "B"), MediaShot(id: "c", title: "C")],
                     reviews: [MediaReview(text: "Warmer", shotID: "a", source: nil, time: .zero, cutTime: .zero, cutID: String(repeating: "a", count: 64),
                                           sceneNumber: "a", sceneTime: .zero, view: .scene)])
    }

    /// Saves the base, lets someone else edit the file, then synchronizes the director's copy.
    private func meet(_ mine: (inout MediaProject) -> Void, _ theirs: (inout MediaProject) -> Void) async throws
        -> (MediaRepository.Sync, MediaProject) {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = MediaRepository(root: root), start = board()
        _ = try await repo.save(start, replacing: nil)
        let base = try #require(try await repo.read())
        var ours = start, other = start
        mine(&ours)
        theirs(&other)
        _ = try await repo.save(other, replacing: base.revision)
        let result = try await repo.synchronize(ours, base: base.document, writing: true)
        return (result, try #require(try await repo.read()).project)
    }

    @Test func editsToDifferentScenesAndFieldsAllSurvive() async throws {
        let (result, disk) = try await meet({ $0.shots[0].title = "Mine"; $0.reviews[0].text = "Much warmer" },
                                            { $0.shots[0].notes = "Theirs"; $0.shots[1].title = "Agent"
                                              $0.reviews[0].done = "2026-01-01T00:00:00Z" })
        #expect(result.outside != nil && result.setAside == nil && disk == result.project)
        #expect(disk.shots[0].title == "Mine" && disk.shots[0].notes == "Theirs" && disk.shots[1].title == "Agent")
        #expect(disk.reviews[0].text == "Much warmer" && disk.reviews[0].stage == .done)
    }

    @Test func theDirectorWinsTheSameValueAndAnEditBeatsARemoval() async throws {
        let (_, disk) = try await meet({ $0.shots[0].title = "Mine"; $0.shots[1].notes = "Keep"; $0.shots.remove(at: 2) },
                                       { $0.shots[0].title = "Theirs"; $0.shots.remove(at: 1) })
        #expect(disk.shots.map(\.id) == ["a", "b"])
        #expect(disk.shots[0].title == "Mine" && disk.shots[1].notes == "Keep")
    }

    @Test func aReorderMeetsANewScene() async throws {
        let (_, disk) = try await meet({ $0.shots.swapAt(0, 2) }, { $0.shots.insert(MediaShot(id: "n", title: "New"), at: 2) })
        #expect(disk.shots.map(\.id).filter { $0 != "n" } == ["c", "b", "a"] && disk.shots.contains { $0.id == "n" })
    }

    @Test func aMergeThatIsntAValidStoryboardKeepsTheDirectorsVersionApart() async throws {
        // Each side adds a concept to the same scene. Together there would be two.
        func concept(_ id: String) -> MediaReference {
            var ref = MediaReference(path: "\(id).png")
            ref.role = .concept
            return ref
        }
        let (result, disk) = try await meet({ $0.shots[0].assets = [concept("mine")] }, { $0.shots[0].assets = [concept("theirs")] })
        #expect(disk.shots[0].concept?.path == "theirs.png")
        let kept = try JSONDecoder().decode(MediaProject.self, from: try #require(result.setAside))
        #expect(kept.shots[0].concept?.path == "mine.png")
    }

    @Test func aBrokenOrMissingFileNeverReplacesTheEditorsCopy() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = MediaRepository(root: root), project = board()
        _ = try await repo.save(project, replacing: nil)
        let base = try #require(try await repo.read()).document
        let file = root.appendingPathComponent(MediaRepository.path)
        try Data("{".utf8).write(to: file)
        await #expect(throws: MediaProblem.self) { try await repo.synchronize(project, base: base, writing: true) }
        #expect(try Data(contentsOf: file) == Data("{".utf8))
        try FileManager.default.removeItem(at: file)
        await #expect(throws: MediaProblem.self) { try await repo.synchronize(project, base: base, writing: true) }
        _ = try await repo.overwrite(project)
        #expect(try await repo.read()?.project == project)
    }

    @Test func syncingWithoutAnEditLeavesTheFileUntouched() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = MediaRepository(root: root), project = board()
        _ = try await repo.save(project, replacing: nil)
        let file = root.appendingPathComponent(MediaRepository.path)
        let compact = try JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: Data(contentsOf: file)))
        try compact.write(to: file)
        let opened = try #require(try await repo.read())
        let result = try await repo.synchronize(opened.project, base: opened.document, writing: true)
        #expect(result.document == compact && result.outside == nil)
        #expect(try Data(contentsOf: file) == compact)
    }

    @Test func historyKeepsTheOriginalEveryOutsideVersionAndGroupsTheDirectorsEdits() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let history = MediaHistory(folder: root.appendingPathComponent("history"))
        var project = board()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func write(_ title: String, _ author: MediaHistory.Author, _ seconds: TimeInterval) async throws {
            project.shots[0].title = title
            try await history.record(MediaRepository.encoded(project, preserving: nil), by: author, at: start + seconds)
        }
        try await write("one", .director, 0)
        try await write("two", .director, 5)
        try await write("three", .director, 10)
        try await write("agent", .outside, 12)
        try await write("agent", .outside, 13)
        try await write("four", .director, 14)
        let entries = await history.entries()
        #expect(entries.map(\.author) == [.director, .outside, .director, .director])
        var titles = [String]()
        for entry in entries { titles.append(try await history.load(entry).shots[0].title) }
        #expect(titles == ["four", "agent", "three", "one"])
        let change = MediaDifference(from: try await history.load(entries[1]), to: project)
        #expect(change.scenes.map(\.id) == ["a"] && !change.reordered && change.other.isEmpty)
    }

    @Test func aReviewIsATaskThatOnlyTheDirectorCloses() throws {
        var note = board().reviews[0]
        #expect(note.stage == .pending)
        note.markSent()
        #expect(note.stage == .sent)
        note.done = "2026-01-01T00:00:00Z"
        #expect(note.stage == .done)
        note.reopen(with: "Still cold")
        #expect(note.stage == .pending && note.request == "Warmer\n\nStill cold")
        note.accept()
        #expect(note.stage == .accepted)
        note.reopen()
        #expect(note.stage == .pending)
        // 0.11 saved a reply without any date.
        note = board().reviews[0]
        note.replies = [MediaPresentation(projectID: "p", reviewID: note.id, shotID: nil, message: "Done", path: nil, sha256: nil, time: nil)]
        #expect(note.stage == .done)
        note.reopen()
        #expect(note.stage == .pending)
    }

    @Test func aBatchIsAShortMessageThatNamesExactlyOneFile() throws {
        func text(_ batch: MediaBatch) throws -> String { String(decoding: try batch.packet(projectID: "demo").document, as: UTF8.self) }
        let notes = (1...9).map { MediaReview(text: "SECRET \($0) " + String(repeating: "abc", count: 4_000), shotID: "a", source: nil, time: .zero) }
        let packet = try MediaBatch(reviews: notes).packet(projectID: "demo")
        let document = String(decoding: packet.document, as: UTF8.self)
        for note in notes { #expect(document.contains(note.id)) }
        #expect(!document.contains("SECRET") && document.contains(#""generations" : ["#))
        #expect(packet.message.hasPrefix("New batch of tasks is ready in the storyboard: 9 reviews.\n"))
        #expect(packet.message.contains("storyboard batch \(packet.code)`") && packet.message.contains("shepherdr-storyboard-review skill"))
        #expect(packet.message.utf8.count < 400 && !packet.message.contains("SECRET"))
        #expect(packet.code.count == 16 && MediaFiles.hash(packet.document).hasPrefix(packet.code))
        var shot = MediaShot(id: "s", number: "s07", title: "S")
        shot.generation = MediaGeneration(provider: "Acme", model: "v2", prompt: "Rain", estimate: "3 credits")
        shot.assets = [MediaReference(path: "first.png", role: .frame)]
        let run = MediaRun(shot, cutID: "")
        let paid = try text(MediaBatch(reviews: [], generations: [run]))
        #expect(paid.contains("Acme") && paid.contains("3 credits") && paid.contains(run.reviews[0].id) && paid.contains("first.png"))
        #expect(paid.contains(#""lipSync" : false"#))
        #expect(MediaBatch(reviews: [notes[0]], generations: [run], preparations: [shot]).summary ==
            "New batch of tasks is ready in the storyboard: 1 review, 1 scene to prepare, and 1 approved generation.")
        shot.lipSync = true
        shot.generation?.options = ["resolution": "1080p"]
        for text in [try text(MediaBatch(reviews: [], generations: [MediaRun(shot, cutID: "")])), try text(MediaBatch(reviews: [], preparations: [shot]))] {
            #expect(text.contains(#""lipSync" : true"#) && text.contains(#""resolution" : "1080p""#))
        }
        #expect(throws: MediaProblem.self) { try MediaBatch(reviews: []).packet(projectID: "demo") }
        #expect(throws: MediaProblem.self) { try MediaBatch(reviews: notes + notes).packet(projectID: "demo") }
        var closed = notes[0]
        closed.accept()
        #expect(throws: MediaProblem.self) { try MediaBatch(reviews: [closed]).packet(projectID: "demo") }
    }

    /// Several attempts at a clip are one conversation, until the director accepts it.
    @Test func anotherRunContinuesTheSameTask() {
        var shot = MediaShot(id: "s", title: "S")
        shot.generation = MediaGeneration(provider: "Acme", model: "v2", estimate: "3 credits")
        var task = MediaRun(shot, cutID: "").reviews[0]
        #expect(task.isGeneration && task.wholeScene == true && task.text == "Generate the clip · Acme · v2 · 3 credits")
        // An edit by the agent has no terms, only what the director described.
        var edit = shot
        edit.generation = MediaGeneration(provider: MediaGeneration.agent, prompt: "Singer over the skyline, chroma key")
        #expect(MediaRun(edit, cutID: "").reviews[0].text == "Edit the clip · Singer over the skyline, chroma key")
        task.markSent()
        task.done = "2026-01-01T00:00:00Z"
        let again = MediaRun(shot, continuing: [task], cutID: "").reviews[0]
        #expect(again.id == task.id && again.stage == .pending && again.comments?.map(\.text) == [task.text])
        task.reopen(with: "Slower")
        #expect(MediaRun(shot, continuing: [task], cutID: "").reviews[0].comments?.map(\.text) == ["Slower"])
    }

    /// The agent can publish at any moment. A stamp must never vouch for a file we didn't load.
    @Test func aStampOnlyCoversTheDocumentThatWasRead() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let repo = MediaRepository(root: root), url = root.appendingPathComponent(MediaRepository.path), start = board()
        _ = try await repo.save(start, replacing: nil)
        let base = try #require(try await repo.read())
        let versions = try (0..<2).map { n in
            var next = start
            next.shots[0].title = "Agent \(n)"
            return try MediaRepository.encoded(next, preserving: nil)
        }
        let agent = Task.detached {
            var n = 0
            while !Task.isCancelled { try versions[n % 2].write(to: url, options: .atomic); n += 1 }
        }
        defer { agent.cancel() }
        for _ in 0..<400 {
            let result = try await repo.synchronize(start, base: base.document, writing: false)
            let before = MediaFiles.Stamp(url), disk = try Data(contentsOf: url)
            if let stamp = result.stamp, stamp == before, before == MediaFiles.Stamp(url) { #expect(disk == result.document) }
        }
        agent.cancel()
        _ = await agent.result
        #expect(try await repo.synchronize(start, base: base.document, writing: false).stamp == MediaFiles.Stamp(url))
    }

    @Test func aPriceIsShownOnlyForTheChoicesItCovers() throws {
        let data = Data("""
        {"providers":[{"name":"Acme","models":[{"id":"v2","estimate":"35","lipSync":true,
          "options":[{"id":"resolution","values":["720p","1080p"],"default":"720p"},{"id":"fps","values":[24,30]}],
          "prices":[{"options":{"resolution":"1080p"},"estimate":"50"},{"options":{"resolution":"1080p","lipSync":true},"estimate":"60"},
                    {"options":{"resolution":"1080p","fps":30,"lipSync":"on"},"estimate":"70"}]},{"id":"mute","estimate":"9","lipSync":false}]}]}
        """.utf8)
        let models = try #require(try JSONDecoder().decode(MediaProviders.self, from: data).providers.first?.models)
        let model = models[0]
        #expect(model.estimate(nil, lipSync: false) == "35")
        #expect(model.estimate(["resolution": "720p"], lipSync: false) == "35")
        #expect(model.estimate(["resolution": "1080p"], lipSync: false) == "50")
        #expect(model.estimate(["resolution": "1080p"], lipSync: true) == "60")
        #expect(model.estimate(["resolution": "1080p", "fps": "30"], lipSync: true) == "70")
        // Never a price that leaves something out.
        #expect(model.estimate(nil, lipSync: true) == nil)
        #expect(model.estimate(["fps": "30"], lipSync: false) == nil)
        #expect(model.estimate(["resolution": "8K"], lipSync: false) == nil)
        #expect(models[1].estimate(nil, lipSync: true) == nil && models[1].estimate(nil, lipSync: false) == "9")
        #expect(model.keeping(["resolution": "1080p", "fps": "60", "seed": "1"]) == ["resolution": "1080p"])
        // Agents write numbers and booleans by hand too.
        let run = try JSONDecoder().decode(MediaGeneration.self, from: Data(#"{"provider":"Acme","options":{"fps":24,"audio":true}}"#.utf8))
        #expect(run.options == ["fps": "24", "audio": "on"])
    }

    @Test func approvalTermsChangeWithAnythingThatChangesTheRun() {
        var shot = MediaShot(id: "s", title: "S")
        #expect(shot.generationFingerprint == nil)
        shot.generation = MediaGeneration(provider: "Acme", model: "v2", prompt: "Rain", estimate: "3 credits")
        var seen = Set([shot.generationFingerprint])
        func changed(_ edit: (inout MediaShot) -> Void) -> Bool {
            edit(&shot)
            return seen.insert(shot.generationFingerprint).inserted
        }
        #expect(changed { $0.generation?.model = "v3" })
        #expect(changed { $0.generation?.prompt = "Snow" })
        #expect(changed { $0.generation?.estimate = "9 credits" })
        #expect(changed { $0.duration = MediaTime(seconds: 9) })
        #expect(changed { $0.lipSync = true })
        #expect(!changed { $0.lipSync = true })
        #expect(changed { $0.generation?.options = ["resolution": "1080p"] })
        #expect(changed { $0.generation?.options = ["resolution": "720p"] })
        #expect(changed { $0.assets = [MediaReference(id: "a", path: "ref.png"), MediaReference(id: "b", path: "two.png")] })
        #expect(changed { $0.assign(.concept, to: "a") })
        #expect(changed { $0.assign(.concept, to: "b") })
    }

    @Test func oneConceptPerSceneFillsTheCutUntilThereIsATake() throws {
        var shot = MediaShot(id: "s", title: "S")
        let first = MediaReference(path: "one.png"), second = MediaReference(path: "two.png")
        shot.assets = [first, second, MediaReference(path: "set.blend")]
        #expect(shot.picture == nil && shot.assets(.source).map(\.path) == ["set.blend"])
        shot.assign(.concept, to: first.id)
        #expect(shot.picture?.path == "one.png")
        shot.assign(.concept, to: second.id)
        #expect(shot.concept?.path == "two.png" && shot.assets?.filter { $0.role == .concept }.count == 1)
        let take = MediaTake(path: "clip.mp4")
        shot.takes = [take]
        shot.selectedID = take.id
        #expect(shot.picture?.path == "clip.mp4")
        try MediaProject(shots: [shot]).validate()
    }
}
