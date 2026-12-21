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
            if !studio.confirmDiscard() { return .terminateCancel }
        }
        return model.confirmClosingDocuments() ? .terminateNow : .terminateCancel
    }
}

/// The edit session outlives a mode change. No indexing, playback, agent or file write starts
/// when Shepherdr launches. Only an explicit Open binds this window to a local folder.
@MainActor @Observable
final class MediaStudio {
    enum Rail: String, CaseIterable { case board = "Board", assets = "Library", reviews = "Reviews" }
    enum Inspector: String, CaseIterable { case edit = "Scene", notes = "Review" }
    enum Surface { case storyboard, scene, finalCut, source }
    private(set) var surface = Surface.storyboard
    private(set) var previous: MediaSceneVersion?
    var dividing: MediaShot?
    // Keep an unsent brief across mode changes, scoped to this production only.
    var storyboardBrief = ""
    var creationMode: MediaSettings.Playback = .video
    var showsConfiguration = false
    private(set) var storyboardAuthor: String?
    var requestedStoryboard: Bool { storyboardAuthor != nil }

    let playback = MediaPlayback()
    private(set) var repository: MediaRepository?
    var root: URL? { repository?.root }
    private(set) var catalog: MediaCatalog?
    private(set) var project = MediaProject()
    private(set) var timeline = MediaTimeline([])
    private(set) var revision: String?
    private(set) var isDirty = false
    private(set) var diskChanged = false
    private(set) var inbox: MediaRepository.Inbox?
    private(set) var busy: String?
    var message: String?
    var problem: String?
    var rail = Rail.board
    var inspector = Inspector.edit
    var showsInspector = true
    var showsPreviewReviews = false
    var recipient: MediaRecipient? {
        didSet {
            // A queued note is consent to prompt one session only. Changing the link
            // leaves the saved review for the director to send explicitly.
            if recipient != oldValue && !pendingReviews.isEmpty { cancelPendingReviews() }
        }
    }
    /// Draft membership never authorizes delivery. A dispatch freezes both its
    /// contents and its recipient, even if another batch is assembled meanwhile.
    private struct Delivery {
        let id = UUID()
        let notes: [MediaReview]
        let target: MediaRecipient
        let prompt: String
    }
    private var queue: [Delivery] = []
    var pendingReviews: [MediaReview] { queue.flatMap(\.notes) }
    private let batchDefaults: UserDefaults?
    private var draftKey: String? {
        guard let root else { return nil }
        return "reviewBatch.v1." + MediaFiles.hash(Data((root.path + "\0" + project.id).utf8))
    }

    init(batchDefaults: UserDefaults? = nil) { self.batchDefaults = batchDefaults }

    /// Only the order of selected IDs is local. The text and evidence come from
    /// the storyboard. Neither a recipient nor permission to send can be restored.
    private(set) var stagedReviews: [MediaReview] = [] {
        didSet {
            guard let batchDefaults, let draftKey else { return }
            if stagedReviews.isEmpty { batchDefaults.removeObject(forKey: draftKey) }
            else { batchDefaults.set(stagedReviews.map(\.id), forKey: draftKey) }
        }
    }

    private func restoreSelection(_ ids: [String]?) {
        let selected = ids ?? draftKey.flatMap { batchDefaults?.stringArray(forKey: $0) } ?? []
        var available = Dictionary(uniqueKeysWithValues: project.reviews.filter { $0.resolved == nil }.map { ($0.id, $0) })
        stagedReviews = selected.compactMap { available.removeValue(forKey: $0) }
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
    private(set) var proposal: MediaPresentation?
    private(set) var assetGeneration = 0
    private var undoStack = [Edit]()
    private var redoStack = [Edit]()
    @ObservationIgnored private var diskStamp: MediaFiles.Stamp?
    @ObservationIgnored private var inboxStamp: Date?
    private var origin: (position: MediaTime, cut: String, source: MediaTime, isolated: Bool)?
    @ObservationIgnored private var job: Task<Void, Never>?

    var shot: MediaShot? { project.shots.first { $0.id == shotID } }
    var review: MediaReview? { project.reviews.first { $0.id == reviewID } }
    var hasCut: Bool { !project.shots.isEmpty || project.soundtrack != nil }
    var hasStoryboard: Bool { revision != nil }
    var hasUnsavedWork: Bool { isDirty || noteDraft != nil || editingShot != nil || dividing != nil || !pendingReviews.isEmpty }
    var canSave: Bool { root != nil && !requestedStoryboard && busy == nil && (isDirty || (revision == nil && hasCut)) && !diskChanged }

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
            catch { problem = error.localizedDescription }
        }
    }

    func waitForJob() async { await job?.value }

    func confirmDiscard() -> Bool {
        guard hasUnsavedWork else { return true }
        let alert = NSAlert()
        alert.messageText = pendingReviews.isEmpty ? "Discard unsaved edits to \(root?.lastPathComponent ?? "this storyboard")?" :
            "Stop waiting to send feedback for \(root?.lastPathComponent ?? "this storyboard")?"
        alert.informativeText = pendingReviews.isEmpty ? "Cancel to save the project first. Source files are never changed." :
            "Queued feedback stays in Reviews. Leaving this project stops delivery and discards any unsaved edits."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: pendingReviews.isEmpty ? "Discard" : "Stop and Leave")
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
            playback.reset()
            if !pendingReviews.isEmpty { cancelPendingReviews() }
            let selected = root == repo.root && project.id == initial.id ? stagedReviews.map(\.id) : nil
            repository = repo
            documentRequest = nil
            catalog = listing
            project = initial
            restoreSelection(selected)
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
            proposal = nil
            noteDraft = nil
            editingShot = nil
            origin = nil
            recipient = session.flatMap { MediaRecipient($0, root: repo.root) }
            showsPreviewReviews = false
            search = ""
            inspector = .edit
            assetGeneration += 1
            if let file {
                rail = .assets
                openAsset(file)
            } else {
                rail = inspecting ? .assets : .board
                surface = .storyboard
            }
            previous = nil
            storyboardAuthor = nil
            storyboardBrief = ""
            checkDisk()
            whenOpened?()
        }
    }

    func inspectProjectLink(_ url: URL) -> Bool {
        guard busy == nil, url.isFileURL, let root,
              MediaKind.detect(url.path) != nil || WritingFile.Format(url.path) != nil,
              let path = relativePath(of: url, in: root) else { return false }
        openAsset(path)
        return true
    }

    private func relativePath(of url: URL, in root: URL) -> String? {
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
                let b = playback.b?.take, offset = playback.compareOffset
                if playback.a?.isEvidence == true {
                    playback.open(take, in: repository.root)
                    playback.region = review?.region
                } else {
                    playback.open(take, in: repository.root, at: review?.time ?? playback.current, note: review)
                }
                if let b { playback.compare(b, in: repository.root, offset: offset) }
            }
            message = "Asset list refreshed"
        }
    }

    func checkDisk() {
        guard let root else { return }
        diskChanged = MediaFiles.Stamp(root.appendingPathComponent(MediaRepository.path)) != diskStamp
        playback.checkSources()
    }

    /// Only while the workspace is visible. The inbox directory timestamp catches atomic
    /// publications. Refresh also discovers in-place changes and newly rendered files.
    func monitor() async {
        while !Task.isCancelled {
            if busy == nil, let repo = repository {
                checkDisk()
                let url = repo.root.appendingPathComponent("storyboard/inbox")
                let stamp = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
                if requestedStoryboard, diskChanged, !isDirty, noteDraft == nil, editingShot == nil, dividing == nil,
                   (try? await repo.read()) != nil, requestedStoryboard, repository === repo, busy == nil, !isDirty {
                    let target = recipient
                    open(repo.root) { [weak self] in self?.recipient = target }
                } else if stamp != inboxStamp {
                    inboxStamp = stamp
                    let incoming = await repo.inbox(for: project)
                    if repository === repo { inbox = incoming }
                }
            }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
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
        run("Saving project") { [self] in
            try await persist(project)
            message = "Saved · \(MediaRepository.path)"
        }
    }

    /// Creating the first document is always a separate, explicit action.
    func createEmptyBoard() {
        guard repository != nil, revision == nil, project.shots.isEmpty, !isDirty, !diskChanged, !requestedStoryboard else { return }
        run("Creating storyboard") { [self] in
            var board = project
            board.settings.playback = creationMode
            try await persist(board)
        }
    }

    private func persist(_ snapshot: MediaProject, frame: Data? = nil) async throws {
        guard let repository else { throw MediaProblem("Choose a media folder first.") }
        do {
            revision = try await repository.save(snapshot, replacing: revision, frame: frame)
        } catch {
            checkDisk()
            throw error
        }
        project = snapshot
        if !stagedReviews.isEmpty { restoreSelection(stagedReviews.map(\.id)) }
        timeline = MediaTimeline(snapshot.shots)
        isDirty = false
        let latest = try? await repository.read()
        diskChanged = latest?.revision != revision
        if !diskChanged { diskStamp = latest?.stamp }
        inbox = await repository.inbox(for: project)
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
            panel.message = "Continuous 720p / 30 fps movie. Missing media becomes a slate."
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
        if panel == .preview, surface != .finalCut, hasCut {
            showCut(at: .zero)
        } else if panel == .scenes, surface == .finalCut || surface == .storyboard {
            rail = .board
            if let scene = activeSpan?.shot ?? shot ?? project.shots.first {
                showScene(scene, at: scenePosition ?? .zero)
            } else if surface != .storyboard { showBoard() }
        }
    }

    func focusReview(_ note: MediaReview) {
        // Keep the montaged picture on screen when the review still points to
        // this exact cut. A superseded cut has no trustworthy playhead here.
        if surface == .finalCut, note.cutID == project.cut.id, let position = note.cutTime {
            if playback.canInspectCut { playback.seek(position) } else { showCut(at: position) }
            reviewID = note.id
            proposal = nil
            showsPreviewReviews = true
        } else if surface == .scene, note.view == .scene, note.shotID == shotID,
                  note.cutID == project.cut.id, let time = note.sceneTime, let shot {
            showScene(shot, at: time)
            reviewID = note.id
            inspector = .notes
        } else {
            showReview(note)
        }
    }

    func listReviews() { reviewID = nil; proposal = nil }

    func select(_ shot: MediaShot, take: MediaTake? = nil) {
        guard let root else { return }
        shotID = shot.id
        surface = .source
        clearReview()
        inspector = .edit
        playback.open(take ?? shot.selected ?? shot.takes.first, in: root)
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
        inspector = .edit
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
        rail = .board
        inspector = .edit
        if shot == nil { shotID = project.shots.first?.id }
    }

    func showScene(_ scene: MediaShot, at point: MediaTime = .zero, version: MediaSceneVersion? = nil, rebuild: Bool = false) {
        guard let root, let span = timeline.spans.first(where: { $0.id == scene.id }) else { return }
        clearReview()
        shotID = scene.id
        surface = .scene
        inspector = .edit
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
           playback.current.cmTime == origin.source.cmTime {
            time = origin.position
        }
        if time == nil { time = cutPosition }
        if time == nil, let selectedSpan {
            guard let first = MediaPreview.position(in: selectedSpan) else {
                problem = "This scene is shorter than a preview frame. Open its source from the storyboard."
                return
            }
            time = first
        }
        clearReview()
        surface = .finalCut
        inspector = .edit
        playback.cut(project, root: root, at: time ?? .zero, rebuild: rebuild)
    }

    func goTo(_ span: MediaTimeline.Span, near point: MediaTime? = nil, rebuild: Bool = false) {
        guard let time = MediaPreview.position(in: span, near: point) else {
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
        return activeSpan?.shot.selected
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
        let line = time.flatMap { at in project.lyrics.first { $0.start.cmTime <= at.cmTime && at.cmTime < $0.end } }
        let card: String?
        if let previous { card = previous.take == nil || previous.take.map({ MediaKind.detect($0.path) }) == .audio ? previous.card : nil }
        else { card = scene?.visibleCard }
        let effects = previous.map { $0.effects ?? [] } ?? scene?.effects ?? []
        draft.overlay = MediaOverlay(lyric: line, position: project.settings.lyricPosition, effects: effects, card: card)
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
            guard let take = span.shot.selected, take.path == source.take.path else { return nil }
            if let pin = take.sha256, let actual = source.verifiedSHA256, pin != actual { return nil }
            return Usage(span: span, start: take.inPoint, end: MediaTime(take.inPoint.cmTime + span.shot.duration.cmTime))
        }
    }

    var canReturnToEdit: Bool { surface == .source && origin != nil && origin?.cut == project.cut.id }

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
        inspector = .edit
        let cut = project.cut.id
        playback.open(take, in: root, at: point) { [weak self] in
            guard let self, let time else { return }
            origin = (time, cut, playback.current, isolated)
        }
    }

    func showReview(_ note: MediaReview) {
        guard let root else { return }
        clearReview()
        shotID = note.shotID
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
        inspector = .notes
        showsInspector = true
        if surface == .finalCut { showsPreviewReviews = true }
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
        inspector = .notes
        showsInspector = true
    }

    // MARK: Editing

    private struct Edit {
        let shots: [MediaShot]
        let soundtrack: MediaTake?
        let settings: MediaSettings
        let lyrics: [MediaLyric]
        let selection: String?
    }

    private var edit: Edit {
        Edit(shots: project.shots, soundtrack: project.soundtrack, settings: project.settings,
             lyrics: project.lyrics, selection: shotID)
    }

    func configure(_ settings: MediaSettings, lyrics: [MediaLyric]) throws {
        guard busy == nil else { throw MediaProblem("Wait for the current task to finish.") }
        guard settings != project.settings || lyrics != project.lyrics else { return }
        var next = project
        next.settings = settings
        next.lyrics = lyrics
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

    private func apply(_ change: MediaProject, selecting id: String?, record: Bool = true) {
        var updated = change
        updated.assignSceneNumbers()
        if record {
            let originals = Dictionary(uniqueKeysWithValues: project.shots.map { ($0.id, $0) })
            for i in updated.shots.indices {
                if let original = originals[updated.shots[i].id] {
                    updated.shots[i].recordEdit(from: original)
                }
            }
        }
        do { try updated.validate() }
        catch { problem = error.localizedDescription; return }
        let needsTransport = surface == .finalCut &&
            (updated.settings.playback != project.settings.playback || updated.shots.map(\.advance) != project.shots.map(\.advance))
        let needsPreview = playback.isCut && (updated.cut != project.cut || needsTransport)
        if record {
            undoStack.append(edit)
            if undoStack.count > 40 { undoStack.removeFirst() }
            redoStack = []
        }
        project = updated
        timeline = MediaTimeline(project.shots)
        // A manual edit takes precedence over an outstanding first-board request.
        storyboardAuthor = nil
        isDirty = true
        shotID = id
        message = nil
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
        rail = .board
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

    func chooseReferences(for scene: MediaShot) {
        guard let root else { return }
        let panel = NSOpenPanel()
        panel.directoryURL = root
        panel.allowsMultipleSelection = true
        panel.prompt = "Link to \(scene.code)"
        panel.message = "Choose files inside this project. Links leave the files in place."
        if panel.runModal() == .OK { linkReferences(panel.urls, to: scene.id) }
    }

    func linkReferences(_ urls: [URL], to id: String) {
        guard busy == nil, let root, let i = project.shots.firstIndex(where: { $0.id == id }) else { return }
        var next = project
        var refs = next.shots[i].assets ?? []
        for url in urls {
            guard url.isFileURL, let path = relativePath(of: url, in: root) else {
                problem = "Link regular files inside the project. Symlinks and hidden paths are excluded."
                return
            }
            if !refs.contains(where: { $0.path == path }) { refs.append(MediaReference(path: path)) }
        }
        guard refs.count != (project.shots[i].assets ?? []).count else { return }
        next.shots[i].assets = refs
        apply(next, selecting: id)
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
                rail = .board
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

    struct Cue: Identifiable {
        var id: String { note.id }
        let note: MediaReview
        let time: MediaTime
    }

    /// Marks on the ruler are shortcuts to the original review. Never guess a new position
    /// from a matching file name, or carry a cut marker across a trim or reorder.
    var reviewCues: [Cue] {
        guard !playback.playing, !playback.seeking, playback.duration.value > 0 else { return [] }
        let pending = project.reviews.filter { $0.resolved == nil }
        guard !pending.isEmpty else { return [] }
        if playback.isCut {
            guard playback.canInspectCut, previous == nil, let preview = playback.preview else { return [] }
            let cut = project.cut.id
            return pending.compactMap { note in
                guard note.cutID == cut, let at = note.cutTime else { return nil }
                let local: MediaTime
                if surface == .scene {
                    guard let span = selectedSpan, timeline.span(at: at)?.id == span.id else { return nil }
                    local = MediaTime(at.cmTime - span.start.cmTime)
                } else { local = at }
                let take: MediaTake?
                if let id = note.shotID {
                    guard let span = timeline.span(at: at), span.id == id else { return nil }
                    if preview.showsSlate(at: local) && !preview.playsAudioCue(at: local) {
                        return note.source == nil ? Cue(note: note, time: local) : nil
                    }
                    take = span.shot.selected
                } else {
                    guard preview.soundtrackTime(at: local) != nil else { return nil }
                    take = project.soundtrack
                }
                guard let source = note.source, take?.path == source.path, take?.sha256 == source.sha256 else { return nil }
                return Cue(note: note, time: local)
            }
        }
        guard let source = playback.a, source.error == nil, let digest = source.verifiedSHA256 else { return [] }
        return pending.compactMap { note in
            guard note.source?.sha256 == digest, note.source?.path == source.take.path,
                  note.time.cmTime < source.duration.cmTime else { return nil }
            return Cue(note: note, time: note.time)
        }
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
            value.cut == project.cut.id && value.source.cmTime == at.cmTime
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

    func sendExisting(_ note: MediaReview) {
        guard busy == nil, let root, project.reviews.contains(note),
              !pendingReviews.contains(where: { $0.id == note.id }) else { return }
        problem = nil
        noteDraft = MediaNoteDraft(projectID: project.id, root: root, existing: note)
    }

    func stage(_ note: MediaReview) {
        guard busy == nil, !diskChanged, note.resolved == nil, project.reviews.contains(note),
              !stagedReviews.contains(where: { $0.id == note.id }),
              !pendingReviews.contains(where: { $0.id == note.id }) else { return }
        stagedReviews.append(note)
    }

    func unstage(_ note: MediaReview) {
        guard busy == nil else { return }
        stagedReviews.removeAll { $0.id == note.id }
    }

    func addToBatch(_ draft: MediaNoteDraft, text: String, includeFrame: Bool) {
        saveReview(draft, text: text, includeFrame: includeFrame, dispatch: nil)
    }

    /// Explicit single delivery remains available from an existing saved review.
    func submit(_ draft: MediaNoteDraft, text: String, includeFrame: Bool, to target: MediaRecipient?, through cluster: ClusterStore) {
        guard let target, target == recipient, target.root == root else {
            problem = "Select the active agent for this folder before sending feedback."
            return
        }
        saveReview(draft, text: text, includeFrame: includeFrame, dispatch: (target, cluster))
    }

    private func saveReview(_ draft: MediaNoteDraft, text: String, includeFrame: Bool,
                            dispatch: (MediaRecipient, ClusterStore)?) {
        guard let repository, busy == nil, !diskChanged else { return }
        guard draft.projectID == project.id, draft.root == repository.root, draft.id == noteDraft?.id else {
            problem = "This review belongs to a different project or selection."
            return
        }
        run("Saving review") { [self] in
            let note: MediaReview
            if let existing = draft.existing {
                note = existing
                if isDirty { try await persist(project) }
            } else {
                if draft.cutID != nil, playback.preview?.inputsChanged != false {
                    throw MediaProblem("The preview changed. Rebuild before sending feedback.")
                }
                let take = try await draft.source?.pinned()
                let data: Data?
                if includeFrame, let image = draft.frame?.image {
                    data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
                    guard data != nil else { throw MediaProblem("Couldn’t encode the display frame.") }
                } else { data = nil }
                note = MediaReview(text: text, shotID: draft.shotID, source: take, time: draft.at,
                                   end: draft.end, region: draft.region, cutTime: draft.cutTime, cutID: draft.cutID, frame: data,
                                   sceneNumber: draft.sceneNumber, sceneTime: draft.sceneTime,
                                   view: draft.view, versionID: draft.versionID, overlay: draft.overlay)
                var next = project
                next.reviews.append(note)
                try await persist(next, frame: data)
            }
            noteDraft = nil
            inspector = .notes
            if draft.view == .finalCut { showsPreviewReviews = true }
            else { showsInspector = true }
            reviewID = note.id
            proposal = nil
            if let (target, cluster) = dispatch {
                guard recipient == target else { throw MediaProblem("Review saved. The active agent changed.") }
                stagedReviews.removeAll { $0.id == note.id }
                let delivery = Delivery(notes: [note], target: target, prompt: try note.packet(projectID: project.id))
                await enqueue(delivery, through: cluster)
            } else {
                stagedReviews.append(note)
                message = "Saved · \(stagedReviews.count) in batch"
            }
        }
    }

    func dispatchBatch(to target: MediaRecipient?, through cluster: ClusterStore) {
        guard busy == nil, !diskChanged, !stagedReviews.isEmpty, let target,
              target == recipient, target.root == root else {
            problem = "Check the active agent, storyboard and batch before sending."
            return
        }
        let notes = stagedReviews
        run("Preparing batch") { [self] in
            let packet = try MediaReview.batchPacket(notes, projectID: project.id, batchID: UUID())
            guard Set(notes).isSubset(of: Set(project.reviews)) else {
                throw MediaProblem("A review changed. Check the batch before sending.")
            }
            if isDirty { try await persist(project) }
            guard !diskChanged, target == recipient, stagedReviews == notes else {
                throw MediaProblem("The batch, project or agent changed. Check the batch before sending.")
            }
            stagedReviews = []
            await enqueue(Delivery(notes: notes, target: target, prompt: packet), through: cluster)
        }
    }

    private func enqueue(_ delivery: Delivery, through cluster: ClusterStore) async {
        queue.append(delivery)
        if queue.count == 1 { await offerNext(through: cluster) }
        else { message = "Batch queued for \(delivery.target.name)" }
    }

    func cancelPendingReviews() {
        let cancelled = pendingReviews
        queue = []
        restoreSelection((cancelled + stagedReviews).map(\.id))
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
        guard let repository, let delivery = queue.first else { return }
        let target = delivery.target
        let notes = delivery.notes
        var attempted = false
        busy = "Verifying \(notes.count) reviews"
        do {
            guard let disk = try await repository.read(), disk.revision == revision,
                  disk.project.id == project.id, target == recipient, target.root == repository.root else {
                throw MediaProblem("The storyboard or recipient changed. Check the saved reviews.")
            }
            let saved = Set(disk.project.reviews), local = Set(project.reviews)
            var checked = [URL: MediaFiles.Stamp]()
            var verified = [String: String]()
            for note in notes {
                guard saved.contains(note), local.contains(note) else {
                    throw MediaProblem("A review changed. Check the saved reviews.")
                }
                var files: [MediaTake] = []
                if let source = note.source { files.append(source) }
                if let path = note.framePath { files.append(MediaTake(path: path, sha256: note.frameSHA256)) }
                for file in files {
                    if let digest = file.sha256, verified[file.path] == digest { continue }
                    let url = try await MediaFiles.verified(file, in: repository.root)
                    guard let stamp = MediaFiles.Stamp(url) else { throw MediaProblem("Missing review evidence.") }
                    checked[url] = stamp
                    verified[file.path] = file.sha256
                }
            }
            let accepted = try await target.offer(delivery.prompt, through: cluster, willPrompt: {
                attempted = true
            }, stillValid: { [self] in
                queue.first?.id == delivery.id && recipient == target && revision == disk.revision &&
                    MediaFiles.Stamp(repository.root.appendingPathComponent(MediaRepository.path)) == disk.stamp &&
                    checked.allSatisfy { MediaFiles.Stamp($0.key) == $0.value }
            })
            guard queue.first?.id == delivery.id else { return }
            if accepted {
                lastDelivery = Date()
                queue.removeFirst()
                message = "Herdr accepted \(notes.count) \(notes.count == 1 ? "review" : "reviews") for \(target.name)"
            } else {
                message = "Waiting for \(target.name) · \(pendingReviews.count) queued"
            }
        } catch {
            guard queue.first?.id == delivery.id else { return }
            lastDelivery = Date()
            queue.removeFirst()
            if attempted {
                // Never reselect an uncertain delivery for the next batch.
                problem = "Delivery unconfirmed. Check the agent before resending from Reviews. \(error.localizedDescription)"
            } else {
                restoreSelection((notes + stagedReviews).map(\.id))
                problem = "Not sent. Check the batch before sending again. \(error.localizedDescription)"
            }
        }
    }

    func resolve(_ note: MediaReview) {
        guard busy == nil, let index = project.reviews.firstIndex(where: { $0.id == note.id }) else { return }
        if pendingReviews.contains(where: { $0.id == note.id }) {
            problem = "Stop the queued batch before resolving a review."
            return
        }
        unstage(note)
        project.reviews[index].resolved = note.resolved == nil ? Date().ISO8601Format() : nil
        isDirty = true
    }

    func linkReply(_ item: MediaPresentation) {
        guard let root, let index = project.reviews.firstIndex(where: { $0.id == item.reviewID }) else { return }
        run("Checking reply") { [self] in
            var next = project
            if var candidate = try item.aligned(to: next.reviews[index]) {
                _ = try await MediaFiles.verified(candidate, in: root)
                if let i = next.shots.firstIndex(where: { $0.id == next.reviews[index].shotID }) {
                    register(&candidate, in: &next.shots[i])
                }
            }
            let replyIDs = next.reviews[index].replies.map(\.id)
            if !replyIDs.contains(item.id) { next.reviews[index].replies.append(item) }
            try await persist(next)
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
    var existing: MediaReview?
}
