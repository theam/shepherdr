@preconcurrency import AVFoundation
import AppKit
import SwiftUI
import AudioToolbox
import Foundation
@testable import ShepherdrCore
import Testing
@testable import ShepherdrApp

private actor StudioClient: HerdrClient {
    let root: URL
    var prompts = [String]()
    var state: AgentState = .idle
    var failAfterAccepting = false
    func configure(_ state: AgentState, fail: Bool = false) {
        self.state = state
        failAfterAccepting = fail
    }
    init(_ root: URL) { self.root = root }
    func machines() async throws -> [Machine] { [] }
    func snapshot(for machine: Machine) async throws -> MachineSnapshot {
        let agent = Agent(id: .init(machineID: machine.id, terminalID: "term-local"), name: "color",
                          kind: "codex", state: state, reportedState: state.rawValue, workspaceID: "test",
                          workspaceName: "Film", tabID: "tab", tabName: "Color", paneID: "test:p1",
                          directory: root.path, project: nil, summary: nil, isLaunchPending: false)
        return MachineSnapshot(version: "test", protocolVersion: 22, workspaces: [], agents: [agent])
    }
    func prompt(paneID: String, text: String, on machine: Machine) async throws {
        prompts.append("\(machine.id)/\(paneID) \(text)")
        if failAfterAccepting { throw MediaProblem("Transport failed") }
    }
}

// Each end-to-end case can open multiple players and export a real clip.
// Avoid competing for the runner's decoders across unrelated editor tests.
@MainActor @Suite(.serialized)
struct MediaStudioTests {
    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return MediaFiles.canonicalRoot(root)
    }

    private func wait(until finished: () -> Bool) async throws {
        let limit = ContinuousClock.now.advanced(by: .seconds(10))
        while !finished() {
            guard ContinuousClock.now < limit else { throw MediaProblem("Timed out waiting for an editor operation.") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func movie(_ name: String, in root: URL) async throws {
        let shot = MediaShot(id: name, title: name, duration: MediaTime(seconds: 2))
        let draft = try await MediaPreview.build(root: root, shots: [shot], soundtrack: nil)
        try await draft.export(to: root.appendingPathComponent(name))
    }

    private func writeSilence(in root: URL) throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000))
        buffer.frameLength = 48_000
        let samples = try #require(buffer.floatChannelData)
        samples[0].initialize(repeating: 0, count: 48_000)
        try AVAudioFile(forWriting: root.appendingPathComponent("song.wav"), settings: format.settings).write(from: buffer)
    }

    /// What the message points at, once checked against its code.
    private func batch(_ message: String?, in root: URL) throws -> String {
        let text = try #require(message)
        let start = try #require(text.range(of: "storyboard batch ")).upperBound
        let code = String(text[start...].prefix(16))
        let data = try Data(contentsOf: root.appendingPathComponent("storyboard/batches/\(code).json"))
        #expect(MediaFiles.hash(data).hasPrefix(code))
        return String(decoding: data, as: UTF8.self)
    }

    /// The whole path of one review: written, confirmed and sent.
    private func send(_ draft: MediaNoteDraft, _ text: String, frame: Bool, _ studio: MediaStudio, _ cluster: ClusterStore) async {
        studio.addReview(draft, text: text, includeFrame: frame)
        await studio.waitForJob()
        studio.dispatchBatch(to: studio.recipient, through: cluster)
        await studio.waitForJob()
    }

    @Test func startsEmptyWithoutAPlayerOrAnAgent() {
        let studio = MediaStudio()
        #expect(studio.root == nil)
        #expect(studio.playback.player == nil)
        #expect(studio.recipient == nil)
    }
}

extension MediaStudioTests {
    @Test func reviewToProposalToSelectedCutWithARealDecoderAndMockRecipient() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try await movie("original.mp4", in: root)
        let repo = MediaRepository(root: root), client = StudioClient(root)
        let cluster = ClusterStore(client: client)
        await cluster.refresh()
        let row = try #require(cluster.agents.first)
        let target = try #require(MediaRecipient(row, root: root))
        let a = MediaTake(path: "original.mp4", inPoint: MediaTime(seconds: 0.4),
                          sha256: try await MediaFiles.digest(root.appendingPathComponent("original.mp4")))
        let shot = MediaShot(id: "S4", title: "Flight", duration: MediaTime(seconds: 1), takes: [a], selectedID: a.id)
        let original = MediaProject(shots: [shot])
        let first = try await repo.save(original, replacing: nil)
        let studio = MediaStudio(), viewer = studio.playback
        defer { viewer.reset() }
        studio.open(root, from: row)
        try await wait { studio.busy == nil && !viewer.seeking }
        #expect(studio.surface == .storyboard && viewer.a == nil)
        #expect(studio.recipient == target)
        studio.select(shot)
        try await wait { !viewer.seeking }
        #expect(studio.problem == nil)
        #expect(try await repo.read()?.revision == first)
        #expect(viewer.current.cmTime == a.inPoint.cmTime)
        studio.showCut(at: MediaTime(seconds: 0.2))
        try await wait { !viewer.building && !viewer.seeking }
        #expect(viewer.canInspectCut)
        studio.showSource()
        try await wait { !viewer.seeking }
        #expect(viewer.current.cmTime == CMTime(value: 3, timescale: 5))
        viewer.region = MediaRegion(from: CGPoint(x: 35, y: 170), to: CGPoint(x: 63, y: 222),
                                    in: CGRect(x: 0, y: 0, width: 640, height: 360), width: 1280, height: 720)
        studio.composeNote()
        let draft = try #require(studio.noteDraft)
        await send(draft, "Adjust just this edge", frame: true, studio, cluster)
        #expect(studio.problem == nil)
        let note = try #require(try await repo.read()?.project.reviews.first)
        #expect(note.region?.x == 70)
        #expect(note.cutTime?.cmTime == CMTime(value: 1, timescale: 5))
        #expect(note.cutID == original.cut.id)
        #expect(note.source?.sha256 != nil && note.frameSHA256 != nil)
        let sent = await client.prompts
        #expect(sent.count == 1)
        #expect(sent.first?.contains("local/test:p1") == true)
        #expect(sent.first?.contains("New batch of tasks is ready in the storyboard: 1 review.") == true)
        #expect(try batch(sent.first, in: root).contains(note.id))
        #expect(note.stage == .sent && studio.nextReviews.isEmpty)
        #expect(studio.reviewCues.map(\.time) == [note.time])
        studio.showCut()
        try await wait { !viewer.building && !viewer.seeking }
        #expect(studio.reviewCues.first?.id == note.id)
        #expect(studio.reviewCues.first?.time.cmTime == note.cutTime?.cmTime)
        studio.accept(note)
        #expect(studio.reviewCues.isEmpty)
        studio.reopen(note)
        #expect(studio.reviewCues.count == 1 && studio.nextReviews.map(\.id) == [note.id])
        await studio.flush()

        // Simulate an existing agent writing files in its own checkout. No GUI or SDK needed.
        try await movie("fix.mp4", in: root)
        let digest = try await MediaFiles.digest(root.appendingPathComponent("fix.mp4"))
        let response = MediaPresentation(projectID: original.id, reviewID: note.id, shotID: nil, message: "Extra lead-in",
                                         path: "fix.mp4", sha256: digest, time: MediaTime(seconds: 0.8))
        let inbox = root.appendingPathComponent("storyboard/inbox")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        try JSONEncoder().encode(response).write(to: inbox.appendingPathComponent("proposed.json"))
        studio.refresh()
        try await wait { studio.busy == nil && !viewer.seeking }
        let proposal = try #require(studio.inbox?.proposals.first)
        studio.present(proposal)
        try await wait { !viewer.seeking && viewer.b?.frame != nil }
        #expect(viewer.b?.frame?.time.cmTime == CMTime(value: 4, timescale: 5))
        studio.linkReply(proposal)
        try await wait { studio.busy == nil }
        #expect(studio.project.cut == original.cut)
        #expect(studio.review?.replies == [proposal])
        #expect(studio.inbox?.proposals.isEmpty == true)
        let replacement = try #require(viewer.b)
        studio.use(replacement, as: .select)
        try await wait { studio.busy == nil && !viewer.seeking }
        #expect(studio.shot?.selected?.sha256 == digest)
        #expect(studio.shot?.selected?.inPoint.cmTime == CMTime(value: 3, timescale: 5))
        #expect(studio.project.reviews.first?.resolved == nil)
        #expect(studio.project.reviews.first?.source?.path == "original.mp4")
        studio.showCut(at: .zero)
        try await wait { !viewer.building && !viewer.seeking }
        #expect(viewer.built == studio.project.cut)
        #expect(viewer.preview?.warnings.isEmpty == true)
        // The picture was replaced. The review stays at its moment of the scene, as approximate.
        #expect(studio.reviewCues.first?.exact == false && studio.reviewCues.first?.time.seconds == 0.2)
        studio.accept(note)
        await studio.flush()
        let reloaded = try #require(try await repo.read())
        #expect(reloaded.project.reviews.first?.resolved != nil)
        #expect(reloaded.project.shots.first?.selected?.sha256 == digest)
        #expect(await client.prompts.count == 1)

        // After the original disappears the saved frame is evidence, never a new take.
        try FileManager.default.removeItem(at: root.appendingPathComponent("original.mp4"))
        studio.present(proposal)
        try await wait { !viewer.seeking && viewer.a?.error != nil }
        studio.showEvidence(note)
        try await wait { !viewer.seeking && viewer.b?.frame != nil }
        #expect(viewer.a?.frame != nil && viewer.a?.isEvidence == true)
        #expect(viewer.region == note.region)
        #expect(viewer.b?.frame?.time.cmTime == CMTime(value: 4, timescale: 5))
        #expect(!viewer.canReview)
        studio.refresh()
        try await wait { studio.busy == nil && !viewer.seeking && viewer.b?.frame != nil }
        #expect(viewer.a?.error == nil && viewer.region == note.region)
        #expect(viewer.b?.frame?.time.cmTime == CMTime(value: 4, timescale: 5))
        let current = try #require(studio.review)
        #expect(current.stage == .accepted && studio.batchCount == 0)
        studio.dispatchBatch(to: target, through: cluster)
        #expect(studio.problem != nil)
        #expect(await client.prompts.count == 1)
        let evidence = try #require(note.framePath)
        try Data("changed".utf8).write(to: root.appendingPathComponent(evidence))
        studio.refresh()
        try await wait { studio.busy == nil && !viewer.seeking }
        #expect(viewer.a?.error != nil && viewer.a?.frame == nil)
    }

    @Test func comparisonNeverOffersTheLastFrameWhileSeekingANewPair() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try await movie("one.mp4", in: root)
        let viewer = MediaPlayback()
        defer { viewer.reset() }
        let a = MediaTake(path: "one.mp4", inPoint: MediaTime(seconds: 0.4))
        let b = MediaTake(path: "one.mp4", inPoint: MediaTime(seconds: 0.2))
        viewer.open(a, in: root, at: MediaTime(seconds: 0.605))
        viewer.compare(b, in: root)
        try await wait { !viewer.seeking && viewer.b?.frame != nil }
        #expect(viewer.b?.frame?.time.cmTime == CMTime(value: 2, timescale: 5))
        for i in [3, 10, 4, 8, 2, 6] {
            viewer.seek(MediaTime(seconds: Double(i) / 10 + 0.01))
            #expect(viewer.b?.frame == nil && !viewer.canReview)
            try await wait { !viewer.seeking && viewer.b?.frame != nil }
            #expect(viewer.b?.frame?.time.cmTime == CMTime(value: Int64(i - 2), timescale: 10))
        }
        viewer.seek(.zero)
        try await wait { !viewer.seeking }
        #expect(viewer.unmatched && viewer.b?.frame == nil)
    }

    @Test func bMovesOnItsOwnAndKeepsItsDistanceOnlyWhileLinked() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try await movie("one.mp4", in: root)
        let viewer = MediaPlayback()
        defer { viewer.reset() }
        func settled() async throws { try await wait { !viewer.seeking && viewer.b?.frame != nil && viewer.b?.decoding == false } }
        func times() -> [CMTime?] { [viewer.a?.frame?.time.cmTime, viewer.b?.frame?.time.cmTime] }
        func tenths(_ a: Int64, _ b: Int64) -> [CMTime?] { [CMTime(value: a, timescale: 10), CMTime(value: b, timescale: 10)] }
        // B is placed on its own clock while A still opens.
        viewer.open(MediaTake(path: "one.mp4"), in: root, at: MediaTime(seconds: 1.01))
        viewer.compare(MediaTake(path: "one.mp4"), in: root, at: MediaTime(seconds: 0.51), linked: false)
        try await settled()
        #expect(times() == tenths(10, 5))
        viewer.seek(MediaTime(seconds: 0.31))
        #expect(viewer.b?.frame != nil)
        try await settled()
        #expect(times() == tenths(3, 5) && !viewer.unmatched)
        viewer.moveB(to: MediaTime(seconds: 0.81))
        try await settled()
        #expect(times() == tenths(3, 8))
        viewer.stepB(-1)
        try await wait { viewer.b?.decoding == false && viewer.b?.frame?.time.cmTime != CMTime(value: 8, timescale: 10) }
        #expect(times() == [CMTime(value: 3, timescale: 10), CMTime(value: 23, timescale: 30)])
        viewer.moveB(to: MediaTime(seconds: 0.81))
        try await settled()
        viewer.linked = true
        viewer.seek(MediaTime(seconds: 0.61))
        try await settled()
        #expect(times() == tenths(6, 11))
        // The end of B is its last picture, never an empty side.
        viewer.moveB(to: MediaTime(seconds: 9))
        try await settled()
        #expect(!viewer.unmatched)
    }

    @Test func twoScenesOpenWhereTheyMeetAndGoBackToTheCut() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["one", "two", "alt"] { try await movie("\(name).mp4", in: root) }
        func take(_ name: String, from start: Double) -> MediaTake { MediaTake(path: "\(name).mp4", inPoint: MediaTime(seconds: start)) }
        let first = take("one", from: 0.5), other = take("alt", from: 0.2), second = take("two", from: 0.3)
        let shots = [MediaShot(id: "one", number: "s01", title: "One", duration: MediaTime(seconds: 1), takes: [first, other], selectedID: first.id),
                     MediaShot(id: "two", number: "s02", title: "Two", duration: MediaTime(seconds: 1), takes: [second], selectedID: second.id),
                     MediaShot(id: "card", number: "s03", title: "Card", duration: MediaTime(seconds: 1))]
        _ = try await MediaRepository(root: root).save(MediaProject(shots: shots), replacing: nil)
        let studio = MediaStudio(), viewer = studio.playback
        defer { viewer.reset() }
        studio.open(root)
        await studio.waitForJob()
        func settled() async throws { try await wait { !viewer.seeking && viewer.a?.frame != nil && viewer.b?.frame != nil && viewer.b?.decoding == false } }
        func times() -> [Double] { [viewer.a, viewer.b].map { (($0?.frame?.time.seconds ?? -1) * 30).rounded() } }
        studio.showCut(at: MediaTime(seconds: 1.5))
        try await wait { viewer.canInspectCut }
        // Asked from the later scene. The cut still reads from left to right.
        studio.compare(shots[1], with: shots[0])
        try await settled()
        #expect(studio.comparison?.a.label == "s01 · one.mp4" && studio.comparison?.b.label == "s02 · two.mp4")
        #expect(times() == [44, 9] && !viewer.linked && studio.shotID == "one")
        // A shows s01, so its review can't borrow the moment of s02 this started from.
        studio.composeNote()
        #expect(studio.noteDraft?.shotID == "one" && studio.noteDraft?.sceneNumber == "s01")
        #expect(studio.noteDraft?.cutTime == nil && studio.noteDraft?.sceneTime == nil)
        studio.noteDraft = nil
        studio.arrange(.starts)
        try await settled()
        #expect(times() == [15, 9] && viewer.linked)
        studio.swapSides()
        try await settled()
        #expect(times() == [9, 15] && studio.comparison?.a.sceneID == "two" && studio.shotID == "two")
        #expect(studio.canReturnToEdit)
        studio.backToCut()
        try await wait { viewer.canInspectCut }
        #expect(viewer.current.cmTime == CMTime(value: 3, timescale: 2) && studio.comparison == nil)
        // A card has no picture. Nothing opens and it says why.
        studio.compare(shots[1], with: shots[2])
        #expect(viewer.isCut && studio.problem != nil)
        studio.problem = nil
        // Another take of the scene on screen, at the same moment of the scene.
        studio.showCut(at: MediaTime(seconds: 0.4))
        try await wait { viewer.canInspectCut }
        studio.compare(with: .init(take: other, in: shots[0]))
        try await settled()
        #expect(times() == [27, 18] && viewer.linked && studio.comparison?.isScenePair == false)
        // Here A is the same moment that was on screen in the cut.
        studio.composeNote()
        #expect(studio.noteDraft?.sceneNumber == "s01" && studio.noteDraft?.cutTime?.cmTime == CMTime(value: 2, timescale: 5))
        studio.noteDraft = nil
        // A loose file shares the clock of A.
        studio.compare(file: "two.mp4")
        try await settled()
        #expect(times() == [27, 27] && studio.comparison?.b.sceneID == nil && studio.canReturnToEdit)
        // Swapped, A is that file at the same time of its own clock, not the scene.
        studio.swapSides()
        try await settled()
        studio.composeNote()
        #expect(studio.noteDraft?.source?.take.path == "two.mp4" && studio.noteDraft?.cutTime == nil && studio.canReturnToEdit)
        studio.noteDraft = nil
    }

    @Test func marksWaitForAPausedDecodedSampleAndSurviveReopen() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try await movie("one.mp4", in: root)
        let studio = MediaStudio(), player = studio.playback
        defer { player.reset() }
        let cluster = ClusterStore(client: StudioClient(root))
        await cluster.refresh()
        studio.open(root.appendingPathComponent("one.mp4"), from: cluster.agents.first)
        try await wait { studio.busy == nil && !player.seeking }
        player.seek(MediaTime(seconds: 0.155))
        player.markIn()
        #expect(player.start == nil)
        try await wait { !player.seeking }
        player.markIn()
        let start = try #require(player.start)
        #expect(start.cmTime == CMTime(value: 4, timescale: 30))
        player.seek(MediaTime(seconds: 0.676))
        try await wait { !player.seeking }
        player.markOut()
        try await wait { !player.seeking }
        studio.composeNote()
        let draft = try #require(studio.noteDraft)
        await send(draft, "Check sync", frame: false, studio, cluster)
        let review = try #require(studio.project.reviews.first)
        #expect(studio.reviewCues.map(\.time) == [review.time])
        studio.showReview(review)
        try await wait { !player.seeking }
        #expect(player.a?.error == nil)
        #expect(player.current == start && player.end == review.end)
        let source = try #require(player.a)
        studio.use(source, as: .append)
        try await wait { studio.busy == nil && !player.seeking }
        #expect(studio.shot?.selected?.inPoint == start)
        #expect(studio.shot?.duration.cmTime == CMTime(value: 16, timescale: 30))
        studio.use(source, as: .alternative)
        try await wait { studio.busy == nil }
        #expect(studio.shot?.selected?.inPoint == start)
    }

    @Test func undoRedoSplitAndReorderKeepTheTotalDurationAndSourceFiles() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let studio = MediaStudio(), player = studio.playback
        defer { player.reset() }
        studio.open(root)
        try await wait { studio.busy == nil }
        studio.editShot(MediaShot(title: "One"))
        studio.editShot(MediaShot(title: "Two"))
        let id = try #require(studio.shotID)
        studio.move(id, to: 0)
        #expect(studio.project.shots.first?.title == "Two")
        studio.undo()
        #expect(studio.project.shots.first?.title == "One")
        studio.redo()
        #expect(studio.project.shots.first?.title == "Two")
        studio.showCut(at: MediaTime(seconds: 2))
        try await wait { !player.building && !player.seeking }
        studio.splitHere()
        #expect(studio.project.shots.count == 3)
        #expect(studio.timeline.duration.seconds == 8)
        studio.undo()
        #expect(studio.project.shots.count == 2)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    @Test func oneActionReviewsThePictureOrTheSoundtrackOnItsOwnClock() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try await movie("clip.mp4", in: root)
        try writeSilence(in: root)
        let take = MediaTake(path: "clip.mp4", inPoint: MediaTime(seconds: 0.4))
        let shot = MediaShot(title: "Flight", duration: MediaTime(seconds: 1), takes: [take], selectedID: take.id)
        let music = MediaTake(path: "song.wav", inPoint: MediaTime(seconds: 0.25))
        let project = MediaProject(shots: [shot], soundtrack: music)
        let repo = MediaRepository(root: root)
        let before = try await repo.save(project, replacing: nil)
        let studio = MediaStudio(), viewer = studio.playback
        defer { viewer.reset() }
        studio.open(root)
        try await wait { studio.busy == nil && !viewer.seeking }
        studio.showCut(at: MediaTime(seconds: 0.2))
        try await wait { !viewer.building && !viewer.seeking }
        #expect(studio.hasMusicHere && studio.hasPictureHere)
        let preview = try #require(viewer.preview)
        // A seek can finish before AVFoundation has selected tracks. Only check
        // isEnabled on a ready item while it is actually attached to a player.
        try await wait { preview.item.status != .unknown }
        #expect(preview.item.status == .readyToPlay)
        #expect(preview.item.tracks.contains { $0.assetTrack?.mediaType == .audio && $0.isEnabled })
        viewer.toggleSound()
        try await wait { !viewer.seeking }
        #expect(viewer.current.cmTime == CMTime(value: 6, timescale: 30))
        let silent = try #require(viewer.player?.currentItem)
        #expect(try await silent.asset.loadTracks(withMediaType: .audio).isEmpty)
        viewer.player?.isMuted = true
        viewer.toggle()
        try await wait { viewer.playing && viewer.current.seconds >= 0.32 }
        #expect(viewer.pictureOnly)
        #expect(try await preview.item.asset.loadTracks(withMediaType: .audio).count == 1)
        viewer.pause()
        try await wait { !viewer.seeking }
        var numbered = project
        numbered.assignSceneNumbers()
        #expect(studio.project == numbered)
        let export = root.appendingPathComponent("with-sound.mp4")
        try await preview.export(to: export)
        #expect(try await AVURLAsset(url: export).loadTracks(withMediaType: .audio).count == 1)
        viewer.toggleSound()
        try await wait { !viewer.seeking }
        let restored = try #require(viewer.player?.currentItem)
        try await wait { restored.status != .unknown }
        #expect(restored.status == .readyToPlay)
        #expect(restored.tracks.contains { $0.assetTrack?.mediaType == .audio && $0.isEnabled })
        viewer.seek(MediaTime(seconds: 0.2))
        try await wait { !viewer.seeking }
        studio.reviewHere()
        try await wait { studio.busy == nil && !viewer.seeking }
        #expect(viewer.isCut && studio.surface == .finalCut)
        let frame = try #require(studio.noteDraft)
        #expect(frame.at.cmTime == CMTime(value: 3, timescale: 5))
        #expect(frame.frame?.time == frame.at && frame.shotID == shot.id)
        studio.noteDraft = nil
        studio.showCut()
        try await wait { !viewer.building && !viewer.seeking }
        #expect(viewer.current.cmTime == CMTime(value: 1, timescale: 5))
        studio.showSource(soundtrack: true, review: true)
        try await wait { studio.busy == nil && !viewer.seeking }
        let audio = try #require(studio.noteDraft)
        #expect(audio.source?.take == music && audio.shotID == nil)
        #expect(audio.at == MediaTime(value: 21_600, timescale: 48_000))
        #expect(audio.cutTime == frame.cutTime && audio.cutID == frame.cutID)
        // An older sheet must never submit a new review on behalf of the current selection.
        studio.addReview(frame, text: "Wrong target", includeFrame: true)
        #expect(studio.problem != nil && studio.noteDraft?.id == audio.id)
        #expect(try await repo.read()?.revision == before)
        studio.noteDraft = nil
        #expect(viewer.isCut)
        studio.showSource(soundtrack: true)
        try await wait { !viewer.seeking }
        viewer.seek(MediaTime(seconds: 0.6))
        try await wait { !viewer.seeking }
        studio.refresh()
        try await wait { studio.busy == nil && !viewer.seeking }
        studio.composeNote()
        let moved = try #require(studio.noteDraft)
        #expect(moved.cutTime == nil && moved.cutID == nil)
        studio.noteDraft = nil
        studio.showCut(at: MediaTime(seconds: 0.9))
        try await wait { !viewer.building && !viewer.seeking }
        #expect(studio.hasPictureHere && !studio.hasMusicHere)
        studio.showSource()
        try await wait { !viewer.seeking }
        let url = root.appendingPathComponent("clip.mp4")
        try Data(contentsOf: url).write(to: url, options: .atomic)
        viewer.seek(.zero)
        try await wait { !viewer.seeking }
        #expect(viewer.a?.error != nil && !viewer.canMark)
    }

    @Test func reviewWhilePlayingFreezesTheSceneWithoutLeavingTheRender() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try await movie("clip.mp4", in: root)
        let take = MediaTake(path: "clip.mp4")
        let scene = MediaShot(number: "s01", title: "Flight", duration: MediaTime(seconds: 1.8), takes: [take], selectedID: take.id)
        let studio = MediaStudio(), viewer = studio.playback
        defer { viewer.reset() }
        studio.open(root)
        try await wait { studio.busy == nil }
        studio.editShot(scene)
        studio.showScene(scene)
        try await wait { !viewer.building && !viewer.seeking }
        viewer.toggle()
        try await wait { viewer.playing && viewer.current.seconds >= 0.1 }
        studio.reviewHere()
        try await wait { studio.noteDraft != nil }
        let draft = try #require(studio.noteDraft)
        #expect(!viewer.playing && viewer.isCut && !viewer.seeking)
        #expect(draft.sceneTime == viewer.current && draft.cutTime?.cmTime == viewer.current.cmTime)
        #expect(draft.frame?.time == draft.at && draft.at.seconds > 0)
    }

    @Test func busyFeedbackWaitsForTheLinkedAgentAndNeverRetriesAnUncertainPrompt() async throws {
        for scenario in ["delivered", "unconfirmed", "cancelled", "changed"] {
            let root = try folder()
            defer { try? FileManager.default.removeItem(at: root) }
            let client = StudioClient(root), cluster = ClusterStore(client: client)
            await client.configure(.working)
            await cluster.refresh()
            let row = try #require(cluster.agents.first)
            let studio = MediaStudio(), viewer = studio.playback
            defer { viewer.reset() }
            studio.open(root, from: row)
            try await wait { studio.busy == nil }
            studio.editShot(MediaShot(number: "s01", title: "Future scene"))
            let scene = try #require(studio.shot)
            studio.showScene(scene)
            try await wait { !viewer.building && !viewer.seeking }
            studio.reviewHere()
            let draft = try #require(studio.noteDraft)
            await send(draft, "Wait for the signal", frame: false, studio, cluster)
            #expect(studio.pendingReviews.count == 1 && studio.noteDraft == nil)
            #expect(await client.prompts.isEmpty)
            let saved = try #require(try await MediaRepository(root: root).read()?.project.reviews.first)
            #expect(saved.id == studio.pendingReviews.first?.id)
            // Nothing about a queued review can change under the agent.
            studio.editReview(saved)
            studio.deleteReview(saved)
            studio.accept(saved)
            #expect(studio.noteDraft == nil && studio.project.reviews == [saved])
            studio.problem = nil
            if scenario == "cancelled" { studio.cancelPendingReviews() }
            if scenario == "changed" { studio.recipient = nil }
            await client.configure(.idle, fail: scenario == "unconfirmed")
            await cluster.refresh()
            studio.deliverPending(through: cluster)
            studio.deliverPending(through: cluster)
            try await wait { studio.busy == nil }
            #expect(studio.pendingReviews.isEmpty)
            if scenario == "unconfirmed" {
                #expect(studio.problem?.contains("Delivery unconfirmed") == true)
            }
            // An uncertain delivery counts as sent, so it never goes out twice by itself.
            let received = ["delivered", "unconfirmed"].contains(scenario)
            #expect(studio.nextReviews.isEmpty == received)
            studio.deliverPending(through: cluster)
            let attempts = await client.prompts
            #expect(attempts.count == (["cancelled", "changed"].contains(scenario) ? 0 : 1))
            #expect(studio.project.reviews.first?.stage == (received ? .sent : .pending))
        }
    }

    @Test func sceneAndFinalPreviewShareAnAnchorButKeepIndependentPlayerClocks() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try await movie("clip.mp4", in: root)
        try writeSilence(in: root)
        let client = StudioClient(root), cluster = ClusterStore(client: client)
        await cluster.refresh()
        let agent = try #require(cluster.agents.first)
        let take = MediaTake(path: "clip.mp4", inPoint: MediaTime(seconds: 0.4),
                             sha256: try await MediaFiles.digest(root.appendingPathComponent("clip.mp4")))
        let first = MediaShot(number: "s01", title: "Signal", duration: MediaTime(seconds: 0.3))
        let second = MediaShot(number: "S02", title: "Orbit", duration: MediaTime(seconds: 0.5),
                               takes: [take], selectedID: take.id)
        let music = MediaTake(path: "song.wav", inPoint: MediaTime(seconds: 0.1))
        let board = MediaProject(shots: [first, second], soundtrack: music)
        let repo = MediaRepository(root: root), studio = MediaStudio(), viewer = studio.playback
        defer { viewer.reset() }
        _ = try await repo.save(board, replacing: nil)
        studio.open(root, from: agent)
        try await wait { studio.busy == nil }
        studio.showScene(second, at: MediaTime(seconds: 0.2))
        try await wait { !viewer.building && !viewer.seeking }
        #expect(viewer.duration.seconds == 0.5)
        #expect(studio.cutPosition?.seconds == 0.5 && studio.activeSpan?.id == second.id)
        #expect(viewer.preview?.soundtrackTime(at: viewer.current)?.seconds == 0.6)
        studio.reviewHere()
        try await wait { studio.busy == nil }
        let draft = try #require(studio.noteDraft)
        #expect(draft.at.seconds == 0.6 && draft.sceneTime?.seconds == 0.2 && draft.cutTime?.seconds == 0.5)
        #expect(draft.shotID == second.id && draft.sceneNumber == "S02")
        #expect(draft.view == .scene && draft.cutID == board.cut.id && viewer.isCut)
        await send(draft, "Softer light", frame: true, studio, cluster)
        #expect(studio.problem == nil)
        #expect(viewer.isCut && studio.reviewCues.first?.time.seconds == 0.2)
        let note = try #require(try await repo.read()?.project.reviews.first)
        #expect(note.source?.sha256 == take.sha256 && note.frameSHA256 != nil)
        studio.showCut(at: MediaTime(seconds: 0.5))
        try await wait { !viewer.building && !viewer.seeking }
        #expect(studio.surface == .finalCut && viewer.duration.seconds == 0.9)
        #expect(studio.reviewCues.first?.time.seconds == 0.5)
        studio.reviewHere()
        try await wait { studio.busy == nil }
        let global = try #require(studio.noteDraft)
        #expect(global.view == .finalCut && global.at == draft.at && global.cutID == draft.cutID)
        #expect(global.sceneTime?.cmTime == draft.sceneTime?.cmTime && global.shotID == draft.shotID)
        studio.noteDraft = nil
        viewer.seek(MediaTime(value: 25, timescale: 30))
        try await wait { !viewer.seeking }
        #expect(studio.activeSpan == nil && studio.hasMusicHere)
        studio.reviewHere()
        try await wait { studio.busy == nil }
        let tail = try #require(studio.noteDraft)
        #expect(tail.shotID == nil && tail.source?.take.path == "song.wav")
        #expect(tail.cutTime?.cmTime == CMTime(value: 25, timescale: 30))
        studio.noteDraft = nil
        studio.showScene(first, at: MediaTime(seconds: 0.1))
        try await wait { !viewer.building && !viewer.seeking }
        studio.reviewHere()
        let slate = try #require(studio.noteDraft)
        #expect(slate.source == nil && slate.sceneNumber == "s01" && slate.cutTime?.seconds == 0.1)
        await send(slate, "Hold this for a beat", frame: false, studio, cluster)
        let saved = try #require(try await repo.read()?.project.reviews.last)
        #expect(saved.source == nil && saved.shotID == first.id && saved.cutID == board.cut.id)
        #expect(await client.prompts.count == 2)
        #expect(studio.reviewCues.first?.time.seconds == 0.1)
        let sent = try #require(studio.project.reviews.first)
        #expect(sent.id == note.id)
        studio.showBoard()
        studio.split(second, into: 3)
        #expect(studio.project.shots.map(\.code) == ["s01", "s02a", "s02b", "s02c"])
        #expect(studio.project.shots[2].owns(note))
        #expect(studio.project.reviews.first == sent)
        // The mark follows the picture into whichever part of the split holds it.
        #expect(studio.place(of: note)?.exact == true && studio.place(of: note)?.position.seconds == 0.5)
        studio.save()
        try await wait { studio.busy == nil }
        #expect(try await repo.read()?.project.shots[2].versions?.first?.shotID == second.id)
        studio.showReview(note)
        try await wait { !viewer.seeking }
        #expect(viewer.current == note.time && viewer.a?.take.sha256 == take.sha256)
    }

    @Test func versionsSurviveSaveAndRestoreTheTrimAlongsideLinkedAssets() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let ref = root.appendingPathComponent("rig.blend")
        try Data("rig".utf8).write(to: ref)
        try await movie("clip.mp4", in: root)
        let take = MediaTake(path: "clip.mp4", inPoint: MediaTime(seconds: 0.4),
                             sha256: try await MediaFiles.digest(root.appendingPathComponent("clip.mp4")))
        var scene = MediaShot(number: "s100", title: "Rig", duration: MediaTime(seconds: 0.75),
                              takes: [take], selectedID: take.id)
        let studio = MediaStudio(), viewer = studio.playback
        defer { viewer.reset() }
        studio.open(root)
        try await wait { studio.busy == nil }
        studio.editShot(scene)
        studio.linkReferences([ref, ref], to: scene.id)
        scene = try #require(studio.shot)
        #expect(scene.assets?.map(\.path) == ["rig.blend"] && scene.versions == nil)
        scene.duration = MediaTime(seconds: 0.5)
        scene.takes[0].inPoint = MediaTime(seconds: 1)
        studio.editShot(scene)
        studio.save()
        try await wait { studio.busy == nil }
        studio.open(root)
        try await wait { studio.busy == nil }
        let current = try #require(studio.shot)
        let older = try #require(current.versions?.first)
        #expect(older.take == take && older.number == "s100" && older.duration.seconds == 0.75)
        studio.showScene(current, at: MediaTime(seconds: 0.2), version: older)
        try await wait { !viewer.building && !viewer.seeking }
        #expect(viewer.duration.seconds == 0.75 && studio.cutPosition == nil)
        studio.reviewHere()
        try await wait { studio.busy == nil }
        #expect(studio.noteDraft?.versionID == older.id && studio.noteDraft?.at.seconds == 0.6)
        #expect(studio.noteDraft?.cutTime == nil)
        studio.noteDraft = nil
        studio.restoreVersion(older, in: current)
        try await wait { studio.busy == nil && !viewer.building && !viewer.seeking }
        #expect(studio.shot?.selected?.inPoint == take.inPoint)
        #expect(studio.shot?.duration == older.duration && studio.shot?.versions?.count == 2)
        #expect(studio.shot?.assets == current.assets && studio.previous == nil)
        studio.undo()
        #expect(studio.shot?.duration.seconds == 0.5 && studio.shot?.versions?.count == 1)
        #expect(try String(contentsOf: ref, encoding: .utf8) == "rig")
    }

    @Test func pictureOnlyComparisonPlaysBothClipsWithoutOpeningTheirSoundTracks() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try writeSilence(in: root)
        let draft = try await MediaPreview.build(root: root, shots: [], soundtrack: MediaTake(path: "song.wav"))
        let take = MediaTake(path: "with-sound.mp4")
        try await draft.export(to: root.appendingPathComponent(take.path))
        let viewer = MediaPlayback()
        defer { viewer.reset() }
        viewer.open(take, in: root)
        viewer.compare(take, in: root)
        try await wait { !viewer.seeking && viewer.b?.frame != nil }
        let a = try #require(viewer.a), b = try #require(viewer.b)
        viewer.toggleSound()
        viewer.toggle()
        try await wait { viewer.playing && viewer.current.seconds >= 0.12 }
        viewer.pause()
        try await wait { !viewer.seeking && b.frame != nil }
        #expect(viewer.current.cmTime == a.frame?.time.cmTime)
        #expect(a.frame?.time == b.frame?.time)
        for side in [a, b] {
            let item = try #require(side.player?.currentItem)
            #expect(try await item.asset.loadTracks(withMediaType: .audio).isEmpty)
            try await side.prepareOutput(pictureOnly: false, muted: true)
            let restored = try #require(side.player?.currentItem)
            #expect(try await restored.asset.loadTracks(withMediaType: .audio).count == 1)
        }
    }

    @Test func shotNavigationNeverFallsIntoThePreviousDraftFrame() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let studio = MediaStudio(), viewer = studio.playback
        defer { viewer.reset() }
        studio.open(root)
        try await wait { studio.busy == nil }
        studio.editShot(MediaShot(title: "One", duration: MediaTime(seconds: 0.245)))
        studio.editShot(MediaShot(id: "two", title: "Two", duration: MediaTime(seconds: 0.216)))
        studio.showCut()
        try await wait { !viewer.building && !viewer.seeking }
        #expect(viewer.current.cmTime == CMTime(value: 8, timescale: 30))
        #expect(studio.timeline.span(at: viewer.current)?.id == "two")
        let span = try #require(studio.timeline.spans.last)
        studio.goTo(span, near: span.end)
        try await wait { !viewer.seeking }
        #expect(viewer.current.cmTime == CMTime(value: 13, timescale: 30))
        let small = MediaTimeline([span.shot, MediaShot(title: "Flash", duration: MediaTime(seconds: 0.001))])
        let flash = try #require(small.spans.last)
        #expect(MediaPreview.position(in: flash) == nil)
    }

    @Test func loopingReturnsToTheMarkedSampleAndClosingRemovesTheOldClock() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try await movie("loop.mp4", in: root)
        let viewer = MediaPlayback()
        defer { viewer.reset() }
        viewer.open(MediaTake(path: "loop.mp4"), in: root, at: MediaTime(seconds: 0.4))
        try await wait { !viewer.seeking }
        viewer.player?.isMuted = true
        viewer.markIn()
        viewer.seek(MediaTime(seconds: 0.8))
        try await wait { !viewer.seeking }
        viewer.markOut()
        try await wait { !viewer.seeking }
        viewer.loop = true
        viewer.toggle()
        try await wait { viewer.current.seconds >= 0.65 }
        try await wait { viewer.current.seconds < 0.55 }
        #expect(viewer.playing && viewer.current.seconds >= 0.4)
        let oldItem = try #require(viewer.player?.currentItem)
        viewer.reset()
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification, object: oldItem)
        try await Task.sleep(for: .milliseconds(100))
        #expect(viewer.current == .zero && viewer.player == nil && !viewer.playing && viewer.playbackIssue == nil)
    }

    @Test func theLastFrameCanBeIncludedInARangeAndPlayRestartsAfterTheEnd() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try await movie("clip.mp4", in: root)
        let viewer = MediaPlayback()
        defer { viewer.reset() }
        viewer.open(MediaTake(path: "clip.mp4"), in: root, at: MediaTime(seconds: 1.8))
        try await wait { !viewer.seeking }
        let player = try #require(viewer.player)
        player.isMuted = true
        viewer.markIn()
        viewer.markOut(atEnd: true)
        try await wait { !viewer.seeking }
        #expect(viewer.end == viewer.duration)
        viewer.clearMarks()
        viewer.toggle()
        try await wait { !viewer.playing && !viewer.seeking }
        #expect(viewer.current.cmTime < viewer.duration.cmTime)
        viewer.toggle()
        #expect(viewer.current.cmTime == .zero)
        try await wait { viewer.current.seconds > 0.05 && viewer.playing }
        viewer.pause()
        try await wait { !viewer.seeking }
        #expect(viewer.current.seconds < 1.8)
        let item = try #require(player.currentItem)
        let cause = NSError(domain: NSOSStatusErrorDomain, code: Int(kAudioQueueErr_CannotStart))
        let failure = NSError(domain: AVFoundationErrorDomain, code: -11800, userInfo: [NSUnderlyingErrorKey: cause])
        NotificationCenter.default.post(name: AVPlayerItem.failedToPlayToEndTimeNotification,
                                        object: item, userInfo: [AVPlayerItemFailedToPlayToEndTimeErrorKey: failure])
        try await wait { viewer.playbackIssue != nil }
        #expect(viewer.playbackIssue?.contains("start audio") == true)
        viewer.toggleSound()
        #expect(viewer.playbackIssue == nil && viewer.pictureOnly)
    }
}

extension MediaStudioTests {
    @Test func aPresentationHoldsOnTheOutgoingFrameUntilTheDirectorContinues() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let one = MediaShot(number: "1", title: "First", duration: MediaTime(seconds: 0.1), advance: .auto, card: "One")
        let two = MediaShot(number: "2", title: "Second", duration: MediaTime(seconds: 0.155), card: "Two")
        let three = MediaShot(number: "3", title: "Third", duration: MediaTime(seconds: 0.2), card: "Three")
        let board = MediaProject(shots: [one, two, three], settings: .init(playback: .presentation))
        let studio = MediaStudio(), viewer = studio.playback
        defer { viewer.reset() }
        _ = try await MediaRepository(root: root).save(board, replacing: nil)
        studio.open(root)
        await studio.waitForJob()
        studio.showCut(at: .zero)
        try await wait { !viewer.building && !viewer.seeking }
        #expect(viewer.steps.count == 2 && viewer.stepIndex == 0)
        viewer.toggle()
        try await wait { viewer.holding && !viewer.seeking }
        #expect(!viewer.playing && viewer.current.cmTime == CMTime(value: 7, timescale: 30))
        #expect(studio.activeSpan?.id == two.id)
        viewer.toggle()
        try await wait { viewer.stepIndex == 1 && viewer.holding && !viewer.seeking }
        #expect(studio.activeSpan?.id == three.id)
        #expect(viewer.current.cmTime == CMTime(value: 13, timescale: 30))
        viewer.goToStep(1, playImmediately: false)
        try await wait { !viewer.seeking }
        #expect(viewer.current.cmTime == CMTime(value: 8, timescale: 30))
        let player = try #require(viewer.player)
        #expect(abs(player.currentTime().seconds - 0.255) < 0.001)
        viewer.goToStep(0, playImmediately: false)
        try await wait { !viewer.seeking }
        #expect(!viewer.playing && !viewer.holding && viewer.current.cmTime == .zero)
        try studio.configure(.init(playback: .video), lyrics: [])
        try await wait { !viewer.building && !viewer.seeking }
        #expect(viewer.steps.isEmpty && studio.isDirty)
        studio.undo()
        try await wait { !viewer.building && !viewer.seeking }
        #expect(viewer.steps.count == 2)
        studio.showScene(two)
        try await wait { !viewer.building && !viewer.seeking }
        #expect(viewer.steps.isEmpty)
    }

    @Test func openingTheFullSourceMarksEveryUsageAndReturnsToTheIsolatedScene() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try await movie("clip.mp4", in: root)
        let a = MediaTake(path: "clip.mp4", inPoint: MediaTime(seconds: 0.2))
        let b = MediaTake(path: "clip.mp4", inPoint: MediaTime(seconds: 1.1))
        let first = MediaShot(number: "A", title: "First", duration: MediaTime(seconds: 0.3), takes: [a], selectedID: a.id)
        let second = MediaShot(number: "B", title: "Next", duration: MediaTime(seconds: 0.5), takes: [b], selectedID: b.id)
        let board = MediaProject(shots: [first, second])
        _ = try await MediaRepository(root: root).save(board, replacing: nil)
        let studio = MediaStudio(), viewer = studio.playback
        defer { viewer.reset() }
        studio.open(root)
        await studio.waitForJob()
        studio.showScene(second, at: MediaTime(seconds: 0.2))
        try await wait { !viewer.building && !viewer.seeking }
        studio.showSource()
        try await wait { !viewer.seeking }
        #expect(studio.surface == .source && studio.canReturnToEdit)
        #expect(studio.sourceUsages.map(\.start.seconds) == [0.2, 1.1])
        #expect(studio.sourceUsages.map(\.end.seconds) == [0.5, 1.6])
        #expect(viewer.current.seconds == 1.3 && viewer.duration.seconds == 2)
        #expect(viewer.start == nil && viewer.end == nil)
        viewer.seek(.zero)
        try await wait { !viewer.seeking }
        studio.returnToEdit()
        try await wait { !viewer.seeking && !viewer.building }
        #expect(studio.surface == .scene && studio.shot?.id == second.id && viewer.current.seconds == 0.2)
        #expect(studio.cutPosition?.seconds == 0.5 && !studio.isDirty)
    }

    @Test func changingOnlyTheWordsKeepsFractionalPositionsAndIdentities() throws {
        let line = MediaLyric(start: MediaTime(value: 1001, timescale: 24_000),
                              duration: MediaTime(value: 789, timescale: 48_000), text: "One")
        var row = LyricRow(line)
        row.text = "Two"
        let parsed = try row.parsed()
        #expect(parsed.id == line.id && parsed.duration == line.duration && parsed.start == line.start)
        row.until = "1001/24000"
        #expect(throws: MediaProblem.self) { try row.parsed() }
    }
}

extension MediaStudioTests {
    @Test func originalFromTheAudioTailOpensTheSongAndRestoresTheMasterClock() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try writeSilence(in: root)
        let studio = MediaStudio(), viewer = studio.playback
        defer { viewer.reset() }
        let card = MediaShot(number: "1", title: "Short", duration: MediaTime(seconds: 0.25), card: "One")
        let music = MediaTake(path: "song.wav", inPoint: MediaTime(seconds: 0.125))
        _ = try await MediaRepository(root: root).save(MediaProject(shots: [card], soundtrack: music), replacing: nil)
        studio.open(root)
        await studio.waitForJob()
        studio.showCut(at: MediaTime(seconds: 0.5))
        try await wait { !viewer.building && !viewer.seeking }
        #expect(studio.canShowOriginal && !studio.hasOriginalHere && studio.hasMusicHere && studio.activeSpan == nil)
        studio.showSource()
        try await wait { !viewer.seeking }
        #expect(viewer.a?.take == music && viewer.current.seconds == 0.625)
        studio.returnToEdit()
        try await wait { !viewer.building && !viewer.seeking }
        #expect(studio.surface == .finalCut && viewer.current.seconds == 0.5)
    }

    @Test func aCardAndSoundCueReviewKeepsItsComposedFrameLyricsAndOriginalSampleAfterReorder() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try writeSilence(in: root)
        let client = StudioClient(root), cluster = ClusterStore(client: client)
        await cluster.refresh()
        let agent = try #require(cluster.agents.first)
        let studio = MediaStudio(), viewer = studio.playback
        defer { viewer.reset() }
        let sound = MediaTake(path: "song.wav", inPoint: MediaTime(seconds: 0.1))
        let intro = MediaShot(number: "A", title: "First", notes: "PRIVATE", duration: MediaTime(seconds: 0.5), card: "One")
        let cue = MediaShot(number: "B", title: "Bell", notes: "PRIVATE", duration: MediaTime(seconds: 0.5),
                            takes: [sound], selectedID: sound.id, effects: [.fadeIn], card: "Two")
        let line = MediaLyric(start: MediaTime(seconds: 0.4), duration: MediaTime(seconds: 0.4), text: "Across scenes")
        let project = MediaProject(shots: [intro, cue], settings: .init(playback: .presentation), lyrics: [line])
        let repo = MediaRepository(root: root)
        _ = try await repo.save(project, replacing: nil)
        studio.open(root, from: agent)
        await studio.waitForJob()
        studio.showScene(cue, at: MediaTime(seconds: 0.2))
        try await wait { !viewer.seeking && !viewer.building }
        #expect(viewer.built?.lyrics.first?.start.seconds == 0 && viewer.built?.lyrics.first?.duration.seconds == 0.3)
        #expect(studio.canShowOriginal && studio.hasOriginalHere && !studio.hasPictureHere)
        studio.reviewHere()
        await studio.waitForJob()
        let draft = try #require(studio.noteDraft)
        #expect(draft.source?.kind == .audio && draft.at.seconds == 0.3 && draft.cutTime?.seconds == 0.7)
        #expect(draft.frame?.width == 1280 && draft.overlay?.lyric == line && draft.overlay?.effects == [.fadeIn])
        await send(draft, "Hold this word", frame: true, studio, cluster)
        let saved = try #require(try await repo.read()?.project.reviews.first)
        #expect(try batch(await client.prompts.first, in: root).contains(saved.id))
        #expect(saved.overlay?.card == "Two" && saved.source?.sha256 != nil && saved.shotID == cue.id)
        let path = try #require(saved.framePath)
        let evidence = try Data(contentsOf: root.appendingPathComponent(path))
        #expect(MediaFiles.hash(evidence) == saved.frameSHA256)
        studio.showScene(intro, at: MediaTime(seconds: 0.1))
        try await wait { !viewer.seeking && !viewer.building }
        studio.reviewHere()
        await studio.waitForJob()
        let card = try #require(studio.noteDraft)
        #expect(card.overlay?.card == "One" && card.source == nil && card.frame?.width == 1280)
        await send(card, "Larger type", frame: true, studio, cluster)
        #expect(studio.project.reviews.count == 2 && studio.project.reviews.last?.frameSHA256 != nil)
        studio.move(cue.id, to: 0)
        try await wait { !viewer.seeking && !viewer.building }
        #expect(studio.project.reviews.first == saved && studio.project.cut.id != saved.cutID)
        // The mark moves with its scene.
        let marks = Dictionary(uniqueKeysWithValues: studio.timelineCues.map { ($0.cue.id, $0.cue.time.seconds) })
        #expect(marks[saved.id] == 0.2 && marks.count == 2)
    }
}

extension MediaStudioTests {
    @Test func reviewsFromBothViewsGoOutTogetherAndLaterOnesWait() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = StudioClient(root), cluster = ClusterStore(client: client)
        await client.configure(.working)
        await cluster.refresh()
        let row = try #require(cluster.agents.first)
        let repo = MediaRepository(root: root)
        let first = MediaShot(number: "s01", title: "Opening"), second = MediaShot(number: "s02", title: "Closing")
        _ = try await repo.save(MediaProject(shots: [first, second]), replacing: nil)
        let studio = MediaStudio(), workspace = SessionWorkspace()
        defer { studio.playback.reset() }
        studio.open(root, from: row)
        await studio.waitForJob()
        studio.navigate(to: .storyboard, in: workspace)
        try await wait { studio.playback.canInspectCut }
        #expect(workspace.panel == .storyboard && studio.surface == .finalCut)
        studio.isolateScene(true)
        try await wait { studio.playback.canInspectCut && studio.surface == .scene }
        #expect(studio.shot?.id == first.id)
        studio.reviewHere()
        await studio.waitForJob()
        studio.addReview(try #require(studio.noteDraft), text: "First scene feedback", includeFrame: false)
        await studio.waitForJob()
        #expect(studio.nextReviews.count == 1 && studio.pendingReviews.isEmpty)
        studio.isolateScene(false)
        try await wait { studio.playback.canInspectCut && studio.surface == .finalCut }
        studio.choose(try #require(studio.timeline.spans.last))
        try await wait { studio.playback.canInspectCut && studio.activeSpan?.id == second.id }
        // From the thumbnail's menu, without a frame.
        studio.reviewScene(second)
        studio.addReview(try #require(studio.noteDraft), text: "Second scene as a whole", includeFrame: false)
        await studio.waitForJob()
        let saved = try #require(try await repo.read()?.project.reviews)
        #expect(saved.map(\.shotID) == [first.id, second.id] && saved.map(\.wholeScene) == [nil, true])
        #expect(studio.nextReviews == saved && studio.timelineCues.map(\.sceneID) == [first.id, second.id])
        #expect(await client.prompts.isEmpty)
        studio.dispatchBatch(to: nil, through: cluster)
        #expect(studio.nextReviews == saved && studio.pendingReviews.isEmpty)
        studio.dispatchBatch(to: studio.recipient, through: cluster)
        await studio.waitForJob()
        #expect(studio.pendingReviews == saved && studio.nextReviews.isEmpty)
        #expect(await client.prompts.isEmpty)
        // Nobody received it, so there is nothing for an agent to find.
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("storyboard/batches").path).isEmpty)
        // The next note must not leak into the batch that is already waiting.
        studio.reviewScene(first)
        studio.addReview(try #require(studio.noteDraft), text: "Separate next task", includeFrame: false)
        await studio.waitForJob()
        #expect(studio.pendingReviews == saved && studio.nextReviews.count == 1)
        await client.configure(.idle)
        await cluster.refresh()
        studio.deliverPending(through: cluster)
        studio.deliverPending(through: cluster)
        await studio.waitForJob()
        #expect(studio.problem == nil && studio.pendingReviews.isEmpty && studio.nextReviews.count == 1)
        let messages = await client.prompts
        #expect(messages.count == 1)
        let text = try batch(messages.first, in: root)
        let a = try #require(text.range(of: saved[0].id)), b = try #require(text.range(of: saved[1].id))
        let later = try #require(studio.nextReviews.first)
        #expect(a.lowerBound < b.lowerBound && !text.contains(later.id))
        #expect(try await repo.read()?.project.reviews.map(\.stage) == [.sent, .sent, .pending])
    }

    @Test func theAgentsEditsArriveByThemselvesAndTheDirectorValidatesOrReturnsThem() async throws {
        let root = try folder(), support = try folder()
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: support) }
        let client = StudioClient(root), cluster = ClusterStore(client: client)
        await cluster.refresh()
        let repo = MediaRepository(root: root)
        let first = MediaShot(number: "s01", title: "Opening"), second = MediaShot(number: "s02", title: "Closing")
        _ = try await repo.save(MediaProject(shots: [first, second]), replacing: nil)
        let studio = MediaStudio(support: support, autosave: .milliseconds(20))
        defer { studio.playback.reset() }
        studio.open(root, from: cluster.agents.first)
        await studio.waitForJob()
        studio.showCut()
        for scene in [first, second] {
            studio.reviewScene(scene)
            studio.addReview(try #require(studio.noteDraft), text: "Fix \(scene.code)", includeFrame: false)
            await studio.waitForJob()
        }
        studio.dispatchBatch(to: studio.recipient, through: cluster)
        await studio.waitForJob()
        let watching = Task { await studio.monitor() }
        defer { watching.cancel() }

        // The agent edits the file while the director edits another scene.
        let disk = try #require(try await repo.read())
        var agent = disk.project
        agent.shots[0].title = "Opening, warmer"
        for i in agent.reviews.indices { agent.reviews[i].done = "2026-01-01T00:00:00Z" }
        var mine = try #require(studio.project.shots.last)
        mine.title = "Closing, by the director"
        studio.editShot(mine)
        _ = try await repo.save(agent, replacing: disk.revision)
        try await wait { studio.project.shots.first?.title == "Opening, warmer" && !studio.isDirty }
        #expect(studio.project.shots.last?.title == "Closing, by the director" && studio.diskProblem == nil)
        #expect(studio.project.reviews.map(\.stage) == [.done, .done])
        #expect(try await repo.read()?.project.shots.map(\.title) == ["Opening, warmer", "Closing, by the director"])

        studio.focusReview(studio.project.reviews[1])
        #expect(studio.review?.shotID == second.id)
        studio.accept(studio.project.reviews[0])
        studio.reject(studio.project.reviews[1], because: "  ")
        #expect(studio.project.reviews[1].stage == .done)
        studio.reject(studio.project.reviews[1], because: "Slower")
        #expect(studio.project.reviews.map(\.stage) == [.accepted, .pending])
        #expect(studio.nextReviews.map(\.request) == ["Fix s02\n\nSlower"])
        await studio.flush()

        // Every version is there, and going back keeps the conversation.
        let entries = try #require(await studio.history?.entries())
        #expect(entries.contains { $0.author == .outside })
        studio.restore(try #require(entries.last))
        await studio.waitForJob()
        #expect(studio.project.shots.map(\.title) == ["Opening", "Closing"])
        #expect(studio.project.reviews.map(\.stage) == [.accepted, .pending] && studio.canUndo)

        // An invalid file never replaces what is on screen.
        await studio.flush()
        let shown = studio.project
        try Data("{ broken".utf8).write(to: root.appendingPathComponent(MediaRepository.path))
        try await wait { studio.diskProblem != nil }
        #expect(studio.project == shown)
        studio.rewriteStoryboard()
        await studio.waitForJob()
        #expect(studio.diskProblem == nil)
        #expect(try await repo.read()?.project == shown)
    }

    @Test func aNoteOnAStillStaysAtItsMomentWhenTheSceneIsSplit() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let still = MediaTake(path: "plate.png", sha256: String(repeating: "a", count: 64)), card = MediaShot(id: "card", title: "Card", duration: MediaTime(seconds: 8))
        let shot = MediaShot(id: "still", title: "Still", duration: MediaTime(seconds: 8), takes: [still], selectedID: still.id)
        func note(_ shot: MediaShot, _ source: MediaTake?) -> MediaReview {
            let at = MediaTime(seconds: 6)
            return MediaReview(text: "Here", shotID: shot.id, source: source, time: source == nil ? at : .zero, cutTime: at,
                               cutID: String(repeating: "b", count: 64), sceneNumber: shot.id, sceneTime: at, view: .scene)
        }
        let notes = [note(shot, still), note(card, nil)]
        _ = try await MediaRepository(root: root).save(MediaProject(shots: [shot, card], reviews: notes), replacing: nil)
        let studio = MediaStudio()
        studio.open(root)
        await studio.waitForJob()
        #expect(notes.map { studio.place(of: $0)?.position.seconds } == [6, 14])
        for scene in studio.project.shots { studio.split(scene, into: 2) }
        #expect(studio.project.shots.count == 4)
        for (i, note) in notes.enumerated() {
            let place = try #require(studio.place(of: note))
            #expect(place.exact && place.local.seconds == 2 && place.position.seconds == [6, 14][i])
            #expect(place.span?.id == studio.project.shots[i * 2 + 1].id)
        }
    }

    /// Scenes rarely start on a preview frame. Rounding down used to show the previous scene.
    @Test func openingAReviewAtTheStartOfASceneStaysInThatScene() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let shots = (1...3).map { MediaShot(id: "s0\($0)", title: "Scene \($0)", duration: MediaTime(value: 101, timescale: 100)) }
        _ = try await MediaRepository(root: root).save(MediaProject(shots: shots), replacing: nil)
        let studio = MediaStudio(), viewer = studio.playback
        defer { viewer.reset() }
        studio.open(root)
        await studio.waitForJob()
        for shot in shots.dropFirst() {
            studio.reviewScene(shot)
            studio.addReview(try #require(studio.noteDraft), text: "Fix \(shot.id)", includeFrame: false)
            await studio.waitForJob()
        }
        for isolated in [false, true] {
            studio.showCut(at: .zero)
            try await wait { viewer.canInspectCut }
            if isolated { studio.isolateScene(true) }
            studio.inspector = .queue
            for note in studio.project.reviews {
                studio.focusReview(note)
                try await wait { viewer.canInspectCut && !viewer.seeking }
                studio.followPlayhead()
                #expect(studio.activeSpan?.id == note.shotID && studio.shotID == note.shotID)
                #expect(studio.review?.id == note.id && studio.inspector == .queue)
            }
        }
        // Choosing a scene shows that scene, not the review that was open.
        studio.showCut(at: .zero)
        try await wait { viewer.canInspectCut }
        studio.focusReview(studio.project.reviews[1])
        studio.choose(studio.timeline.spans[0])
        #expect(studio.review == nil && studio.inspector == .scene && studio.shotID == "s01")
    }

    @Test func theQueuePutsTheDirectorsWorkFirstAndAVerdictOpensTheNextReview() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let shots = (1...6).map { MediaShot(id: "s0\($0)", title: "Scene \($0)") }
        let at = "2026-01-01T00:00:00Z"
        func note(_ scene: Int, _ edit: (inout MediaReview) -> Void) -> MediaReview {
            var note = MediaReview(text: "Fix \(scene)", shotID: "s0\(scene)", source: nil, time: .zero, cutTime: .zero,
                                   cutID: String(repeating: "a", count: 64), sceneNumber: "s0\(scene)", sceneTime: .zero, view: .scene)
            edit(&note)
            return note
        }
        let notes = [note(6) { $0.sent = at }, note(5) { _ in }, note(4) { $0.done = at }, note(3) { $0.blocked = at },
                     note(2) { $0.resolved = at }, note(1) { $0.done = at }]
        _ = try await MediaRepository(root: root).save(MediaProject(shots: shots, reviews: notes), replacing: nil)
        let studio = MediaStudio()
        defer { studio.playback.reset() }
        studio.open(root)
        await studio.waitForJob()
        #expect(studio.openReviews.map(\.shotID) == ["s01", "s04", "s03", "s05", "s06"])
        #expect(studio.acceptedReviews.map(\.shotID) == ["s02"] && studio.queueCount == 5)
        studio.inspector = .queue
        studio.focusReview(studio.openReviews[0])
        studio.stepReview(-1)
        #expect(studio.reviewPosition?.index == 0)
        studio.stepReview(1)
        studio.stepReview(1)
        #expect(studio.review?.shotID == "s03")
        // From the last one that needs a verdict, back to those skipped before.
        studio.rejections[try #require(studio.review).id] = "Use the other plate"
        studio.stepReview(-1)
        studio.stepReview(1)
        #expect(studio.rejections[try #require(studio.review).id] == "Use the other plate")
        studio.reject(try #require(studio.review), because: "Use the other plate")
        #expect(studio.review?.shotID == "s01" && studio.rejections.isEmpty)
        studio.accept(try #require(studio.review))
        #expect(studio.review?.shotID == "s04")
        studio.accept(try #require(studio.review))
        #expect(studio.review == nil && studio.inspector == .queue)
        #expect(studio.openReviews.map(\.shotID) == ["s03", "s05", "s06"])
    }

    @Test func repliesInTheHistorySayWhatTheyAreAbout() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let shot = MediaShot(id: "one", number: "s01", title: "Opening")
        let note = MediaReview(text: "Warmer", shotID: "one", source: nil, time: .zero, cutTime: .zero, cutID: String(repeating: "a", count: 64),
                               sceneNumber: "s01", sceneTime: .zero, view: .scene)
        let project = MediaProject(shots: [shot], reviews: [note])
        _ = try await MediaRepository(root: root).save(project, replacing: nil)
        let studio = MediaStudio()
        studio.open(root)
        await studio.waitForJob()
        func reply(_ review: String?, _ scene: String?, _ path: String?) throws -> MediaPresentation {
            let fields = ["projectID": project.id, "reviewID": review, "shotID": scene, "message": "Done", "path": path].compactMapValues { $0 }
            return try JSONDecoder().decode(MediaPresentation.self, from: JSONEncoder().encode(fields))
        }
        #expect(studio.title(of: try reply(note.id, nil, "renders/warm_v2.mp4")) == "s01 · warm_v2.mp4")
        #expect(studio.title(of: try reply(note.id, nil, nil)) == "s01 · Reply to “Warmer”")
        #expect(studio.title(of: try reply(nil, "one", nil)) == "s01 · Note from the agent")
    }

    @Test func changingWhatARunCostsChangesItsPriceAndAsksForApprovalAgain() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try await MediaRepository(root: root).save(MediaProject(shots: [MediaShot(id: "one", number: "s01", title: "Talk")]), replacing: nil)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("storyboard"), withIntermediateDirectories: true)
        let talks = MediaProviders.Model(id: "talks", estimate: "35", lipSync: true,
                                         options: [.init(id: "resolution", values: ["720p", "1080p"], default: "720p")],
                                         prices: [.init(["resolution": "1080p", "lipSync": "on"], "60")])
        let mute = MediaProviders.Model(id: "mute", estimate: "9", lipSync: false)
        try JSONEncoder().encode(MediaProviders(providers: [.init(name: "Acme", models: [talks, mute])]))
            .write(to: root.appendingPathComponent(MediaProviders.path))
        let studio = MediaStudio(autosave: nil)
        studio.open(root)
        await studio.waitForJob()
        func scene() -> MediaShot { studio.project.shots[0] }
        // The scene can ask for lip sync before anyone chooses a model.
        studio.setLipSync(true, for: "one")
        #expect(scene().lipSync == true && scene().generation == nil)
        studio.setLipSync(false, for: "one")
        studio.chooseModel("Acme", model: talks, prompt: "Hello", for: "one")
        #expect(scene().generation?.estimate == "35")
        studio.approve(scene())
        #expect(studio.isApproved(scene()))
        studio.setLipSync(true, for: "one")
        #expect(!studio.isApproved(scene()) && scene().generation?.estimate == nil)
        studio.setOption("resolution", to: "1080p", for: "one")
        #expect(scene().generation?.estimate == "60" && scene().generation?.prompt == "Hello")
        studio.approve(scene())
        #expect(studio.isApproved(scene()))
        // A model without lip sync can't be approved for a scene that needs it.
        studio.chooseModel("Acme", model: mute, prompt: "Hello", for: "one")
        #expect(scene().generation?.options == nil && scene().generation?.estimate == nil && studio.lacksLipSync(scene()))
        studio.approve(scene())
        #expect(!studio.isApproved(scene()))
        studio.setLipSync(false, for: "one")
        #expect(scene().generation?.estimate == "9")
        studio.approve(scene())
        #expect(studio.isApproved(scene()))
    }

    @Test func anApprovalKeepsTheDefaultsItWasGivenFor() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        func report(_ resolution: String, _ price: String) throws {
            let model = MediaProviders.Model(id: "m", estimate: price, options: [
                .init(id: "resolution", values: ["720p", "4K"], default: resolution), .init(id: "audio", values: ["on", "off"])])
            try JSONEncoder().encode(MediaProviders(providers: [.init(name: "Acme", models: [model])]))
                .write(to: root.appendingPathComponent(MediaProviders.path))
        }
        var shot = MediaShot(id: "one", number: "s01", title: "Dawn")
        shot.generation = MediaGeneration(provider: "Acme", model: "m", prompt: "Dawn")
        _ = try await MediaRepository(root: root).save(MediaProject(shots: [shot]), replacing: nil)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("storyboard"), withIntermediateDirectories: true)
        try report("720p", "35")
        let studio = MediaStudio(autosave: nil)
        studio.open(root)
        await studio.waitForJob()
        studio.settleTerms(for: "one")
        // An option without a default stays open: nobody chose it and nothing on screen says so.
        #expect(studio.project.shots[0].generation?.options == ["resolution": "720p"])
        #expect(studio.project.shots[0].generation?.estimate == "35")
        studio.approve(studio.project.shots[0])
        #expect(studio.isApproved(studio.project.shots[0]))
        #expect(String(decoding: try MediaBatch(reviews: [], generations: studio.project.shots.map { MediaRun($0, cutID: "") }).packet(projectID: "demo").document, as: UTF8.self)
            .contains(#""resolution" : "720p""#))
        // Another default later changes neither the choice nor its price.
        studio.save()
        await studio.waitForJob()
        try report("4K", "90")
        let later = MediaStudio(autosave: nil)
        later.open(root)
        await later.waitForJob()
        later.settleTerms(for: "one")
        #expect(later.generationModel(of: later.project.shots[0])?.options?.first?.default == "4K")
        #expect(later.project.shots[0].generation?.options == ["resolution": "720p"])
        #expect(later.project.shots[0].generation?.estimate == "35")
    }

    @Test(arguments: [true, false]) func aLongPromptScrollsInItsOwnField(editable: Bool) throws {
        func field(_ text: String) -> (height: CGFloat, scroll: NSScrollView?) {
            let view = NSHostingView(rootView: MediaPromptEditor(text: .constant(text), editable: editable).frame(width: 260))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 260, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            func find(_ view: NSView) -> NSScrollView? { (view as? NSScrollView) ?? view.subviews.lazy.compactMap(find).first }
            return (view.fittingSize.height, find(view))
        }
        let long = field(Array(repeating: "Slow push in over the ridge at dawn.", count: 60).joined(separator: "\n"))
        #expect(long.height <= MediaPromptEditor.tallest + 20)
        let scroll = try #require(long.scroll)
        #expect(try #require(scroll.documentView).frame.height > scroll.frame.height)
        #expect(field("Slow push in").height < 80)
    }

    @Test func theAgentPreparesASceneWithoutLeaveToSpend() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = StudioClient(root), cluster = ClusterStore(client: client)
        await cluster.refresh()
        let repo = MediaRepository(root: root)
        _ = try await repo.save(MediaProject(shots: [MediaShot(id: "one", number: "s01", title: "Rain")]), replacing: nil)
        let studio = MediaStudio(autosave: nil)
        defer { studio.playback.reset() }
        studio.open(root, from: cluster.agents.first)
        await studio.waitForJob()
        studio.prepare("one", with: studio.recipient, through: cluster)
        await studio.waitForJob()
        let message = try #require(await client.prompts.first)
        #expect(message.contains("1 scene to prepare.") && !message.contains("approved"))
        #expect(try batch(message, in: root).contains("\"generations\" : [\n\n  ]"))
        #expect(studio.isPreparing(studio.project.shots[0]) && studio.scenes(in: .agent).map(\.id) == ["one"])
        studio.prepare("one", with: studio.recipient, through: cluster)
        #expect(await client.prompts.count == 1)

        let disk = try #require(try await repo.read())
        var agent = disk.project
        agent.shots[0].generation = MediaGeneration(provider: "Acme", model: "v2", prompt: "Slow push in", estimate: "3 credits")
        agent.shots[0].preparation?.done = "2026-01-01T00:00:00Z"
        agent.shots[0].preparation?.message = "Ready"
        _ = try await repo.save(agent, replacing: disk.revision)
        await studio.follow()
        let ready = try #require(studio.project.shots.first)
        // Ready to look at, and still nobody approved it.
        #expect(studio.scenes(in: .validate).map(\.id) == ["one"] && !studio.isApproved(ready) && studio.batchCount == 0)
        studio.approve(ready)
        #expect(studio.scenes(in: .send).map(\.id) == ["one"] && studio.scenes(in: .validate).isEmpty)
        studio.dispatchBatch(to: studio.recipient, through: cluster)
        await studio.waitForJob()
        #expect(studio.project.shots[0].preparation == nil && studio.project.shots[0].generation?.isRunning == true)
        // One row for the run: its task.
        #expect(studio.scenes(in: .agent).isEmpty && studio.openReviews.map(\.isGeneration) == [true] && studio.queueCount == 1)
    }

    @Test func aGeneratedClipWaitsForAVerdictAndAnotherRunContinuesItsTask() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = StudioClient(root), cluster = ClusterStore(client: client)
        await cluster.refresh()
        let repo = MediaRepository(root: root)
        var scene = MediaShot(id: "one", number: "s01", title: "Rain")
        scene.generation = MediaGeneration(provider: "Acme", model: "v2", prompt: "Rain", estimate: "3 credits")
        _ = try await repo.save(MediaProject(shots: [scene]), replacing: nil)
        let studio = MediaStudio(autosave: nil)
        defer { studio.playback.reset() }
        studio.open(root, from: cluster.agents.first)
        await studio.waitForJob()
        func send() async throws {
            studio.dispatchBatch(to: studio.recipient, through: cluster)
            await studio.waitForJob()
            #expect(studio.problem == nil)
        }
        func finish(_ edit: (inout MediaReview, inout MediaShot) -> Void) async throws {
            let disk = try #require(try await repo.read())
            var agent = disk.project
            edit(&agent.reviews[0], &agent.shots[0])
            _ = try await repo.save(agent, replacing: disk.revision)
            await studio.follow()
        }
        func delivered(_ note: inout MediaReview, _ shot: inout MediaShot) {
            shot.generation?.done = "2026-01-01T00:00:00Z"
            note.done = "2026-01-01T00:00:00Z"
        }
        studio.approve(studio.project.shots[0])
        #expect(studio.queueCount == 1 && studio.openReviews.isEmpty)
        try await send()
        let task = try #require(studio.openReviews.first)
        #expect(studio.lane(of: task) == .agent && studio.queueCount == 1)
        #expect(try batch(await client.prompts.first, in: root).contains(task.id))
        // A note about the whole scene is a review of its own, never a comment on the run.
        studio.reviewScene(studio.project.shots[0])
        #expect(studio.reviews(matching: try #require(studio.noteDraft)).isEmpty)
        studio.noteDraft = nil

        try await finish(delivered)
        #expect(studio.lane(of: studio.project.reviews[0]) == .validate && studio.scenes(in: .validate).isEmpty)
        studio.reject(studio.project.reviews[0], because: "Slower")
        // The comment goes back without leave to spend.
        #expect(studio.nextReviews.map(\.id) == [task.id] && studio.nextScenes.isEmpty)
        // Approving another run is the answer to it, so only one of the two goes out.
        studio.approve(studio.project.shots[0])
        #expect(studio.nextReviews.isEmpty && studio.batchCount == 1 && studio.queueCount == 1)
        try await send()
        #expect(studio.project.reviews.count == 1 && studio.project.reviews[0].id == task.id)
        #expect(studio.project.reviews[0].stage == .sent && studio.project.reviews[0].comments?.map(\.text) == ["Slower"])

        studio.stopRun(of: "one")
        #expect(studio.project.reviews[0].stage == .blocked && studio.project.shots[0].generation?.isRunning == false)
        studio.accept(studio.project.reviews[0])
        #expect(studio.queueCount == 0)
        // An accepted clip is closed. A later run is another task.
        studio.approve(studio.project.shots[0])
        try await send()
        #expect(studio.project.reviews.count == 2 && studio.openReviews.count == 1)
    }

    @Test func aSceneWithAClipIsChangedByReviewAndTheAgentProposesTheNextRun() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = StudioClient(root), cluster = ClusterStore(client: client)
        await cluster.refresh()
        let repo = MediaRepository(root: root)
        let clip = MediaTake(path: "a.mp4")
        var made = MediaGeneration(provider: "Acme", model: "v2", prompt: "Rain", estimate: "3 credits")
        var scene = MediaShot(id: "one", number: "s01", title: "Rain")
        let studio = MediaStudio(autosave: nil)
        defer { studio.playback.reset() }
        #expect(studio.showsGeneration(scene))
        scene.takes = [clip]
        scene.selectedID = clip.id
        made.sent = "2026-01-01T00:00:00Z"
        made.done = made.sent
        scene.generation = made
        scene.generations = [MediaGenerated(path: "a.mp4", generation: made)]
        var note = MediaReview(text: "Slower", shotID: "one", source: nil, time: .zero, cutTime: .zero, cutID: MediaProject().cut.id,
                               sceneNumber: "s01", sceneTime: .zero, view: .scene)
        note.markSent()
        _ = try await repo.save(MediaProject(shots: [scene], reviews: [note]), replacing: nil)
        studio.open(root, from: cluster.agents.first)
        await studio.waitForJob()
        #expect(scene.hasClip && !studio.showsGeneration(studio.project.shots[0]))

        // What `storyboard method --review` leaves.
        func propose() async throws {
            let disk = try #require(try await repo.read())
            var agent = disk.project
            agent.shots[0].generation = MediaGeneration(provider: "Acme", model: "v2", prompt: "Slow rain", estimate: "4 credits")
            agent.reviews[0].generation = true
            agent.reviews[0].blocked = "2026-01-02T00:00:00Z"
            _ = try await repo.save(agent, replacing: disk.revision)
            await studio.follow()
        }
        try await propose()
        #expect(studio.showsGeneration(studio.project.shots[0]) && studio.lane(of: studio.project.reviews[0]) == .validate)
        #expect(studio.proposal(for: studio.project.reviews[0])?.id == "one" && studio.batchCount == 0)
        studio.declineProposal(of: "one")
        #expect(studio.project.reviews[0].stage == .accepted && studio.queueCount == 0 && !studio.showsGeneration(studio.project.shots[0]))

        studio.reopen(studio.project.reviews[0])
        await studio.flush()
        try await propose()
        studio.approve(studio.project.shots[0])
        // One row for it, and one thing to send.
        #expect(studio.queueCount == 1 && studio.batchCount == 1 && studio.nextReviews.isEmpty)
        // Nothing left to decide: a notice takes the place of the controls.
        #expect(studio.scheduled(studio.project.shots[0]) == .toSend && !studio.showsGeneration(studio.project.shots[0]))
        studio.dispatchBatch(to: studio.recipient, through: cluster)
        await studio.waitForJob()
        // The clip will answer the review that asked for it.
        #expect(studio.problem == nil && studio.project.reviews.map(\.id) == [note.id] && studio.project.reviews[0].stage == .sent)
        #expect(studio.project.shots[0].generations?.map(\.path) == ["a.mp4"])
        #expect(studio.scheduled(studio.project.shots[0]) == .running && !studio.showsGeneration(studio.project.shots[0]))
    }

    @Test func aSecondNoteOnTheSameSpotExtendsTheFirst() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let shot = MediaShot(number: "s01", title: "Opening")
        _ = try await MediaRepository(root: root).save(MediaProject(shots: [shot]), replacing: nil)
        let studio = MediaStudio()
        defer { studio.playback.reset() }
        studio.open(root)
        await studio.waitForJob()
        studio.reviewScene(shot)
        #expect(studio.reviews(matching: try #require(studio.noteDraft)).isEmpty)
        studio.addReview(try #require(studio.noteDraft), text: "Warmer", includeFrame: false)
        await studio.waitForJob()
        studio.reviewScene(shot)
        let same = studio.reviews(matching: try #require(studio.noteDraft))
        #expect(same.map(\.text) == ["Warmer"])
        studio.extend(same[0], with: "And slower")
        #expect(studio.noteDraft == nil && studio.project.reviews.map(\.text) == ["Warmer\n\nAnd slower"])
        studio.editReview(studio.project.reviews[0])
        studio.addReview(try #require(studio.noteDraft), text: "Just warmer", includeFrame: false)
        #expect(studio.project.reviews.map(\.text) == ["Just warmer"])
        studio.deleteReview(studio.project.reviews[0])
        #expect(studio.project.reviews.isEmpty)
    }

    @Test func onlyTheDirectorsApprovalOfTheseExactTermsPaysForOneRun() async throws {
        let domain = "test.Approvals.\(UUID().uuidString)"
        let prefs = try #require(UserDefaults(suiteName: domain))
        defer { prefs.removePersistentDomain(forName: domain) }
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = StudioClient(root), cluster = ClusterStore(client: client)
        await cluster.refresh()
        let repo = MediaRepository(root: root)
        var shot = MediaShot(number: "s01", title: "Rain")
        shot.generation = MediaGeneration(provider: "Acme", model: "v2", prompt: "Rain", estimate: "3 credits")
        _ = try await repo.save(MediaProject(shots: [shot]), replacing: nil)
        let studio = MediaStudio(batchDefaults: prefs)
        defer { studio.playback.reset() }
        studio.open(root, from: cluster.agents.first)
        await studio.waitForJob()
        // Nothing the file says approves anything.
        #expect(studio.batchCount == 0)
        studio.approve(shot)
        #expect(studio.nextScenes.map(\.id) == [shot.id])
        // The approval survives a restart, but not a different price.
        let again = MediaStudio(batchDefaults: prefs)
        again.open(root)
        await again.waitForJob()
        #expect(again.nextScenes.count == 1)
        var dearer = try #require(shot.generation)
        dearer.estimate = "30 credits"
        studio.setGeneration(dearer, for: shot.id)
        #expect(studio.batchCount == 0)
        studio.approve(shot) // The terms on a stale screen.
        #expect(studio.batchCount == 0)
        studio.approve(try #require(studio.shot ?? studio.project.shots.first))
        #expect(studio.batchCount == 1)
        studio.dispatchBatch(to: studio.recipient, through: cluster)
        await studio.waitForJob()
        let message = try #require(await client.prompts.first)
        #expect(message.contains("1 approved generation.") && !message.contains("credits"))
        #expect(try batch(message, in: root).contains("30 credits"))
        #expect(studio.approvals.isEmpty && studio.batchCount == 0)
        #expect(try await repo.read()?.project.shots.first?.generation?.isRunning == true)
        studio.approve(studio.project.shots[0])
        #expect(studio.batchCount == 0)
        // An edit by the agent needs a description, and nothing else.
        studio.stopRun(of: shot.id)
        studio.chooseModel(MediaGeneration.agent, model: nil, prompt: " ", for: shot.id)
        studio.approve(studio.project.shots[0])
        #expect(studio.batchCount == 0)
        studio.chooseModel(MediaGeneration.agent, model: nil, prompt: "Two clips, one chroma key", for: shot.id)
        studio.approve(studio.project.shots[0])
        #expect(studio.batchCount == 1 && studio.project.shots[0].generation?.isLocal == true)
    }

    @Test func theWheelMovesOneFramePerNotchAndNeverLosesFastOnes() async throws {
        var pending: CGFloat = 0
        #expect(WheelSteps.count(delta: -1, precise: false, pending: &pending) == 1)
        #expect(WheelSteps.count(delta: 0.1, precise: false, pending: &pending) == -1)
        #expect(WheelSteps.count(delta: -5, precise: true, pending: &pending) == 0)
        #expect(WheelSteps.count(delta: -5, precise: true, pending: &pending) == 1)
        #expect(WheelSteps.count(delta: 7, precise: true, pending: &pending) == 0)
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try await MediaRepository(root: root).save(MediaProject(shots: [MediaShot(title: "One")]), replacing: nil)
        let studio = MediaStudio(), viewer = studio.playback
        defer { viewer.reset() }
        studio.open(root)
        await studio.waitForJob()
        studio.showCut(at: .zero)
        try await wait { viewer.canInspectCut }
        for _ in 0..<12 { viewer.step(frames: 1) }
        viewer.step(frames: -2)
        try await wait { !viewer.seeking && viewer.current.cmTime == CMTimeMultiply(MediaClock.default.cmTime, multiplier: 10) }
        viewer.step(frames: -500)
        try await wait { !viewer.seeking && viewer.current.value == 0 }
    }

    /// A white picture with an even alpha, in ProRes 4444.
    private func graphic(_ name: String, in root: URL, frames: Int = 24) async throws {
        let writer = try AVAssetWriter(outputURL: root.appendingPathComponent(name), fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.proRes4444, AVVideoWidthKey: 320, AVVideoHeightKey: 180])
        let pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 180])
        writer.add(input)
        try #require(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for i in 0..<frames {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(1)) }
            var made: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try #require(pixels.pixelBufferPool), &made)
            let buffer = try #require(made)
            CVPixelBufferLockBaseAddress(buffer, [])
            memset(CVPixelBufferGetBaseAddress(buffer), 200, CVPixelBufferGetDataSize(buffer))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            try #require(pixels.append(buffer, withPresentationTime: CMTime(value: Int64(i), timescale: 24)))
        }
        writer.endSession(atSourceTime: CMTime(value: Int64(frames), timescale: 24))
        input.markAsFinished()
        await writer.finishWriting()
        try #require(writer.status == .completed)
    }

    @Test func aGraphicFollowsTheFilmWithItsOwnSwitchUndoAndCleanView() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        try await graphic("phrase.mov", in: root)
        var project = MediaProject(shots: [MediaShot(id: "a", title: "A", duration: MediaTime(value: 24, timescale: 24)),
                                           MediaShot(id: "b", title: "B", duration: MediaTime(value: 24, timescale: 24))],
                                   lyrics: [MediaLyric(id: "l", start: .zero, duration: MediaTime(value: 40, timescale: 24), text: "Una frase")])
        project.settings.frameDuration = MediaTime(value: 1, timescale: 24)
        _ = try await MediaRepository(root: root).save(project, replacing: nil)
        let studio = MediaStudio(), viewer = studio.playback
        defer { viewer.reset() }
        studio.open(root)
        await studio.waitForJob()
        var item = try await MediaGraphic.load("phrase.mov", in: root, at: MediaTime(value: 13, timescale: 24))
        #expect(item.duration.cmTime == CMTime(value: 24, timescale: 24) && item.sha256 != nil)
        item.anchor = MediaAnchor(kind: .scene, id: "b", offset: MediaTime(value: -11, timescale: 24))
        try studio.configure(studio.project.settings, lyrics: studio.project.lyrics, graphics: [item])
        studio.showCut(at: MediaTime(value: 23, timescale: 24))
        try await wait { viewer.canInspectCut }
        // One notch is one frame of the film, across the cut and back.
        viewer.step(frames: 1)
        try await wait { !viewer.seeking && viewer.current.cmTime == CMTime(value: 24, timescale: 24) }
        viewer.step(frames: -1)
        try await wait { !viewer.seeking && viewer.current.cmTime == CMTime(value: 23, timescale: 24) }
        // The clean view belongs to the screen: the same cut, and a review never carries it.
        let built = viewer.preview
        viewer.showsClean = true
        func stretches() -> Int? { viewer.player?.currentItem?.videoComposition?.instructions.count }
        #expect(viewer.preview === built && stretches() == 2)
        studio.reviewHere()
        await studio.waitForJob()
        #expect(!viewer.showsClean && stretches() == built?.complete.instructions.count && stretches() != 2)
        #expect(studio.noteDraft?.overlay?.graphics == [item.id])
        studio.noteDraft = nil

        // Separate switches, both in the document.
        studio.show(graphics: false)
        #expect(studio.project.cut.graphics == nil && !studio.project.cut.lyrics.isEmpty)
        studio.show(graphics: true, lyrics: false)
        #expect(studio.project.cut.graphics?.count == 1 && studio.project.cut.lyrics.isEmpty)
        studio.show(lyrics: true)

        // It moves with its scene. Without the scene it stays, and says so.
        studio.move("b", to: 0)
        #expect(studio.project.placedGraphics[0].start.seconds == -11.0 / 24)
        studio.undo()
        #expect(studio.project.placedGraphics[0].start.cmTime == CMTime(value: 13, timescale: 24))
        studio.remove("b")
        #expect(studio.project.placedGraphics[0].start.cmTime == CMTime(value: 13, timescale: 24))
        #expect(studio.warnings.contains { $0.contains("lost the scene") })
        studio.undo()
        #expect(studio.project.lostAnchors.isEmpty)
        try studio.configure(studio.project.settings, lyrics: studio.project.lyrics, graphics: [])
        studio.undo()
        #expect(studio.project.graphics.count == 1)
    }

    @Test func anAgentThatRemovesTheAnchoredLineLeavesTheGraphicInPlace() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        var project = MediaProject(shots: [MediaShot(id: "a", title: "A", duration: MediaTime(seconds: 9))],
                                   lyrics: [MediaLyric(id: "l", start: MediaTime(seconds: 4), duration: MediaTime(seconds: 1), text: "Hola")])
        project.graphics = [MediaGraphic(id: "g", path: "g.mov", start: .zero, duration: MediaTime(seconds: 1), anchor: .init(kind: .lyric, id: "l"))]
        let repo = MediaRepository(root: root)
        let first = try await repo.save(project, replacing: nil)
        let studio = MediaStudio()
        defer { studio.playback.reset() }
        studio.open(root)
        await studio.waitForJob()
        var next = project
        next.lyrics = []
        let monitor = Task { await studio.monitor() }
        defer { monitor.cancel() }
        _ = try await repo.save(next, replacing: first)
        try await wait { studio.project.lyrics.isEmpty && !studio.isDirty }
        #expect(studio.project.graphics[0].start.seconds == 4)
        #expect(try await repo.read()?.project.graphics[0].start.seconds == 4)
    }

    @Test func theSettingsKeepTheWordsAndPlaceOfALine() throws {
        let line = MediaLyric(id: "l", start: .zero, duration: MediaTime(seconds: 4), text: "mira la luz", words: [
            MediaWord(text: "mira", start: .zero, duration: MediaTime(seconds: 1)), MediaWord(text: "luz", start: MediaTime(seconds: 2), duration: MediaTime(seconds: 1))
        ], position: .top)
        var row = LyricRow(line)
        #expect(try row.parsed() == line)
        row.text = "mira el sol"
        #expect(try row.parsed().words?.map(\.text) == ["mira"])
    }

    @Test func anotherRunNeverErasesHowAnOlderClipWasMade() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let take = MediaTake(path: "run.mp4", label: "v3")
        var shot = MediaShot(id: "a", title: "A", takes: [take], selectedID: take.id)
        shot.generation = MediaGeneration(provider: "Acme", model: "v3", prompt: "Rain")
        shot.generation?.sent = "2026-12-20T10:00:00Z"
        shot.generation?.done = "2026-12-20T10:05:00Z"
        _ = try await MediaRepository(root: root).save(MediaProject(shots: [shot]), replacing: nil)
        let studio = MediaStudio()
        defer { studio.playback.reset() }
        studio.open(root)
        await studio.waitForJob()
        studio.chooseModel("Acme", model: .init(id: "v4"), prompt: "Snow", for: "a")
        #expect(studio.project.shots[0].generations?.map(\.path) == ["run.mp4"])
        #expect(studio.project.shots[0].generations?[0].generation.prompt == "Rain")
        #expect(studio.project.shots[0].generation?.prompt == "Snow")
        studio.setGeneration(nil, for: "a")
        #expect(studio.project.shots[0].generations?.count == 1)
    }
}
