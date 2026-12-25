import AppKit
import CoreMedia
import Observation
import ShepherdrCore
import UniformTypeIdentifiers

@MainActor
final class MediaTerminationGuard: NSObject, NSApplicationDelegate {
    weak var model: AppModel?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        for studio in model.mediaSessions.editors.values {
            if let busy = studio.busy {
                let alert = NSAlert()
                alert.messageText = "Slopcore is busy"
                alert.informativeText = "\(busy). Wait for it to finish before quitting."
                alert.runModal()
                return .terminateCancel
            }
        }
        guard model.mediaSessions.editors.values.contains(where: \.isDirty) else { return leave(model) ? .terminateNow : .terminateCancel }
        // The last edit may still be waiting for its automatic save.
        Task {
            for studio in model.mediaSessions.editors.values { await studio.flush() }
            sender.reply(toApplicationShouldTerminate: leave(model))
        }
        return .terminateLater
    }

    private func leave(_ model: AppModel) -> Bool {
        model.mediaSessions.editors.values.allSatisfy { $0.confirmDiscard() } && model.confirmClosingDocuments()
    }
}

/// The edit session outlives a mode change. No indexing, playback, agent or file write starts
/// when Shepherdr launches. Only an explicit Open binds this window to a local folder.
@MainActor @Observable
final class MediaStudio {
    /// The scene under the playhead, or everything that waits for someone in the whole cut.
    enum Inspector { case scene, queue }
    enum Surface { case storyboard, scene, finalCut, source }
    private(set) var surface = Surface.storyboard
    private(set) var previous: MediaSceneVersion?
    var dividing: MediaShot?
    // Keep an unsent brief across mode changes, scoped to this production only.
    var storyboardBrief = ""
    var creationMode: MediaSettings.Playback = .video
    var showsConfiguration = false
    var showsGraphics = false
    private(set) var storyboardAuthor: String?
    var requestedStoryboard: Bool { storyboardAuthor != nil }

    let playback = MediaPlayback()
    private(set) var repository: MediaRepository?
    var root: URL? { repository?.root }
    private(set) var catalog: MediaCatalog?
    private(set) var project = MediaProject()
    private(set) var timeline = MediaTimeline([])
    private(set) var revision: String?
    private(set) var isDirty = false {
        didSet { if isDirty { scheduleSave() } }
    }
    /// The file differs from what is on screen. Shepherdr reads it in at once, unless it can't.
    private(set) var diskChanged = false
    /// Why the file on disk can't come in: it's missing, invalid or another project.
    private(set) var diskProblem: String?
    /// The last document the editor and the disk shared, the base of every merge.
    @ObservationIgnored private var document: Data?
    @ObservationIgnored private var failedStamp: MediaFiles.Stamp??
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var gate: Task<Void, Never>?
    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private var lastFileEvent = Date.distantPast
    @ObservationIgnored private var filesTask: Task<Void, Never>?
    @ObservationIgnored private var providersStamp: MediaFiles.Stamp?
    private let autosave: Duration?
    private let support: URL?
    private(set) var history: MediaHistory?
    private(set) var providers: MediaProviders?
    private(set) var inbox: MediaRepository.Inbox?
    private(set) var busy: String?
    var message: String?
    var problem: String?
    var showsLibrary = false
    var showsHistory = false
    var inspector = Inspector.scene
    var showsInspector = true
    var recipient: MediaRecipient? {
        didSet {
            // A queued note is consent to prompt one session only. Changing the link
            // leaves the saved review for the director to send explicitly.
            if recipient != oldValue && isSending { cancelPendingReviews() }
        }
    }
    /// A dispatch freezes its contents and its recipient. Notes written later wait for the next.
    private struct Delivery {
        let batch: MediaBatch
        let target: MediaRecipient
        let packet: MediaBatch.Packet
    }
    private var queue: [Delivery] = []
    var isSending: Bool { !queue.isEmpty }
    var pendingReviews: [MediaReview] { queue.flatMap(\.batch.reviews) }
    private let batchDefaults: UserDefaults?

    /// - Parameters:
    ///   - support: where to keep the history of each storyboard. None without it.
    ///   - autosave: how long an edit waits before it's written. nil saves only on request.
    init(batchDefaults: UserDefaults? = nil, support: URL? = nil, autosave: Duration? = .milliseconds(400)) {
        self.batchDefaults = batchDefaults
        self.support = support
        self.autosave = autosave
    }

    /// Everything the director wrote and no agent has yet.
    var nextReviews: [MediaReview] {
        project.reviews.filter { $0.stage == .pending && !isQueued($0) && !isCovered($0) }
    }
    var nextScenes: [MediaShot] {
        let queued = Set(queue.flatMap(\.batch.generations).map(\.id))
        return project.shots.filter { isApproved($0) && !queued.contains($0.id) }
    }
    var batchCount: Int { nextReviews.count + nextScenes.count }

    /// The scene's open reviews that a generation answers: proposed, running, to validate, failed or returned.
    func generationTasks(of shot: MediaShot) -> [MediaReview] {
        project.reviews.filter { $0.isGeneration && $0.stage != .accepted && shot.owns($0) }
    }

    /// The director answered a returned clip by approving another run, which continues its task.
    private func isCovered(_ note: MediaReview) -> Bool {
        note.isGeneration && project.shots.contains { isApproved($0) && $0.owns(note) && $0.generationFingerprint != nil } && note.stage != .accepted
    }

    /// A run the director already decided on. Nothing about it can be chosen until it ends or comes back.
    enum Scheduled { case toSend, waiting, running }

    func scheduled(_ shot: MediaShot) -> Scheduled? {
        if shot.generation?.isRunning == true { return .running }
        guard isApproved(shot) else { return nil }
        return queue.contains { $0.batch.generations.contains { $0.id == shot.id } } ? .waiting : .toSend
    }

    /// Generate is for deciding a run. With a clip in the cut it only comes back for a new proposal.
    func showsGeneration(_ shot: MediaShot) -> Bool {
        guard scheduled(shot) == nil else { return false }
        guard shot.hasClip, !isPreparing(shot) else { return true }
        return shot.generation.map { $0.done == nil } ?? false
    }

    /// The scene whose new run, proposed by the agent as its answer to this review, waits for approval.
    func proposal(for note: MediaReview) -> MediaShot? {
        guard note.isGeneration, note.stage == .blocked else { return nil }
        return project.shots.first { $0.owns(note) && $0.generation?.isProposal == true && !isApproved($0) }
    }

    /// Turn down the proposed run and close the reviews it answered.
    func declineProposal(of id: String) {
        guard busy == nil, let index = project.shots.firstIndex(where: { $0.id == id }), project.shots[index].generation?.isProposal == true else { return }
        let waiting = Set(generationTasks(of: project.shots[index]).filter { $0.stage == .blocked }.map(\.id))
        var next = project
        next.shots[index].generation = nil
        for i in next.reviews.indices where waiting.contains(next.reviews[i].id) { next.reviews[i].accept() }
        approvals[id] = nil
        let closes = reviewID.map(waiting.contains) ?? false
        apply(next, selecting: shotID)
        if closes { listReviews() }
    }

    /// Scene ID to the exact terms the director approved. Kept on this Mac, out of reach of
    /// anything that edits the storyboard. Different terms need a new approval.
    private(set) var approvals: [String: String] = [:] {
        didSet {
            guard let batchDefaults, let approvalKey else { return }
            if approvals.isEmpty { batchDefaults.removeObject(forKey: approvalKey) }
            else { batchDefaults.set(approvals, forKey: approvalKey) }
        }
    }
    private var approvalKey: String? {
        guard let root else { return nil }
        return "generationApprovals.v1." + MediaFiles.hash(Data((root.path + "\0" + project.id).utf8))
    }

    func isApproved(_ shot: MediaShot) -> Bool {
        guard let terms = shot.generationFingerprint else { return false }
        return approvals[shot.id] == terms && shot.generation?.isRunning == false
    }

    /// What the agent reported about the scene's model. None if it didn't.
    func generationModel(of shot: MediaShot) -> MediaProviders.Model? {
        providers?.providers.first { $0.name == shot.generation?.provider }?.models?.first { $0.id == shot.generation?.model }
    }

    /// The scene asks for lip sync and its model can't do it.
    func lacksLipSync(_ shot: MediaShot) -> Bool { shot.lipSync == true && generationModel(of: shot)?.lipSync == false }

    func quote(_ shot: MediaShot) -> String? {
        generationModel(of: shot)?.estimate(shot.generation?.options, lipSync: shot.lipSync == true)
    }

    func setLipSync(_ on: Bool, for id: String) { reprice(id) { $0.lipSync = on } }

    func setOption(_ key: String, to value: String?, for id: String) {
        reprice(id) { shot in
            var options = shot.generation?.options ?? [:]
            options[key] = value
            shot.generation?.options = options.isEmpty ? nil : options
        }
    }

    func chooseModel(_ provider: String, model: MediaProviders.Model?, prompt: String?, for id: String) {
        reprice(id) { shot in
            let before = shot.generation
            shot.generation = MediaGeneration(provider: provider, model: model?.id, prompt: prompt, options: model?.keeping(before?.options))
            shot.generation?.base = before?.base
            shot.generation?.voice = before?.voice
        }
    }

    /// The old price was for other terms. Keep only one the agent gave for these.
    private func reprice(_ id: String, _ edit: (inout MediaShot) -> Void) {
        guard busy == nil, let index = project.shots.firstIndex(where: { $0.id == id }) else { return }
        var next = project
        edit(&next.shots[index])
        guard next != project else { return }
        let price = quote(next.shots[index])
        next.shots[index].generation?.estimate = price
        apply(next, selecting: shotID)
    }

    /// Write down what an approval will cover: the defaults on screen, which the agent may
    /// report differently later, and a price it gave after they were chosen.
    func settleTerms(for id: String) {
        guard var shot = project.shots.first(where: { $0.id == id }), let generation = shot.generation else { return }
        var options = generation.options ?? [:]
        for option in generationModel(of: shot)?.options ?? [] where options[option.id] == nil { options[option.id] = option.default }
        let filled = options != generation.options ?? [:]
        if filled { shot.generation?.options = options }
        let price = quote(shot)
        if filled || generation.estimate == nil { shot.generation?.estimate = price ?? generation.estimate }
        if shot.generation != generation { setGeneration(shot.generation, for: id) }
    }

    func setGeneration(_ generation: MediaGeneration?, for id: String) {
        guard busy == nil, let index = project.shots.firstIndex(where: { $0.id == id }) else { return }
        var next = project
        next.shots[index].generation = generation
        apply(next, selecting: shotID)
    }

    /// The only place that authorizes a run. One approval pays for one attempt.
    func approve(_ shot: MediaShot) {
        guard let current = project.shots.first(where: { $0.id == shot.id }), current.generation?.isRunning == false, current.generation?.lacksBrief == false, !lacksLipSync(current),
              current.generationFingerprint == shot.generationFingerprint else { return }
        approvals[shot.id] = shot.generationFingerprint
    }

    func revoke(_ shot: MediaShot) { approvals[shot.id] = nil }

    /// The agent is getting the scene ready, or will as soon as it's free.
    func isPreparing(_ shot: MediaShot) -> Bool {
        shot.preparation?.isRunning == true || queue.contains { $0.batch.preparations.contains { $0.id == shot.id } }
    }

    /// Ask the agent for the prompt, pictures, model and price of a run. It goes out now, on its
    /// own: preparing spends nothing, so there is nothing to approve first.
    func prepare(_ id: String, with target: MediaRecipient?, through cluster: ClusterStore) {
        guard busy == nil, diskProblem == nil, let target, target == recipient, target.root == root else {
            problem = "Open this storyboard from its agent’s session to ask for a preparation."
            return
        }
        guard let shot = project.shots.first(where: { $0.id == id }), shot.generation?.isRunning != true, !isPreparing(shot) else { return }
        approvals[id] = nil
        let batch = MediaBatch(reviews: [], preparations: [shot])
        run("Asking to prepare \(shot.code)") { [self] in
            let packet = try batch.packet(projectID: project.id)
            try await persist()
            guard target == recipient else { throw MediaProblem("The active session changed.") }
            await enqueue(Delivery(batch: batch, target: target, packet: packet), through: cluster)
        }
    }

    /// The agent may still finish it. Its task stays open for the director to close or return.
    func stopRun(of id: String) {
        guard busy == nil, let index = project.shots.firstIndex(where: { $0.id == id }), project.shots[index].generation?.isRunning == true else { return }
        var next = project
        // The parts of a divided scene wait for the same run.
        let process = project.shots[index].generation?.process
        let sharing = next.shots.indices.filter { $0 == index || process != nil && next.shots[$0].generation?.isRunning == true && next.shots[$0].generation?.process == process }
        for i in sharing { next.shots[i].generation?.problem = "Stopped waiting" }
        let tasks = Set(sharing.flatMap { generationTasks(of: project.shots[$0]) }.filter { $0.stage == .sent }.map(\.id))
        for i in next.reviews.indices where tasks.contains(next.reviews[i].id) { next.reviews[i].blocked = Date().ISO8601Format() }
        apply(next, selecting: shotID)
    }

    /// Stop waiting for a preparation, or put its result out of the queue.
    func dismissPreparation(of id: String) {
        guard busy == nil, let index = project.shots.firstIndex(where: { $0.id == id }) else { return }
        queue.removeAll { $0.batch.preparations.contains { $0.id == id } }
        var next = project
        next.shots[index].preparation = nil
        apply(next, selecting: shotID)
    }

    // MARK: Queue

    /// Everything open, in the order the director should look at it.
    enum Lane: CaseIterable { case validate, blocked, send, agent }

    func lane(of note: MediaReview) -> Lane? {
        // One row for each run: the scene until it goes out, and then its task.
        if isCovered(note), isQueued(note) || note.stage == .pending || note.stage == .blocked { return nil }
        if proposal(for: note) != nil { return .validate }
        if isQueued(note) { return .agent }
        return switch note.stage {
        case .done: .validate
        case .blocked: .blocked
        case .pending: .send
        case .sent: .agent
        case .accepted: nil
        }
    }

    func lane(of shot: MediaShot) -> Lane? {
        if isPreparing(shot) { return .agent }
        if shot.generation?.isRunning == true { return generationTasks(of: shot).contains { $0.stage == .sent } ? nil : .agent }
        if isApproved(shot) { return queue.contains { $0.batch.generations.contains { $0.id == shot.id } } ? .agent : .send }
        guard let preparation = shot.preparation else { return nil }
        if preparation.problem != nil { return .blocked }
        return preparation.done != nil && shot.generation != nil ? .validate : nil
    }

    func scenes(in lane: Lane) -> [MediaShot] { project.shots.filter { self.lane(of: $0) == lane } }

    /// By lane, and within one in the order of the cut.
    var openReviews: [MediaReview] {
        let ranked = project.reviews.enumerated().compactMap { offset, note -> (Int, Double, Int, MediaReview)? in
            guard let lane = lane(of: note), let rank = Lane.allCases.firstIndex(of: lane) else { return nil }
            return (rank, place(of: note)?.position.seconds ?? .infinity, offset, note)
        }
        return ranked.sorted { ($0.0, $0.1, $0.2) < ($1.0, $1.1, $1.2) }.map(\.3)
    }

    /// Closed reviews, the latest first.
    var acceptedReviews: [MediaReview] {
        project.reviews.filter { $0.stage == .accepted }.sorted { ($0.resolved ?? "") > ($1.resolved ?? "") }
    }

    var queueCount: Int {
        project.reviews.filter { lane(of: $0) != nil }.count + project.shots.filter { lane(of: $0) != nil }.count
    }

    /// Where the open review is in its list, to move to the next or the previous one.
    var reviewPosition: (index: Int, list: [MediaReview])? {
        guard let review else { return nil }
        let list = review.stage == .accepted ? acceptedReviews : openReviews
        return list.firstIndex { $0.id == review.id }.map { ($0, list) }
    }

    func stepReview(_ delta: Int) {
        guard busy == nil, let (index, list) = reviewPosition, list.indices.contains(index + delta) else { return }
        focusReview(list[index + delta])
    }

    /// After a verdict, the next result that needs one. With none left, the queue.
    private func judge(_ note: MediaReview, _ verdict: (inout MediaReview) -> Void) {
        let open = openReviews
        let index = open.firstIndex { $0.id == note.id } ?? 0
        let next = (open[index...] + open[..<index]).first {
            $0.id != note.id && (lane(of: $0) == .validate || lane(of: $0) == .blocked)
        }
        guard change(note, verdict) else { return }
        rejections[note.id] = nil
        guard reviewID == note.id else { return }
        if let next { focusReview(next) }
        else {
            listReviews()
            inspector = .queue
            message = "Nothing left to validate"
        }
    }

    /// What tells one entry of the history from another: its scene, and its file or its review.
    func title(of item: MediaPresentation) -> String {
        let note = project.reviews.first { $0.id == item.reviewID }
        let code = note.flatMap { place(of: $0)?.span?.shot.code ?? $0.sceneNumber } ?? project.shots.first { $0.id == item.shotID }?.code
        let subject = item.path.map { ($0 as NSString).lastPathComponent } ?? note.map { "Reply to “\($0.text)”" } ?? "Note from the agent"
        return [code, subject].compactMap { $0 }.joined(separator: " · ")
    }
    @ObservationIgnored private var lastDelivery = Date.distantPast
    var search = ""
    /// Consumed by the active session. A shared production never owns a
    /// session's text buffer or persists it as part of the cut.
    var documentRequest: URL?
    var noteDraft: MediaNoteDraft?
    var editingShot: MediaShot?
    private(set) var shotID: String?
    private(set) var reviewID: String?
    /// Unfinished comments of rejections. Looking at another review doesn't lose one.
    var rejections: [String: String] = [:]
    private(set) var proposal: MediaPresentation?
    private(set) var assetGeneration = 0
    private var undoStack = [Edit]()
    private var redoStack = [Edit]()
    @ObservationIgnored private var diskStamp: MediaFiles.Stamp?
    @ObservationIgnored private var inboxStamp: Date?
    private var sides: MediaComparison?
    /// Where to go back to. `source` is the sample of A at that same moment of the cut, and
    /// only that one lends its cut time to a review. None when A shows another moment.
    private var origin: (position: MediaTime, cut: String, source: MediaTime?, isolated: Bool)?
    @ObservationIgnored private var job: Task<Void, Never>?

    var shot: MediaShot? { project.shots.first { $0.id == shotID } }
    var review: MediaReview? { project.reviews.first { $0.id == reviewID } }
    /// Before the first storyboard any file on disk is someone else's. Afterwards edits merge.
    var isBlocked: Bool { document == nil ? diskChanged : diskProblem != nil }
    var hasCut: Bool { !project.shots.isEmpty || project.soundtrack != nil }
    var hasStoryboard: Bool { revision != nil }
    var hasUnsavedWork: Bool { isDirty || noteDraft != nil || editingShot != nil || dividing != nil || isSending }
    var canSave: Bool { root != nil && !requestedStoryboard && busy == nil && (isDirty || (revision == nil && hasCut)) && diskProblem == nil }

    /// An agent can also publish the first board directly from its terminal. On
    /// explicit re-entry, follow it only if the director is still on the empty setup.
    var hasNewStoryboard: Bool {
        guard let root, revision == nil, project.shots.isEmpty, !isDirty, surface == .storyboard,
              storyboardBrief.isEmpty || requestedStoryboard else { return false }
        return MediaFiles.resolve(MediaRepository.path, in: root) != nil
    }
    var canExport: Bool { busy == nil && hasCut && !playback.building }
    var canCancel: Bool { busy == "Exporting MP4" || busy?.hasPrefix("Exporting presentation") == true || busy == "Pinning cut inputs" }
    func cancelJob() { if canCancel { job?.cancel() } }
    var canUndo: Bool { busy == nil && !undoStack.isEmpty }
    var canRedo: Bool { busy == nil && !redoStack.isEmpty }
    var warnings: [String] {
        (catalog?.warnings ?? []) + (inbox?.problems ?? []) + (playback.isCut ? playback.preview?.warnings ?? [] : [])
            + project.lostAnchors.map(lostAnchorWarning)
    }

    func lostAnchorWarning(_ item: MediaGraphic) -> String {
        "Graphic \(item.name) lost the \(item.anchor?.kind == .scene ? "scene" : "line") it followed. It stays at \(item.start.clock)."
    }

    func show(graphics: Bool? = nil, lyrics: Bool? = nil) {
        guard busy == nil else { return }
        var next = project
        if let graphics { next.settings.showsGraphics = graphics ? nil : false }
        if let lyrics { next.settings.showsLyrics = lyrics ? nil : false }
        apply(next, selecting: shotID)
    }

    private func run(_ title: String, operation: @escaping @MainActor () async throws -> Void) {
        guard busy == nil else { return }
        busy = title
        message = nil
        problem = nil
        job = Task {
            defer { busy = nil; job = nil }
            do { try await operation() }
            catch is CancellationError {}
            catch {
                problem = error.localizedDescription
                checkDisk()
            }
        }
    }

    func waitForJob() async { await job?.value }

    func confirmDiscard() -> Bool {
        guard hasUnsavedWork else { return true }
        let alert = NSAlert()
        alert.messageText = !isSending ? "Discard unsaved edits to \(root?.lastPathComponent ?? "this storyboard")?" :
            "Stop waiting to send feedback for \(root?.lastPathComponent ?? "this storyboard")?"
        alert.informativeText = !isSending ? "Cancel to save the project first. Source files are never changed." :
            "Queued feedback stays in Reviews. Leaving this project stops delivery and discards any unsaved edits."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: !isSending ? "Discard" : "Stop and Leave")
        return alert.runModal() == .alertSecondButtonReturn
    }

    func open(_ url: URL, from session: AgentRow? = nil, inspecting: Bool = false, whenOpened: (@MainActor () -> Void)? = nil) {
        guard url.isFileURL, busy == nil, noteDraft == nil, editingShot == nil, dividing == nil else { return }
        let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        let folder = isFolder ? url : url.deletingLastPathComponent()
        let file = isFolder ? nil : url.lastPathComponent
        if let file, MediaKind.detect(file) == nil && WritingFile.Format(file) == nil {
            problem = "Choose a folder, a video, an image, an audio file or a text document."
            return
        }
        let repo = MediaRepository(root: folder)
        if file != nil, inspectProjectLink(url) { return }
        guard confirmDiscard() else { return }
        playback.pause()
        run("Opening folder") { [self] in
            let listing = try await repo.catalog()
            let snapshot = inspecting ? nil : try await repo.read()
            let title = repo.root.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
            var initial = snapshot?.project ?? MediaProject(settings: .init(title: title.isEmpty ? "Untitled" : title))
            initial.assignSceneNumbers()
            try initial.validate()
            let proposals = inspecting ? nil : await repo.inbox(for: initial)
            let toolsStamp = MediaFiles.Stamp(repo.root.appendingPathComponent(MediaProviders.path))
            let tools = inspecting ? nil : await repo.providers()
            // Read everything first. A pause from here on would show half of each project.
            playback.reset()
            if isSending { cancelPendingReviews() }
            repository = repo
            documentRequest = nil
            catalog = listing
            project = initial
            approvals = approvalKey.flatMap { batchDefaults?.dictionary(forKey: $0) as? [String: String] } ?? [:]
            document = snapshot?.document
            diskProblem = nil
            failedStamp = nil
            providers = tools
            providersStamp = toolsStamp
            watcher = nil
            history = nil
            creationMode = initial.settings.playback
            timeline = MediaTimeline(initial.shots)
            revision = snapshot?.revision
            isDirty = false
            diskChanged = false
            diskStamp = snapshot?.stamp
            inboxStamp = nil
            inbox = proposals
            undoStack = []
            redoStack = []
            shotID = initial.shots.first?.id
            reviewID = nil
            rejections = [:]
            proposal = nil
            noteDraft = nil
            editingShot = nil
            origin = nil
            recipient = session.flatMap { MediaRecipient($0, root: repo.root) }
            search = ""
            inspector = .scene
            assetGeneration += 1
            if let file {
                showsLibrary = true
                openAsset(file)
            } else {
                showsLibrary = inspecting
                surface = .storyboard
            }
            previous = nil
            storyboardAuthor = nil
            storyboardBrief = ""
            checkDisk()
            whenOpened?()
            if let snapshot { await startHistory(of: snapshot.document) }
        }
    }

    func inspectProjectLink(_ url: URL) -> Bool {
        guard busy == nil, url.isFileURL, let root,
              MediaKind.detect(url.path) != nil || WritingFile.Format(url.path) != nil,
              let path = relativePath(of: url, in: root) else { return false }
        openAsset(path)
        return true
    }

    func relativePath(of url: URL, in root: URL) -> String? {
        let path = MediaFiles.canonicalRoot(url.deletingLastPathComponent()).appendingPathComponent(url.lastPathComponent).path
        guard path.hasPrefix(root.path + "/") else { return nil }
        let relative = String(path.dropFirst(root.path.count + 1))
        return MediaFiles.resolve(relative, in: root) == nil ? nil : relative
    }

    /// Refresh the inventory independently of the edit, even when both the director and
    /// another writer have unsaved work. Reloading a changed project is a separate choice.
    func refresh() {
        guard let repository else { return }
        run("Refreshing assets") { [self] in
            catalog = try await repository.catalog()
            assetGeneration += 1
            inbox = await repository.inbox(for: project)
            checkDisk()
            if playback.isCut { rebuildPreview() }
            else if let take = playback.a?.take {
                let b = playback.b?.take, offset = playback.compareOffset, linked = playback.linked
                if playback.a?.isEvidence == true {
                    playback.open(take, in: repository.root)
                    playback.region = review?.region
                } else {
                    playback.open(take, in: repository.root, at: review?.time ?? playback.current, note: review)
                }
                if let b { playback.compare(b, in: repository.root, offset: offset, linked: linked) }
            }
            message = "Asset list refreshed"
        }
    }

    func checkDisk() {
        guard let root else { return }
        diskChanged = MediaFiles.Stamp(root.appendingPathComponent(MediaRepository.path)) != diskStamp
        playback.checkSources()
    }

    private var isComposing: Bool { noteDraft != nil || editingShot != nil || dividing != nil }

    /// Bring in whatever changed on disk, from an agent or any other program. The director's
    /// unsaved edits are merged by scene, never dropped.
    func follow() async {
        guard busy == nil, !requestedStoryboard, let repository, document != nil else { return }
        checkDisk()
        guard !isComposing else { return }
        let stamp = MediaFiles.Stamp(repository.root.appendingPathComponent(MediaRepository.path))
        if diskChanged, failedStamp != .some(stamp) {
            do { try await persist(writing: isDirty) }
            catch { await report(error, at: stamp) }
        }
        if isDirty, autosave != nil, saveTask == nil { await flush() }
        let tools = MediaFiles.Stamp(repository.root.appendingPathComponent(MediaProviders.path))
        if tools != providersStamp {
            providersStamp = tools
            providers = await repository.providers()
        }
        await collectReplies()
        refreshStaleMedia()
    }

    /// Wait until a render stops growing before showing it.
    private func refreshStaleMedia() {
        guard busy == nil, !isComposing, let root, !playback.playing, Date().timeIntervalSince(lastFileEvent) > 1.2 else { return }
        if playback.isCut, playback.stale, !playback.building, playback.cutProblem == nil { rebuildPreview() }
        else if surface == .source, let source = playback.a, source.take.sha256 == nil, source.url != nil, source.changed {
            playback.open(source.take, in: root, at: playback.current)
        }
    }

    private func watch() {
        guard watcher == nil, let root, document != nil else { return }
        watcher = FolderWatcher(root) { [weak self] paths in
            guard let self, self.root == root else { return }
            let own = root.path + "/storyboard"
            if paths.contains(where: { !$0.hasPrefix(own) && !$0.dropFirst(root.path.count).contains("/.") }) { filesChanged() }
            if paths.contains(where: { $0.hasPrefix(own) }) { Task { await self.follow() } }
        }
    }

    private func filesChanged() {
        lastFileEvent = Date()
        guard filesTask == nil else { return }
        filesTask = Task { [weak self] in
            // Until the folder is quiet, and at most every few seconds during a long render.
            for _ in 0..<8 {
                try? await Task.sleep(for: .milliseconds(600))
                guard let self else { return }
                if Date().timeIntervalSince(lastFileEvent) > 0.6 { break }
            }
            guard let self else { return }
            filesTask = nil
            guard let repository, let listing = try? await repository.catalog(), repository === self.repository else { return }
            catalog = listing
            assetGeneration += 1
        }
    }

    // MARK: History

    private func startHistory(of document: Data) async {
        guard let support, let root else { return }
        let history = MediaHistory(folder: MediaHistory.folder(in: support, root: root, project: project.id))
        self.history = history
        // A document that differs from the last one seen changed while Shepherdr wasn't looking.
        await remember(document, by: .outside)
    }

    private func remember(_ document: Data, by author: MediaHistory.Author) async {
        do { try await history?.record(document, by: author) }
        catch { problem = "Couldn’t keep this version in the history. \(error.localizedDescription)" }
    }

    /// Bring back the cut of an earlier version. Reviews are a conversation, so they stay.
    func restore(_ entry: MediaHistory.Entry) {
        guard let history else { return }
        run("Restoring version") { [self] in
            let old = try await history.load(entry)
            var next = project
            next.shots = old.shots
            next.soundtrack = old.soundtrack
            next.lyrics = old.lyrics
            next.graphics = old.graphics
            next.settings = old.settings
            apply(next, selecting: old.shots.contains { $0.id == shotID } ? shotID : old.shots.first?.id)
            message = "Restored the version from \(entry.date.formatted(date: .abbreviated, time: .shortened))"
        }
    }

    /// Replace a missing or invalid file with what is on screen.
    func rewriteStoryboard() {
        guard let repository, let root, document != nil, diskProblem != nil else { return }
        run("Restoring storyboard.json") { [self] in
            let url = root.appendingPathComponent(MediaRepository.path)
            if let broken = try? Data(contentsOf: url) { try await history?.setAside(broken) }
            let revision = try await repository.overwrite(project)
            guard let snapshot = try await repository.read(), snapshot.revision == revision else { throw MediaProblem("The file changed again. Check it and retry.") }
            document = snapshot.document
            self.revision = revision
            diskStamp = snapshot.stamp
            diskProblem = nil
            failedStamp = nil
            diskChanged = false
            isDirty = false
            await remember(snapshot.document, by: .director)
        }
    }

    /// Only while the workspace is visible. The folder watcher makes most changes immediate.
    /// This slower check covers whatever it misses, such as network volumes.
    func monitor() async {
        watch()
        defer { watcher = nil }
        while !Task.isCancelled {
            if busy == nil, let repo = repository {
                checkDisk()
                if requestedStoryboard, diskChanged, !isDirty, !isComposing,
                   (try? await repo.read()) != nil, requestedStoryboard, repository === repo, busy == nil, !isDirty {
                    let target = recipient
                    open(repo.root) { [weak self] in self?.recipient = target }
                } else {
                    watch()
                    await follow()
                }
            }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
        }
    }

    /// A reply file belongs to its review: attach it and ask the director to validate it.
    private func collectReplies() async {
        guard let repository, busy == nil else { return }
        let folder = repository.root.appendingPathComponent("storyboard/inbox")
        let stamp = (try? folder.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        guard stamp != inboxStamp else { return }
        inboxStamp = stamp
        let incoming = await repository.inbox(for: project)
        guard repository === self.repository else { return }
        inbox = incoming
        let open = Set(project.reviews.filter { $0.stage == .sent }.map(\.id))
        for item in incoming.proposals where item.reviewID.map(open.contains) == true && busy == nil && proposal == nil {
            linkReply(item)
            await waitForJob()
        }
    }

    func stopWaitingForStoryboard() {
        storyboardAuthor = nil
        message = nil
    }

    /// Only these explicit buttons request agent work. Include the small format guide so
    /// an already-running session can comply even before it reloads its installed skills.
    func requestBoard(importing: Bool, brief: String = "", through cluster: ClusterStore) {
        let cleaned = brief.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let repository, let target = recipient, target.root == repository.root, revision == nil,
              !diskChanged, !isDirty, !requestedStoryboard, project.shots.isEmpty,
              importing ? catalog?.hasFiles == true : !cleaned.isEmpty else { return }
        let name = importing ? "shepherdr-storyboard-import" : "shepherdr-storyboard-new"
        run("Requesting storyboard") { [self] in
            guard try await repository.read() == nil, target == recipient else {
                checkDisk()
                throw MediaProblem("The folder or active session changed. Check for an existing storyboard first.")
            }
            let kit = try AgentTools.bundled()
            guard let guide = kit.files["skills/\(name)/SKILL.md"] else {
                throw MediaProblem("The bundled storyboard skill is missing.")
            }
            let intent = importing ? "Inspect this production folder and prepare a provisional storyboard from its contents. If there are no renders yet, use the script, scene list or source files to propose scenes with linked assets and empty takes." :
                "Create a storyboard from this director's brief (JSON string): \(String(decoding: try JSONEncoder().encode(cleaned), as: UTF8.self))"
            let format = creationMode == .presentation ? "Use --presentation. Plan manual audience steps. Keep speaker text in notes. When no picture is selected use card for public text, or an empty card string for intentional black." : "Use video playback."
            let envelope = #"{"schema":"shepherdr.storyboard/1","id":"<fresh UUID>","settings":{"title":"Project","durationPolicy":"longest","lyricPosition":"bottom","playback":"\#(creationMode.rawValue)"},"scenes":[],"lyrics":[],"reviews":[]}"#
            let request = """
            \(intent)
            \(format)
            Use \(name) in this session's current folder. Create only \(MediaRepository.path) if absent. Do not modify source files, run project scripts, publish anything or spend credits. Report any ambiguous choices here.
            If the installed CLI lacks this command, use the portable format below with exclusive file creation. The envelope is \(envelope).
            \(guide)
            """
            try await target.send(request, through: cluster)
            storyboardAuthor = target.name
            message = "Storyboard requested from \(target.name)"
        }
    }

    func save() {
        guard canSave else { return }
        saveTask?.cancel()
        run("Saving project") { [self] in
            try await persist()
            message = "Saved · \(MediaRepository.path)"
        }
    }

    private func scheduleSave() {
        guard let autosave, document != nil else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            do { try await Task.sleep(for: autosave) } catch { return }
            self?.saveTask = nil
            await self?.flush()
        }
    }

    /// Write pending edits now, without blocking the editor.
    func flush() async {
        guard isDirty, document != nil, diskProblem == nil else { return }
        do { try await persist() }
        catch {
            checkDisk()
            await report(error, at: diskStampNow)
        }
    }

    private var diskStampNow: MediaFiles.Stamp? {
        root.flatMap { MediaFiles.Stamp($0.appendingPathComponent(MediaRepository.path)) }
    }

    /// A file that can't come in needs the director. Anything else, such as another writer
    /// holding the lock, passes: `follow` tries again.
    private func report(_ error: Error, at stamp: MediaFiles.Stamp?) async {
        guard let repository else { return }
        if let snapshot = try? await repository.read(), snapshot.project.id == project.id {
            problem = error.localizedDescription
        } else {
            failedStamp = .some(stamp)
            diskProblem = error.localizedDescription
        }
    }

    /// Creating the first document is always a separate, explicit action.
    func createEmptyBoard() {
        guard repository != nil, revision == nil, project.shots.isEmpty, !isDirty, !diskChanged, !requestedStoryboard else { return }
        run("Creating storyboard") { [self] in
            var board = project
            board.settings.playback = creationMode
            try await persist { $0 = board }
        }
    }

    /// One write at a time, each on top of the previous result.
    private func serialized(_ operation: @escaping @MainActor () async throws -> Void) async throws {
        let previous = gate
        let task = Task {
            await previous?.value
            try await operation()
        }
        gate = Task { _ = try? await task.value }
        try await task.value
    }

    private func persist(frame: Data? = nil, writing: Bool = true,
                         _ edit: @escaping @MainActor (inout MediaProject) throws -> Void = { _ in }) async throws {
        try await serialized { [self] in
            guard let repository else { throw MediaProblem("Choose a media folder first.") }
            let original = project
            var snapshot = original
            try edit(&snapshot)
            guard let base = document else {
                _ = try await repository.save(snapshot, replacing: nil, frame: frame)
                guard let saved = try await repository.read(), repository === self.repository else {
                    throw MediaProblem("The new storyboard changed while saving. Open it again.")
                }
                document = saved.document
                revision = saved.revision
                diskStamp = saved.stamp
                diskChanged = false
                adopt(saved.project, outside: false)
                isDirty = false
                await startHistory(of: saved.document)
                inbox = await repository.inbox(for: project)
                return
            }
            if !writing && isDirty { return }
            let result = try await repository.synchronize(snapshot, base: base, writing: writing, frame: frame)
            guard repository === self.repository else { return }
            // Something can be edited while the file is written. Put it on top of the result.
            let untouched = project == original
            let next = untouched ? result.project : MediaRepository.rebase(project, from: original, onto: result.project)
            document = result.document
            revision = result.revision
            diskStamp = result.stamp
            diskProblem = nil
            failedStamp = nil
            diskChanged = false
            adopt(next, outside: result.outside != nil)
            if writing { isDirty = !untouched }
            var kept = project
            kept.keepLostPlaces(from: original)
            if kept != project { apply(kept, selecting: shotID, record: false) }
            if let mine = result.setAside {
                await remember(mine, by: .director)
                problem = "Your last edit didn’t fit the storyboard on disk. It’s in Versions."
            }
            if let outside = result.outside { await remember(outside, by: .outside) }
            if result.document != result.outside { await remember(result.document, by: .director) }
        }
    }

    /// Show a project that came through the disk. The previous cut stays one undo away.
    private func adopt(_ next: MediaProject, outside: Bool) {
        guard next != project else { return }
        let selection = next.shots.contains { $0.id == shotID } ? shotID : next.shots.first?.id
        apply(next, selecting: selection, record: true, outside: outside)
        if let reviewID, !project.reviews.contains(where: { $0.id == reviewID }) { listReviews() }
        guard outside else { return }
        assetGeneration += 1
        message = "Updated from disk"
    }

    func saveCopy() {
        guard let repository, busy == nil else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "media-edits-\(UUID().uuidString.prefix(6)).json"
        panel.message = "Keep the edits in a new JSON file before reloading. Media and frames stay in the project."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        run("Saving a copy") { [self] in
            try await repository.recover(project, to: url)
            message = "Copy saved · \(url.lastPathComponent)"
        }
    }

    func exportDraft(presentation: MediaPresentationFormat? = nil) {
        guard let root, canExport else { return }
        let panel = NSSavePanel()
        if let presentation {
            guard project.settings.playback == .presentation else { return }
            switch presentation {
            case .singleHTML:
                panel.allowedContentTypes = [.html]
                panel.nameFieldStringValue = "\(root.lastPathComponent)-slides.html"
                panel.message = "One offline HTML file with embedded videos. For long talks, export a folder to reduce browser memory use."
            case .folder:
                panel.nameFieldStringValue = "\(root.lastPathComponent)-slides"
                panel.message = "Create a new folder with index.html and local MP4s. Speaker notes are excluded."
            }
        } else {
            panel.allowedContentTypes = [.mpeg4Movie]
            panel.nameFieldStringValue = "\(root.lastPathComponent)-draft.mp4"
            panel.message = "Continuous 720p / \(MediaClock.name(of: project.settings.frame)) fps movie. Missing media becomes a slate."
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        playback.pause()
        run(presentation != nil ? "Exporting presentation" : "Exporting MP4") { [self] in
            let result: MediaPreview
            if let preview = playback.preview, playback.built == project.cut, !preview.inputsChanged {
                result = preview
            } else {
                result = try await MediaPreview.build(root: root, project: project)
            }
            let warnings = (catalog?.warnings ?? []) + result.warnings
            if !warnings.isEmpty {
                let alert = NSAlert()
                alert.messageText = "Export with \(warnings.count) draft warnings?"
                alert.informativeText = warnings.prefix(5).joined(separator: "\n") +
                    (warnings.count > 5 ? "\n… Open the warnings in Cut to see the rest." : "")
                alert.addButton(withTitle: "Cancel")
                alert.addButton(withTitle: "Export Draft")
                guard alert.runModal() == .alertSecondButtonReturn else { return }
            }
            if let presentation {
                try await result.exportPresentation(project, to: url, format: presentation) { index, count in
                    busy = "Exporting presentation · \(index)/\(count)"
                }
                NSWorkspace.shared.activateFileViewerSelecting([presentation == .singleHTML ? url : url.appendingPathComponent("index.html")])
            } else {
                try await result.export(to: url)
            }
            message = "Exported \(url.lastPathComponent)" + (result.warnings.isEmpty ? "" : " · \(result.warnings.count) draft warnings")
        }
    }

    // MARK: Navigation

    /// Browsing a link or writing a file simply parks playback. Re-entering the
    /// same tab keeps its playhead, source comparison and review selection.
    func navigate(to panel: SessionPanel, in workspace: SessionWorkspace) {
        workspace.show(panel)
        if panel == .storyboard, surface == .storyboard { showCurrent() }
    }

    /// Start from the whole cut. Scope narrows it to one scene.
    func showCurrent() {
        if hasCut { showCut(at: selectedSpan.flatMap { MediaPreview.position(in: $0, frame: project.settings.frame) } ?? .zero) }
    }

    var isolatesScene: Bool { surface == .scene }

    /// Switch between playing everything and playing one scene, at the same picture.
    func isolateScene(_ isolated: Bool) {
        if isolated {
            guard let scene = activeSpan?.shot ?? shot else { return }
            showScene(scene, at: surface == .source ? .zero : scenePosition ?? .zero)
        } else { showCut() }
    }

    /// A thumbnail moves the playhead, or changes scene while one is isolated.
    func choose(_ span: MediaTimeline.Span, near point: MediaTime? = nil) {
        if surface == .scene {
            let local = point.map { MediaTime(max(.zero, $0.cmTime - span.start.cmTime)) }
            showScene(span.shot, at: local ?? .zero)
        } else {
            shotID = span.id
            // The panel is about this scene now, not about the review that was open.
            listReviews()
            goTo(span, near: point)
        }
        inspector = .scene
    }

    func stepScene(_ delta: Int) {
        guard busy == nil, let index = timeline.spans.firstIndex(where: { $0.id == (activeSpan?.id ?? shotID) }),
              timeline.spans.indices.contains(index + delta) else { return }
        choose(timeline.spans[index + delta])
    }

    /// Open a review where its scene is now, so the director judges the current result.
    /// The original moment stays available from the review.
    func focusReview(_ note: MediaReview) {
        guard let place = place(of: note) else { showReview(note); return }
        let tab = inspector
        if surface == .scene, let span = place.span { showScene(span.shot, at: place.local) }
        else {
            // The player rounds down to a preview frame. At the start of a scene that frame can
            // belong to the previous one.
            showCut(at: place.span.flatMap { MediaPreview.position(in: $0, near: place.position, frame: project.settings.frame) } ?? place.position)
            if let span = place.span { shotID = span.id }
        }
        inspector = tab
        reviewID = note.id
        showsInspector = true
    }

    func listReviews() { reviewID = nil; proposal = nil }

    func select(_ shot: MediaShot, take: MediaTake? = nil) {
        guard let root else { return }
        shotID = shot.id
        surface = .source
        clearReview()
        inspector = .scene
        playback.open(take ?? shot.picture ?? shot.takes.first, in: root)
    }

    func openAsset(_ path: String) {
        if WritingFile.Format(path) != nil {
            openReference(MediaReference(path: path))
            return
        }
        inspect(MediaTake(path: path))
    }

    func inspect(_ take: MediaTake) {
        guard let root else { return }
        clearReview()
        surface = .source
        inspector = .scene
        playback.open(take, in: root)
    }

    private func clearReview() {
        previous = nil
        reviewID = nil
        origin = nil
        proposal = nil
    }

    var selectedSpan: MediaTimeline.Span? { timeline.spans.first { $0.id == shotID } }
    var activeSpan: MediaTimeline.Span? {
        surface == .finalCut ? timeline.span(at: playback.current) : selectedSpan
    }

    /// The player clock is local to an isolated scene, global in the final preview.
    /// A historical edit has no position on the current cut.
    var cutPosition: MediaTime? {
        if surface == .finalCut { return playback.current }
        guard surface == .scene, previous == nil, let span = selectedSpan else { return nil }
        return MediaTime(span.start.cmTime + playback.current.cmTime)
    }

    var scenePosition: MediaTime? {
        if surface == .scene { return playback.current }
        guard surface == .finalCut, let span = activeSpan else { return nil }
        return MediaTime(playback.current.cmTime - span.start.cmTime)
    }

    func showBoard() {
        guard let root else { return }
        playback.open(nil, in: root)
        clearReview()
        surface = .storyboard
        inspector = .scene
        if shot == nil { shotID = project.shots.first?.id }
    }

    func showScene(_ scene: MediaShot, at point: MediaTime = .zero, version: MediaSceneVersion? = nil, rebuild: Bool = false) {
        guard let root, let span = timeline.spans.first(where: { $0.id == scene.id }) else { return }
        clearReview()
        shotID = scene.id
        surface = .scene
        inspector = .scene
        previous = version
        var item = span.shot
        if let version {
            item.number = version.number
            item.title = version.title
            item.duration = version.duration
            item.effects = version.effects
            item.clipAudio = version.clipAudio
            item.card = version.card
            item.takes = version.take.map { [$0] } ?? []
            item.selectedID = version.take?.id
        }
        // A previous edit has no trustworthy position in the current music or captions.
        let preview = version == nil
            ? project.section(scenes: [item], start: span.start, end: span.end)
            : MediaProject(shots: [item], settings: .init(durationPolicy: .picture))
        playback.cut(preview, root: root, at: point.cmTime < item.duration.cmTime ? point : .zero, rebuild: rebuild)
    }

    func rebuildPreview() {
        if surface == .scene, let shot { showScene(shot, at: playback.current, version: previous, rebuild: true) }
        else { showCut(at: playback.current, rebuild: true) }
    }

    func showCut(at requested: MediaTime? = nil, rebuild: Bool = false) {
        guard let root, hasCut else { return }
        var time = requested
        if time == nil, surface == .source, let origin, origin.cut == project.cut.id,
           playback.current.cmTime == origin.source?.cmTime {
            time = origin.position
        }
        if time == nil { time = cutPosition }
        if time == nil, let selectedSpan {
            guard let first = MediaPreview.position(in: selectedSpan, frame: project.settings.frame) else {
                problem = "This scene is shorter than a preview frame. Open its source from the storyboard."
                return
            }
            time = first
        }
        clearReview()
        surface = .finalCut
        inspector = .scene
        playback.cut(project, root: root, at: time ?? .zero, rebuild: rebuild)
    }

    func goTo(_ span: MediaTimeline.Span, near point: MediaTime? = nil, rebuild: Bool = false) {
        guard let time = MediaPreview.position(in: span, near: point, frame: project.settings.frame) else {
            problem = "This scene falls between preview frames. Open it from the storyboard."
            return
        }
        if surface == .finalCut && playback.canInspectCut && !rebuild { playback.seek(time) }
        else { showCut(at: time, rebuild: rebuild) }
    }

    func followPlayhead() {
        guard surface == .finalCut, !playback.stale, let span = activeSpan, shotID != span.id else { return }
        shotID = span.id
    }

    private var picture: MediaTake? {
        if let previous { return previous.take }
        return activeSpan?.shot.picture
    }
    var hasPictureHere: Bool {
        guard playback.canInspectCut, let preview = playback.preview else { return false }
        return !preview.showsSlate(at: playback.current) && picture != nil
    }
    var hasOriginalHere: Bool {
        hasPictureHere || (playback.canInspectCut && playback.preview?.playsAudioCue(at: playback.current) == true)
    }
    var canShowOriginal: Bool {
        playback.isCut && (playback.playing || hasOriginalHere || hasMusicHere)
    }
    var hasMusicHere: Bool {
        playback.canInspectCut && playback.preview?.soundtrackTime(at: playback.current) != nil
    }
    var canReviewPreview: Bool {
        playback.canInspectCut && (hasPictureHere || hasMusicHere ||
            (activeSpan != nil && scenePosition != nil && playback.preview?.showsSlate(at: playback.current) == true))
    }

    private func sourcePoint(soundtrack: Bool) -> (MediaTake, MediaTime)? {
        if soundtrack, let track = project.soundtrack, let source = playback.preview?.soundtrackTime(at: playback.current) {
            return (track, source)
        }
        guard !soundtrack, hasOriginalHere, let take = picture, let local = scenePosition else { return nil }
        return (take, MediaKind.detect(take.path) == .image ? .zero : MediaTime(take.inPoint.cmTime + local.cmTime))
    }

    func reviewHere(soundtrack: Bool = false) {
        guard noteDraft == nil, busy == nil else { return }
        if playback.playing {
            // Freeze the visible position. A later seek cancels this callback, so it
            // cannot open feedback for a different frame or a new selection.
            playback.seek(playback.current) { [weak self] in self?.reviewHere(soundtrack: soundtrack) }
            return
        }
        guard playback.isCut else { composeNote(); return }
        guard busy == nil, canReviewPreview, let root, let preview = playback.preview else { return }
        guard !preview.inputsChanged else { playback.checkSources(); return }
        let audio = soundtrack || (activeSpan == nil && hasMusicHere)
        let point = sourcePoint(soundtrack: audio)
        let scene = activeSpan?.shot
        let local = scenePosition
        let time = cutPosition
        let cut = previous == nil ? project.cut.id : playback.built?.id
        // Capture the exact source sample without navigating away from the render.
        // A missing shot can still receive a note on its slate, with no fictitious file.
        problem = nil
        var draft = MediaNoteDraft(projectID: project.id, root: root, shotID: audio ? nil : scene?.id,
                                   at: local ?? .zero, cutTime: time, cutID: cut,
                                   sceneNumber: previous?.number ?? scene?.code, sceneTime: local,
                                   versionID: previous?.id, view: surface == .scene ? .scene : .finalCut)
        let frameTime = playback.current
        // A review is about the complete cut, never about the view without its graphics.
        playback.showsClean = false
        let graphics = previous == nil ? time.map { at in project.graphics(at: at).map(\.id) } ?? [] : []
        let line = project.settings.showsLyrics == false ? nil : time.flatMap { at in project.lyrics.first { $0.start.cmTime <= at.cmTime && at.cmTime < $0.end } }
        let card: String?
        if let previous { card = previous.take == nil || previous.take.map({ MediaKind.detect($0.path) }) == .audio ? previous.card : nil }
        else { card = scene?.visibleCard }
        let effects = previous.map { $0.effects ?? [] } ?? scene?.effects ?? []
        draft.overlay = MediaOverlay(lyric: line, position: line?.position ?? project.settings.lyricPosition, effects: effects, card: card, graphics: graphics)
        if point == nil {
            guard !audio, local != nil, preview.showsSlate(at: frameTime), scene != nil else { return }
            if draft.overlay == nil, let local {
                draft.at = local
                noteDraft = draft
                return
            }
        }
        run("Reading review frame") { [self] in
            if let (take, sample) = point {
                let source = MediaSource(take)
                defer { source.close() }
                try await source.load(in: root)
                draft.at = try await source.inspect(sample)
                draft.source = source
                draft.frame = source.frame
            }
            if draft.overlay != nil { draft.frame = try await preview.composedFrame(at: frameTime) }
            guard !preview.inputsChanged, playback.canInspectCut, playback.preview === preview, playback.current == frameTime else {
                throw MediaProblem("The preview changed. Rebuild before reviewing.")
            }
            noteDraft = draft
        }
    }

    /// One source can be trimmed into several unrelated scenes. Show each usage separately
    /// and never set the user's In/Out marks merely because they opened the original.
    struct Usage: Identifiable {
        let span: MediaTimeline.Span
        let start: MediaTime
        let end: MediaTime
        var id: String { span.id }
    }

    var sourceUsages: [Usage] {
        guard surface == .source, let source = playback.a, source.error == nil else { return [] }
        return timeline.spans.compactMap { span in
            guard let take = span.shot.picture, take.path == source.take.path else { return nil }
            if let pin = take.sha256, let actual = source.verifiedSHA256, pin != actual { return nil }
            return Usage(span: span, start: take.inPoint, end: MediaTime(take.inPoint.cmTime + span.shot.duration.cmTime))
        }
    }

    var canReturnToEdit: Bool { surface == .source && origin != nil && origin?.cut == project.cut.id }

    /// A comparison moves A freely. It still returns to where it started.
    func backToCut() {
        if comparison != nil, canReturnToEdit { returnToEdit() } else { showCut() }
    }

    func returnToEdit() {
        guard let origin, canReturnToEdit else { return }
        if origin.isolated, let span = timeline.span(at: origin.position) {
            showScene(span.shot, at: MediaTime(origin.position.cmTime - span.start.cmTime))
        } else { showCut(at: origin.position) }
    }

    func showSource(soundtrack: Bool = false, review: Bool = false) {
        if review { reviewHere(soundtrack: soundtrack); return }
        if playback.playing {
            playback.seek(playback.current) { [weak self] in self?.showSource(soundtrack: soundtrack) }
            return
        }
        guard busy == nil, let root, playback.canInspectCut, let preview = playback.preview else { return }
        guard !preview.inputsChanged else {
            playback.checkSources()
            problem = "Inputs have changed. Rebuild the preview before inspecting its source."
            return
        }
        // Decide after the seek settles. A playing cut has no inspectable sample yet.
        let useMusic = soundtrack || (!hasOriginalHere && hasMusicHere)
        guard let (take, point) = sourcePoint(soundtrack: useMusic) else {
            problem = "No matching source at this position. Choose a take or inspect the soundtrack."
            return
        }
        let time = cutPosition
        let isolated = surface == .scene
        shotID = useMusic ? nil : activeSpan?.id
        clearReview()
        surface = .source
        inspector = .scene
        let cut = project.cut.id
        playback.open(take, in: root, at: point) { [weak self] in
            guard let self, let time else { return }
            origin = (time, cut, playback.current, isolated)
        }
    }

    func showReview(_ note: MediaReview) {
        guard let root else { return }
        let tab = inspector
        defer { inspector = tab }
        clearReview()
        shotID = place(of: note)?.span?.id ?? note.shotID
        if let source = note.source {
            surface = .source
            playback.open(source, in: root, at: note.time, note: note)
        } else if let shot, let version = shot.versions?.first(where: { $0.id == note.versionID }) {
            showScene(shot, at: note.time, version: version)
        } else if let time = note.cutTime, note.cutID == project.cut.id, let scene = timeline.span(at: time)?.shot,
                  scene.id == note.shotID {
            showCut(at: time)
        } else {
            showBoard()
            problem = "This review refers to an earlier edit. Its original time is in Review."
        }
        reviewID = note.id
        showsInspector = true
    }

    func showEvidence(_ note: MediaReview) {
        guard let root, let path = note.framePath, note.id == reviewID, playback.a?.take.path != path else { return }
        let candidate = playback.b?.take
        let offset = note.time.cmTime + playback.compareOffset
        surface = .source
        playback.open(MediaTake(path: path, sha256: note.frameSHA256), in: root)
        playback.region = note.region
        if let candidate { playback.compare(candidate, in: root, offset: offset) }
    }

    // MARK: Side by side

    /// Also none once either side of the viewer shows something else.
    var comparison: MediaComparison? { sides.flatMap { $0.shows(playback) ? $0 : nil } }
    /// The scene the compare menu starts from.
    var comparisonScene: MediaShot? { surface == .source ? shot : activeSpan?.shot }
    var canCompare: Bool { root != nil && busy == nil && (onScreen != nil) }
    /// A review keeps its own source as A.
    var canSwapSides: Bool { review == nil && playback.a?.loading == false && playback.b?.loading == false && !playback.seeking }

    private var onScreen: MediaComparison.Side? {
        guard surface == .source, let take = playback.a?.take else {
            if let previous, let scene = activeSpan?.shot { return .init(version: previous, in: scene) }
            return activeSpan.flatMap { .init(scene: $0.shot) }
        }
        if let comparison { return comparison.a }
        if let shot, shot.takes.contains(take) || shot.picture?.path == take.path { return .init(take: take, in: shot) ?? .init(file: take) }
        return .init(file: take)
    }

    /// Two scenes, the earlier one on the left. Neighbours open where they meet.
    func compare(_ one: MediaShot, with other: MediaShot) {
        let shots = project.shots
        guard let i = shots.firstIndex(where: { $0.id == one.id }), let j = shots.firstIndex(where: { $0.id == other.id }), i != j else { return }
        guard let a = MediaComparison.Side(scene: shots[min(i, j)]), let b = MediaComparison.Side(scene: shots[max(i, j)]) else {
            problem = "Both scenes need a clip or a picture to compare."
            return
        }
        let meet = abs(i - j) == 1
        open(MediaComparison(a: a, b: b), at: (meet ? a.last : a.first) ?? .zero, b.first ?? .zero, linked: !meet, sameMoment: false)
    }

    /// Put something beside what is on screen, at the matching moment.
    func compare(with side: MediaComparison.Side?) {
        guard busy == nil, let side else { return }
        if playback.playing {
            playback.seek(playback.current) { [weak self] in self?.compare(with: side) }
            return
        }
        guard let a = onScreen else {
            problem = "Nothing on screen to compare with. Open a file or a scene with a picture."
            return
        }
        let shown: MediaTime
        if surface == .source { shown = playback.current }
        else if MediaKind.detect(a.take.path) == .image { shown = .zero }
        else { shown = MediaTime((a.first ?? .zero).cmTime + (scenePosition ?? .zero).cmTime) }
        // A loose file is usually another render of the same clip: same clock, same moment.
        var match = shown.cmTime
        if let from = a.first, let to = side.first { match = match - from.cmTime + to.cmTime }
        else if let to = side.first { match = to.cmTime }
        let next = MediaComparison(a: a, b: side)
        if surface == .source, let root {
            sides = next
            playback.compare(side.take, in: root, at: MediaTime(max(.zero, match)))
        } else { open(next, at: shown, MediaTime(max(.zero, match)), linked: true, sameMoment: true) }
    }

    func compare(file path: String) { compare(with: .init(file: MediaTake(path: path))) }

    func arrange(_ layout: MediaComparison.Layout) {
        guard let comparison, let start = comparison.a.first, let end = comparison.a.last, let other = comparison.b.first else { return }
        playback.place(a: layout == .cut ? end : start, b: other, linked: layout == .starts)
    }

    func swapSides() {
        guard canSwapSides, let root, let a = playback.a?.take, let b = playback.b?.take else { return }
        let here = playback.current, there = playback.comparisonTime, linked = playback.linked
        if let comparison {
            sides = MediaComparison(a: comparison.b, b: comparison.a)
            if let scene = comparison.b.sceneID { shotID = scene }
        }
        origin?.source = nil
        playback.open(b, in: root, at: there)
        playback.compare(a, in: root, at: here, linked: linked)
    }

    private func open(_ next: MediaComparison, at a: MediaTime, _ b: MediaTime, linked: Bool, sameMoment: Bool) {
        guard busy == nil, let root else { return }
        // Keep the way back to the moment of the cut this started from.
        let back = surface == .source ? origin.map { ($0.position, $0.cut, $0.isolated) }
            : cutPosition.map { ($0, project.cut.id, surface == .scene) }
        clearReview()
        surface = .source
        inspector = .scene
        shotID = next.a.sceneID ?? shotID
        sides = next
        playback.open(next.a.take, in: root, at: a) { [weak self] in
            guard let self, let back else { return }
            origin = (back.0, back.1, sameMoment ? playback.current : nil, back.2)
        }
        playback.compare(next.b.take, in: root, at: b, linked: linked)
    }

    func present(_ item: MediaPresentation) {
        guard let root else { return }
        if let note = project.reviews.first(where: { $0.id == item.reviewID }) {
            showReview(note)
            do {
                if let take = try item.aligned(to: note) {
                    if note.source != nil {
                        playback.compare(take, in: root, offset: (item.time ?? note.time).cmTime - note.time.cmTime)
                    } else {
                        surface = .source
                        playback.open(take, in: root, at: item.time)
                    }
                }
            } catch {
                problem = error.localizedDescription
            }
        } else {
            clearReview()
            shotID = item.shotID
            surface = .source
            if let take = item.candidate { playback.open(take, in: root, at: item.time) }
            else if let shot { playback.open(shot.selected, in: root, at: item.time) }
        }
        proposal = item
        showsInspector = true
    }

    // MARK: Editing

    private struct Edit {
        let shots: [MediaShot]
        let soundtrack: MediaTake?
        let settings: MediaSettings
        let lyrics: [MediaLyric]
        let graphics: [MediaGraphic]
        let selection: String?
    }

    private var edit: Edit {
        Edit(shots: project.shots, soundtrack: project.soundtrack, settings: project.settings,
             lyrics: project.lyrics, graphics: project.graphics, selection: shotID)
    }

    func configure(_ settings: MediaSettings, lyrics: [MediaLyric], graphics: [MediaGraphic]? = nil) throws {
        guard busy == nil else { throw MediaProblem("Wait for the current task to finish.") }
        let graphics = graphics ?? project.graphics
        guard settings != project.settings || lyrics != project.lyrics || graphics != project.graphics else { return }
        var next = project
        next.settings = settings
        next.lyrics = lyrics
        next.graphics = graphics
        next.keepLostPlaces(from: project)
        try next.validate()
        apply(next, selecting: shotID)
    }

    func pinCut() {
        guard let root, project.unpinnedCount > 0 else { return }
        run("Pinning cut inputs") { [self] in
            let pinned = try await project.pinSelections(in: root)
            try Task.checkCancellation()
            apply(pinned, selecting: shotID)
            message = "Cut inputs pinned · Save to keep the revisions"
        }
    }

    private func apply(_ change: MediaProject, selecting id: String?, record: Bool = true, outside: Bool? = nil) {
        var updated = change
        updated.assignSceneNumbers()
        for old in project.shots where old.generation?.done != nil {
            guard let i = updated.shots.firstIndex(where: { $0.id == old.id }), updated.shots[i].generation?.sent != old.generation?.sent else { continue }
            var kept = old
            kept.keepFinishedRun()
            if kept.generations != old.generations, updated.shots[i].generations == old.generations { updated.shots[i].generations = kept.generations }
        }
        if outside == nil {
            updated.keepLostPlaces(from: project)
            updated.settleGraphics()
        }
        if record {
            let originals = Dictionary(uniqueKeysWithValues: project.shots.map { ($0.id, $0) })
            for i in updated.shots.indices {
                // An agent that kept the previous edit itself has nothing to add.
                if let original = originals[updated.shots[i].id], outside != false,
                   updated.shots[i].versions == original.versions {
                    updated.shots[i].recordEdit(from: original)
                }
            }
        }
        do { try updated.validate() }
        catch { problem = error.localizedDescription; return }
        let needsTransport = surface == .finalCut &&
            (updated.settings.playback != project.settings.playback || updated.shots.map(\.advance) != project.shots.map(\.advance))
        let needsPreview = playback.isCut && (updated.cut != project.cut || needsTransport)
        let edited = updated.shots != project.shots || updated.soundtrack != project.soundtrack ||
            updated.settings != project.settings || updated.lyrics != project.lyrics || updated.graphics != project.graphics
        if record && edited {
            undoStack.append(edit)
            if undoStack.count > 40 { undoStack.removeFirst() }
            redoStack = []
        }
        project = updated
        timeline = MediaTimeline(project.shots)
        // A manual edit takes precedence over an outstanding first-board request.
        storyboardAuthor = nil
        if outside == nil { isDirty = true }
        shotID = id
        if outside == nil { message = nil }
        // Following the disk must not close the review someone is reading.
        let reading = (reviewID, proposal)
        defer { if outside != nil { (reviewID, proposal) = reading } }
        if needsPreview {
            if surface == .scene, let shot {
                showScene(shot, at: previous == nil ? playback.current : .zero)
            } else if hasCut {
                let time = playback.current.cmTime < timeline.duration.cmTime ? playback.current : .zero
                showCut(at: time)
            } else { playback.reset(); showBoard() }
        }
    }

    private func restore(_ previous: Edit) {
        var next = project
        next.shots = previous.shots
        next.soundtrack = previous.soundtrack
        next.lyrics = previous.lyrics
        next.graphics = previous.graphics
        next.settings = previous.settings
        apply(next, selecting: previous.selection, record: false)
        if surface == .source {
            if let shot { select(shot) }
            else { playback.reset() }
        }
    }

    func undo() {
        guard canUndo, let previous = undoStack.popLast() else { return }
        redoStack.append(edit)
        restore(previous)
    }

    func redo() {
        guard canRedo, let next = redoStack.popLast() else { return }
        undoStack.append(edit)
        restore(next)
    }

    func addPlaceholder() {
        editingShot = MediaShot(number: project.nextSceneNumber, title: "Scene \(project.shots.count + 1)")
    }

    func editShot(_ updated: MediaShot) {
        guard busy == nil else { return }
        var next = project
        if let index = next.shots.firstIndex(where: { $0.id == updated.id }) { next.shots[index] = updated }
        else { next.shots.append(updated) }
        apply(next, selecting: updated.id)
        if surface == .source, let shot { select(shot) }
    }

    func move(_ id: String, to destination: Int) {
        guard busy == nil, project.shots.indices.contains(destination),
              let index = project.shots.firstIndex(where: { $0.id == id }), destination != index else { return }
        var next = project
        let shot = next.shots.remove(at: index)
        next.shots.insert(shot, at: destination)
        apply(next, selecting: shotID)
    }

    func remove(_ id: String) {
        guard busy == nil, let index = project.shots.firstIndex(where: { $0.id == id }) else { return }
        var next = project
        next.shots.remove(at: index)
        let selection = id == shotID ? (next.shots.dropFirst(index).first ?? next.shots.last)?.id : shotID
        apply(next, selecting: selection)
        if surface == .source { if let shot { select(shot) } else { showBoard() } }
    }

    var canSplitHere: Bool {
        guard playback.canInspectCut, previous == nil, let scene = activeSpan?.shot, let at = scenePosition else { return false }
        return at.value > 0 && at.cmTime < scene.duration.cmTime
    }

    func splitHere() {
        guard busy == nil, canSplitHere, let span = activeSpan, let point = scenePosition else { return }
        split(span.shot, boundaries: [point])
    }

    func split(_ scene: MediaShot, into count: Int) {
        split(scene, count: count)
    }

    private func split(_ scene: MediaShot, count: Int? = nil, boundaries: [MediaTime] = []) {
        guard busy == nil, let index = project.shots.firstIndex(of: scene) else { return }
        do {
            let next = try count.map { try project.splitting(scene.id, into: $0) } ?? project.splitting(scene.id, at: boundaries)
            let parts = next.shots[index..<(index + (count ?? boundaries.count + 1))]
            let right = parts[boundaries.isEmpty ? index : index + 1]
            let preview = surface == .scene
            apply(next, selecting: right.id)
            if preview { showScene(right) }
            else if surface == .source { showBoard() }
            message = "\(scene.code) → " + parts.prefix(6).map(\.code).joined(separator: " · ") + (parts.count > 6 ? " …" : "")
            dividing = nil
        } catch { problem = error.localizedDescription }
    }

    func chooseReferences(for scene: MediaShot, as role: MediaReference.Role? = nil) {
        guard let root else { return }
        let panel = NSOpenPanel()
        panel.directoryURL = root
        panel.allowsMultipleSelection = role != .concept
        if role == .concept || role == .frame { panel.allowedContentTypes = [.image] }
        panel.prompt = "Link to \(scene.code)"
        panel.message = "Choose files inside this project. Links leave the files in place."
        if panel.runModal() == .OK { linkReferences(panel.urls, to: scene.id, as: role) }
    }

    func linkReferences(_ urls: [URL], to id: String, as role: MediaReference.Role? = nil) {
        guard busy == nil, let root, let i = project.shots.firstIndex(where: { $0.id == id }) else { return }
        var next = project
        var refs = next.shots[i].assets ?? []
        for url in urls {
            guard url.isFileURL, let path = relativePath(of: url, in: root) else {
                problem = "Link regular files inside the project. Symlinks and hidden paths are excluded."
                return
            }
            if !refs.contains(where: { $0.path == path }) { refs.append(MediaReference(path: path)) }
            next.shots[i].assets = refs
            if let role, let item = refs.first(where: { $0.path == path }) { next.shots[i].assign(role, to: item.id) }
            refs = next.shots[i].assets ?? []
        }
        guard refs != project.shots[i].assets ?? [] else { return }
        apply(next, selecting: id)
    }

    func assign(_ role: MediaReference.Role, to ref: MediaReference, in scene: MediaShot) {
        guard busy == nil, let i = project.shots.firstIndex(where: { $0.id == scene.id }) else { return }
        var next = project
        next.shots[i].assign(role, to: ref.id)
        apply(next, selecting: scene.id)
    }

    func unlink(_ ref: MediaReference, from scene: MediaShot) {
        guard busy == nil, let i = project.shots.firstIndex(of: scene) else { return }
        var next = project
        next.shots[i].assets?.removeAll { $0.id == ref.id }
        apply(next, selecting: scene.id)
    }

    func openReference(_ ref: MediaReference) {
        guard let root, let file = MediaFiles.resolve(ref.path, in: root) else {
            problem = "Missing reference · \(ref.path)"
            return
        }
        if let playable = ref.playable {
            inspect(playable)
        } else if WritingFile.Format(ref.path) != nil {
            playback.pause()
            documentRequest = file
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        }
    }

    func restoreVersion(_ version: MediaSceneVersion, in scene: MediaShot) {
        guard let root, let i = project.shots.firstIndex(of: scene),
              version.shotID == scene.id, scene.versions?.contains(version) == true else { return }
        run("Checking previous edit") { [self] in
            var next = project
            var item = scene
            if var take = version.take {
                let url = try await MediaFiles.verified(take, in: root)
                if take.sha256 == nil { take.sha256 = try await MediaFiles.digest(url) }
                register(&take, in: &item)
                item.selectedID = take.id
            } else { item.selectedID = nil }
            item.duration = version.duration
            item.effects = version.effects
            item.clipAudio = version.clipAudio
            item.advance = version.advance
            item.card = version.card
            next.shots[i] = item
            apply(next, selecting: scene.id)
            if let shot { showScene(shot) }
            message = "Restored edit · Save to keep the change"
        }
    }

    enum Use { case append, alternative, select, trim, soundtrack }

    func use(_ source: MediaSource, as action: Use) {
        let from = playback.start, to = playback.end
        let selection = shotID
        run("Pinning revision") { [self] in
            var take = try await source.pinned()
            guard source.kind == .image || take.inPoint.cmTime < source.duration.cmTime else {
                throw MediaProblem("This take is shorter than its in point. Open it from Library to choose another trim.")
            }
            var next = project
            if action == .soundtrack {
                guard source.kind == .audio else { throw MediaProblem("Choose an audio file.") }
                take.inPoint = from ?? .zero
                next.soundtrack = take
                apply(next, selecting: selection)
                return
            }
            if action == .append {
                let duration: MediaTime
                if let from, let to {
                    take.inPoint = from
                    duration = MediaTime(to.cmTime - from.cmTime)
                } else {
                    duration = source.kind == .image ? MediaTime(seconds: 4) : MediaTime(source.duration.cmTime - take.inPoint.cmTime)
                }
                let item = MediaShot(number: next.nextSceneNumber, title: take.name, duration: duration, takes: [take], selectedID: take.id)
                next.shots.append(item)
                apply(next, selecting: item.id)
                        if let shot { select(shot) }
                return
            }
            guard let index = next.shots.firstIndex(where: { $0.id == selection }) else {
                throw MediaProblem("Choose a shot on the board first.")
            }
            var item = next.shots[index]
            if action == .trim {
                guard let from, let to else { throw MediaProblem("Mark an in and an out point first.") }
                item.duration = MediaTime(to.cmTime - from.cmTime)
                take.inPoint = from
            }
            register(&take, in: &item, replace: action != .alternative)
            if action != .alternative { item.selectedID = take.id }
            next.shots[index] = item
            apply(next, selecting: item.id)
            if action != .alternative, let shot { select(shot) }
            message = action == .alternative ? "Added take · cut unchanged" : "Selection updated · preview the cut"
        }
    }

    private func register(_ take: inout MediaTake, in shot: inout MediaShot, replace: Bool = false) {
        if let i = shot.takes.firstIndex(where: { $0.id == take.id }) {
            if replace, shot.takes[i].path == take.path && (shot.takes[i].sha256 == nil || shot.takes[i].sha256 == take.sha256) {
                shot.takes[i] = take
                return
            }
            take.id = UUID().uuidString
        }
        if let same = shot.takes.first(where: {
            $0.path == take.path && $0.sha256 == take.sha256 && $0.inPoint.cmTime == take.inPoint.cmTime
        }) {
            take = same
        } else {
            shot.takes.append(take)
        }
    }

    func removeSoundtrack() {
        guard busy == nil else { return }
        var next = project
        next.soundtrack = nil
        apply(next, selecting: shotID)
    }

    // MARK: Review

    /// Where a review is in the current cut. Its own clock is the source, so the mark follows
    /// a trim, a split or a reorder. When the picture was replaced, it stays at the same
    /// moment of the scene and `exact` is false.
    struct Place {
        let span: MediaTimeline.Span?
        let local: MediaTime
        let position: MediaTime
        let exact: Bool
    }

    func place(of note: MediaReview) -> Place? {
        func place(_ span: MediaTimeline.Span, _ local: CMTime, exact: Bool) -> Place {
            let last = max(.zero, span.shot.duration.cmTime - project.settings.frame)
            let local = min(max(.zero, local), last)
            return Place(span: span, local: MediaTime(local), position: MediaTime(span.start.cmTime + local), exact: exact)
        }
        func same(_ take: MediaTake?, _ source: MediaTake) -> Bool {
            take?.path == source.path && (take?.sha256 == nil || take?.sha256 == source.sha256)
        }
        let spans = timeline.spans.filter { $0.shot.owns(note) }
        guard let first = spans.first else {
            // A note on the song keeps its place in the song.
            guard note.shotID == nil, let source = note.source, let bed = project.soundtrack, same(bed, source) else { return nil }
            let at = MediaTime(note.time.cmTime - bed.inPoint.cmTime)
            guard at.value >= 0 else { return nil }
            let span = timeline.span(at: at)
            return Place(span: span, local: MediaTime(at.cmTime - (span?.start.cmTime ?? .zero)), position: at, exact: true)
        }
        if let source = note.source {
            for span in spans {
                guard let take = span.shot.picture, same(take, source) else { continue }
                if MediaKind.detect(take.path) == .image { break }
                let local = note.time.cmTime - take.inPoint.cmTime
                if local >= .zero, local < span.shot.duration.cmTime { return place(span, local, exact: true) }
            }
        }
        // A still or a slate has no clock of its own: count along the parts of a split scene.
        var target = first, local = note.sceneTime?.cmTime ?? .zero
        for span in spans.dropFirst() where local >= target.shot.duration.cmTime {
            local = local - target.shot.duration.cmTime
            target = span
        }
        let picture = target.shot.picture
        let unchanged = note.source.map { source in
            same(picture, source) && MediaKind.detect(source.path) == .image
        } ?? (picture == nil)
        return place(target, local, exact: unchanged && local < target.shot.duration.cmTime)
    }

    struct Cue: Identifiable {
        var id: String { note.id }
        let note: MediaReview
        let time: MediaTime
        var exact = true
    }

    /// Every open review on the whole cut, for the timeline.
    var timelineCues: [(cue: Cue, sceneID: String?)] {
        project.reviews.filter { $0.stage != .accepted }.compactMap { note in
            place(of: note).map { (Cue(note: note, time: $0.position, exact: $0.exact), $0.span?.id) }
        }
    }

    /// Marks on the ruler of whatever is playing.
    var reviewCues: [Cue] {
        guard playback.duration.value > 0 else { return [] }
        if playback.isCut {
            guard previous == nil else { return [] }
            let cues = timelineCues
            guard surface == .scene else { return cues.map(\.cue).filter { $0.time.cmTime < playback.duration.cmTime } }
            guard let span = selectedSpan else { return [] }
            return cues.filter { $0.sceneID == span.id }.map {
                Cue(note: $0.cue.note, time: MediaTime($0.cue.time.cmTime - span.start.cmTime), exact: $0.cue.exact)
            }
        }
        guard let source = playback.a, source.error == nil, let digest = source.verifiedSHA256 else { return [] }
        return project.reviews.compactMap { note in
            guard note.stage != .accepted, note.source?.sha256 == digest, note.source?.path == source.take.path,
                  note.time.cmTime < source.duration.cmTime else { return nil }
            return Cue(note: note, time: note.time)
        }
    }

    /// Open reviews of the very same picture, so a second note extends the first.
    func reviews(matching draft: MediaNoteDraft) -> [MediaReview] {
        project.reviews.filter { note in
            guard note.stage != .accepted, !note.isGeneration, note.id != draft.existing?.id, (note.wholeScene == true) == draft.wholeScene else { return false }
            if let source = draft.source?.take {
                return note.source?.path == source.path && note.time.cmTime == draft.at.cmTime &&
                    (source.sha256 == nil || note.source?.sha256 == source.sha256)
            }
            return note.source == nil && note.shotID == draft.shotID && note.time.cmTime == draft.at.cmTime
        }
    }

    /// A note about the scene as a whole, from its thumbnail. No player or frame is needed.
    func reviewScene(_ shot: MediaShot) {
        guard busy == nil, let root, let span = timeline.spans.first(where: { $0.id == shot.id }) else { return }
        playback.pause()
        problem = nil
        noteDraft = MediaNoteDraft(projectID: project.id, root: root, shotID: shot.id, cutTime: span.start, cutID: project.cut.id,
                                   sceneNumber: shot.code, sceneTime: .zero, view: .scene, wholeScene: true)
    }

    func composeNote() {
        guard busy == nil, let root, playback.canReview, let source = playback.a else { return }
        problem = nil
        let range = playback.end == nil ? nil : playback.start
        let at = range ?? playback.current
        let frame = source.frame
        let related = shot?.takes.contains { $0.path == source.take.path } == true ||
            shot?.assets?.contains { $0.path == source.take.path } == true ? shotID : nil
        let anchor = origin.flatMap { value in
            value.cut == project.cut.id && value.source?.cmTime == at.cmTime
                ? value : nil
        }
        if anchor != nil, playback.preview?.inputsChanged != false {
            playback.checkSources()
            problem = "The cut changed. Rebuild it or open this source directly before reviewing."
            return
        }
        let span = anchor.flatMap { timeline.span(at: $0.position) }
        let offset = span.flatMap { item in anchor.map { MediaTime($0.position.cmTime - item.start.cmTime) } }
        noteDraft = MediaNoteDraft(projectID: project.id, root: root, source: source, shotID: related, at: at, end: playback.end,
                                   region: range == nil ? playback.region : nil,
                                   frame: range == nil ? frame : nil, cutTime: anchor?.position, cutID: anchor?.cut,
                                   sceneNumber: span?.shot.code ?? (related != nil ? shot?.code : nil), sceneTime: offset)
    }

    /// Change a note no agent has received yet: its last comment, or its text.
    func editReview(_ note: MediaReview) {
        guard busy == nil, let root, note.stage == .pending, !isQueued(note) else { return }
        problem = nil
        noteDraft = MediaNoteDraft(projectID: project.id, root: root, existing: note)
    }

    func isQueued(_ note: MediaReview) -> Bool {
        queue.contains { $0.batch.reviews.contains { $0.id == note.id } || $0.batch.generations.contains { $0.reviews.contains { $0.id == note.id } } }
    }

    @discardableResult private func change(_ note: MediaReview, _ edit: (inout MediaReview) -> Void) -> Bool {
        guard busy == nil, let index = project.reviews.firstIndex(where: { $0.id == note.id }) else { return false }
        guard !isQueued(note) else {
            problem = "This review is waiting to be sent. Stop sending to change it."
            return false
        }
        var next = project
        edit(&next.reviews[index])
        do { try next.validate() } catch { problem = error.localizedDescription; return false }
        project = next
        isDirty = true
        return true
    }

    func deleteReview(_ note: MediaReview) {
        guard busy == nil, !isQueued(note) else { return }
        project.reviews.removeAll { $0.id == note.id }
        if reviewID == note.id { listReviews() }
        isDirty = true
    }

    /// The director's verdict on finished work.
    func accept(_ note: MediaReview) { judge(note) { $0.accept() } }

    /// Back to the next batch, with what is still missing.
    func reject(_ note: MediaReview, because comment: String) {
        let comment = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !comment.isEmpty else { return }
        judge(note) { $0.reopen(with: comment) }
    }

    func reopen(_ note: MediaReview) { change(note) { $0.reopen() } }

    /// Add to a review instead of writing it twice.
    func extend(_ note: MediaReview, with text: String) {
        noteDraft = nil
        change(note) { item in
            if item.stage == .pending, item.comments?.isEmpty != false { item.text += "\n\n" + text }
            else { item.reopen(with: text) }
        }
        reviewID = note.id
        showsInspector = true
    }

    func addReview(_ draft: MediaNoteDraft, text: String, includeFrame: Bool) {
        guard let repository, busy == nil, diskProblem == nil else { return }
        guard draft.projectID == project.id, draft.root == repository.root, draft.id == noteDraft?.id else {
            problem = "This review belongs to a different project or selection."
            return
        }
        if let existing = draft.existing {
            noteDraft = nil
            change(existing) { item in
                if let last = item.comments?.indices.last { item.comments?[last] = MediaComment(text) } else { item.text = text }
            }
            return
        }
        run("Saving review") { [self] in
            if draft.cutID != nil, !draft.wholeScene, playback.preview?.inputsChanged != false {
                throw MediaProblem("The preview changed. Rebuild before adding feedback.")
            }
            let take = try await draft.source?.pinned()
            let data: Data?
            if includeFrame, let image = draft.frame?.image {
                data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
                guard data != nil else { throw MediaProblem("Couldn’t encode the display frame.") }
            } else { data = nil }
            var note = MediaReview(text: text, shotID: draft.shotID, source: take, time: draft.at,
                                   end: draft.end, region: draft.region, cutTime: draft.cutTime, cutID: draft.cutID, frame: data,
                                   sceneNumber: draft.sceneNumber, sceneTime: draft.sceneTime,
                                   view: draft.view, versionID: draft.versionID, overlay: draft.overlay)
            if draft.wholeScene { note.wholeScene = true }
            let review = note
            try await persist(frame: data) { $0.reviews.append(review) }
            noteDraft = nil
            showsInspector = true
            reviewID = nil
            proposal = nil
            message = "Review added · \(batchCount) to send"
        }
    }

    /// Sending is the director's explicit action. It covers the reviews and the runs on screen.
    func dispatchBatch(to target: MediaRecipient?, through cluster: ClusterStore) {
        guard busy == nil, diskProblem == nil, batchCount > 0, let target,
              target == recipient, target.root == root else {
            problem = "Check the active agent, storyboard and batch before sending."
            return
        }
        let batch = MediaBatch(reviews: nextReviews, generations: nextScenes.map { shot in
            MediaRun(shot, continuing: generationTasks(of: shot), at: timeline.spans.first { $0.id == shot.id }?.start ?? .zero, cutID: project.cut.id)
        })
        run("Preparing batch") { [self] in
            let packet = try batch.packet(projectID: project.id)
            try await persist()
            guard target == recipient, nextReviews == batch.reviews, terms(nextScenes) == terms(batch.generations.map(\.shot)) else {
                throw MediaProblem("The batch, project or agent changed. Check the batch before sending.")
            }
            await enqueue(Delivery(batch: batch, target: target, packet: packet), through: cluster)
        }
    }

    private func terms(_ scenes: [MediaShot]) -> [String?] { scenes.map(\.generationFingerprint) }

    private func enqueue(_ delivery: Delivery, through cluster: ClusterStore) async {
        queue.append(delivery)
        if queue.count == 1 { await offerNext(through: cluster) }
        else { message = "Batch queued for \(delivery.target.name)" }
    }

    func cancelPendingReviews() {
        queue = []
        message = "Stopped waiting. Check the batch before sending again."
    }

    /// The normal session refresh also delivers while the director works elsewhere.
    func deliverPending(through cluster: ClusterStore) {
        guard busy == nil, let next = queue.first, next.target == recipient,
              let row = cluster.agentsByID[next.target.id], !row.isStale,
              row.agent.state == .idle || row.agent.state == .done,
              Date().timeIntervalSince(lastDelivery) > 5 else { return }
        run("Checking queued feedback") { [self] in await offerNext(through: cluster) }
    }

    private func offerNext(through cluster: ClusterStore) async {
        guard let delivery = queue.first else { return }
        let target = delivery.target, batch = delivery.batch
        var attempted = false
        busy = "Checking the batch"
        do {
            // An earlier batch may have edited the storyboard in the meantime.
            try await persist()
            let unchanged: @MainActor @Sendable () -> Bool = { [self] in
                let current = Dictionary(uniqueKeysWithValues: project.reviews.map { ($0.id, $0) })
                return queue.first?.batch.id == batch.id && recipient == target && target.root == root &&
                    batch.reviews.allSatisfy { current[$0.id] == $0 } &&
                    batch.generations.allSatisfy { scene in
                        project.shots.contains { $0.id == scene.id && isApproved($0) && $0.generationFingerprint == scene.shot.generationFingerprint }
                    } &&
                    batch.preparations.allSatisfy { scene in project.shots.contains { $0.id == scene.id && $0.generation == scene.generation && $0.lipSync == scene.lipSync } }
            }
            guard unchanged() else { throw MediaProblem("A review, scene or recipient changed. Check the batch.") }
            // The message only names the batch, so its file has to be there first.
            try await repository?.publish(delivery.packet)
            let accepted = try await target.offer(delivery.packet.message, through: cluster, willPrompt: { attempted = true }, stillValid: unchanged)
            if !accepted { await repository?.withdraw(delivery.packet) }
            guard queue.first?.batch.id == batch.id else { return }
            if accepted {
                lastDelivery = Date()
                queue.removeFirst()
                try await markSent(batch)
                message = "Sent to \(target.name)"
            } else {
                message = "Waiting for \(target.name)"
            }
        } catch {
            if queue.first?.batch.id == batch.id { queue.removeFirst() }
            lastDelivery = Date()
            if attempted {
                // The agent may have it. Never offer it again on its own, least of all a paid run.
                try? await markSent(batch)
                problem = "Delivery unconfirmed. Check the agent before sending these again. \(error.localizedDescription)"
            } else {
                await repository?.withdraw(delivery.packet)
                problem = "Not sent. Check the batch before sending again. \(error.localizedDescription)"
            }
        }
    }

    private func markSent(_ batch: MediaBatch) async throws {
        let reviews = Set(batch.reviews.map(\.id)), scenes = Set(batch.generations.map(\.id)), asked = Set(batch.preparations.map(\.id))
        for id in scenes { approvals[id] = nil }
        try await persist { next in
            for i in next.reviews.indices where reviews.contains(next.reviews[i].id) && next.reviews[i].stage == .pending {
                next.reviews[i].markSent()
            }
            for task in batch.generations.flatMap(\.reviews) {
                let i = next.reviews.firstIndex { $0.id == task.id } ?? next.reviews.endIndex
                if i == next.reviews.endIndex { next.reviews.append(task) }
                next.reviews[i].comments = task.comments
                next.reviews[i].resolved = nil
                next.reviews[i].markSent()
            }
            for i in next.shots.indices where scenes.contains(next.shots[i].id) {
                next.shots[i].keepFinishedRun()
                next.shots[i].generation?.markSent()
                next.shots[i].preparation = nil
            }
            for i in next.shots.indices where asked.contains(next.shots[i].id) {
                next.shots[i].preparation = MediaPreparation(sent: Date().ISO8601Format())
            }
        }
    }

    /// Only the agent knows which tools its session has. Asking never spends anything.
    func requestProviders(through cluster: ClusterStore) {
        guard let target = recipient else { return }
        run("Asking for generation tools") { [self] in
            try await persist()
            try await target.send("""
            New request from the storyboard: list your video generation tools.
            Follow "Generation tools" in the shepherdr-storyboard-review skill (`~/.shepherdr/bin/shepherdr skill shepherdr-storyboard-review` prints it) to update \(MediaProviders.path) and the missing prices of the scenes. Generate and spend nothing, and don’t work on any review.
            """, through: cluster)
            message = "Asked \(target.name) for its generation tools"
        }
    }

    func linkReply(_ item: MediaPresentation) {
        guard let root, project.reviews.contains(where: { $0.id == item.reviewID }) else { return }
        run("Checking reply") { [self] in
            if let note = project.reviews.first(where: { $0.id == item.reviewID }), let take = try item.aligned(to: note) {
                _ = try await MediaFiles.verified(take, in: root)
            }
            try await persist { [self] next in
                guard let index = next.reviews.firstIndex(where: { $0.id == item.reviewID }) else { return }
                if var take = try item.aligned(to: next.reviews[index]),
                   let i = next.shots.firstIndex(where: { $0.owns(next.reviews[index]) }) {
                    register(&take, in: &next.shots[i])
                }
                if !next.reviews[index].replies.contains(where: { $0.id == item.id }) { next.reviews[index].replies.append(item) }
                if next.reviews[index].stage == .sent { next.reviews[index].done = Date().ISO8601Format() }
            }
            inbox = await repository?.inbox(for: project)
            proposal = nil
            message = "Reply saved · selection unchanged"
        }
    }
}

struct MediaNoteDraft: Identifiable {
    let id = UUID()
    let projectID: String
    let root: URL
    var source: MediaSource?
    var shotID: String?
    var at: MediaTime = .zero
    var end: MediaTime?
    var region: MediaRegion?
    var frame: MediaFrame?
    var overlay: MediaOverlay?
    var cutTime: MediaTime?
    var cutID: String?
    var sceneNumber: String?
    var sceneTime: MediaTime?
    var versionID: String?
    var view: MediaReview.View = .source
    var wholeScene = false
    var existing: MediaReview?
}
