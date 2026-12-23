import AppKit
import Observation
import ShepherdrCore
import UniformTypeIdentifiers

/// A temporary folder chooser / setup sheet, never a top-level navigation destination.
struct StoryboardOpening: Identifiable {
    let id = UUID()
    let root: URL
    let studio: MediaStudio
    let inspectOnly: Bool
    var target: MediaRecipient?
}

/// One editor per checkout. Sessions sharing that checkout choose their panels independently.
@MainActor @Observable
final class MediaSessions {
    private let batchDefaults: UserDefaults?
    private let support: URL?
    init(batchDefaults: UserDefaults? = nil, support: URL? = nil) {
        self.batchDefaults = batchDefaults
        self.support = support
    }

    /// Each copy of the app keeps its own history, like its other state.
    static var supportFolder: URL {
        // Without an app bundle this is a test run. It must not write among the user's own files.
        guard let id = Bundle.main.bundleIdentifier else {
            return FileManager.default.temporaryDirectory.appendingPathComponent("Shepherdr-Storyboards", isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(id, isDirectory: true).appendingPathComponent("Storyboards", isDirectory: true)
    }
    let discovery = StoryboardDiscovery()
    var detected = Set<String>()
    private(set) var connecting = Set<URL>()
    // Opening a different sheet invalidates any late result of the previous one.
    var preparation: StoryboardOpening?
    var pending = [URL: Agent.ID]()
    private(set) var editors = [URL: MediaStudio]()
    private(set) var enabled = [Agent.ID: MediaRecipient]()
    var activating: Agent.ID?
    private var recent = [URL]()

    func editor(at root: URL) -> MediaStudio {
        recent.removeAll { $0 == root }
        recent.append(root)
        if let studio = editors[root] { return studio }
        let studio = MediaStudio(batchDefaults: batchDefaults, support: support)
        editors[root] = studio
        return studio
    }

    /// The displayed agent and the feedback recipient must agree, including after a
    /// pane restart, a directory change or a switch to an agent sharing this checkout.
    func studio(for row: AgentRow) -> MediaStudio? {
        guard let target = enabled[row.id], MediaRecipient(row, root: target.root) == target,
              let studio = editors[target.root], studio.recipient == target else { return nil }
        return studio
    }

    @discardableResult
    func enable(_ row: AgentRow, in studio: MediaStudio) -> Bool {
        guard hasStoryboard(row), studio.hasStoryboard, let root = studio.root, editors[root] === studio,
              let target = MediaRecipient(row, root: root), studio.busy == nil,
              studio.recipient == target || studio.noteDraft == nil else { return false }
        enabled[row.id] = target
        select(row)
        return studio.recipient == target
    }

    func select(_ row: AgentRow) {
        guard let target = enabled[row.id], let studio = editors[target.root],
              MediaRecipient(row, root: target.root) == target, studio.recipient != target else { return }
        guard studio.noteDraft == nil && studio.busy == nil else { return }
        studio.recipient = target
    }

    func disable(_ id: Agent.ID) {
        guard let target = enabled.removeValue(forKey: id), let studio = editors[target.root],
              studio.recipient == target else { return }
        studio.playback.pause()
    }

    func trim(keepingRecent count: Int = 0) {
        let kept = Set(enabled.values.map(\.root)).union(recent.suffix(count))
        for (root, studio) in editors where !kept.contains(root) && preparation?.root != root &&
            !studio.hasUnsavedWork && !studio.requestedStoryboard && studio.busy == nil && studio.storyboardBrief.isEmpty {
            studio.playback.reset()
            editors[root] = nil
        }
        recent.removeAll { editors[$0] == nil }
    }

    func eligible(_ row: AgentRow) -> Bool {
        row.id.machineID == Machine.local.id && !row.isStale && !row.agent.isLaunchPending &&
            !row.agent.paneID.isEmpty && row.agent.directory?.hasPrefix("/") == true
    }

    func hasStoryboard(_ row: AgentRow) -> Bool {
        eligible(row) && row.agent.directory.map(detected.contains) == true
    }

    func panels(for row: AgentRow?) -> [SessionPanel] {
        // Keep access to unsaved work if the file disappears while editing.
        let available = row.map { hasStoryboard($0) || studio(for: $0) != nil } ?? false
        return SessionPanel.allCases.filter { !$0.isProduction || available }
    }

    /// Detach editors on a fresh snapshot only. A transient disconnect hides the
    /// controls without making a different pane the owner of the cached editor.
    func reconcile(_ rows: [Agent.ID: AgentRow], checked paths: Set<String>) {
        for (id, target) in enabled {
            guard let row = rows[id], MediaRecipient(row, root: target.root) == target else {
                disable(id)
                continue
            }
            guard let directory = row.agent.directory, paths.contains(directory), !detected.contains(directory),
                  let studio = editors[target.root], !studio.hasUnsavedWork, studio.busy == nil else { continue }
            disable(id)
        }
        if activating == nil { trim(keepingRecent: 3) }
    }

    func hasEdits(for row: AgentRow) -> Bool {
        guard let directory = row.agent.directory, !editors.isEmpty else { return false }
        let root = MediaFiles.canonicalRoot(URL(fileURLWithPath: directory, isDirectory: true))
        return editors[root]?.isDirty == true
    }

    enum Connection {
        case existing(MediaRecipient)
        case choose
        case launching(Agent.ID)
        case created(CreatedSession)
    }

    /// Refresh first, then join a unique match or start a single, ordinary Herdr
    /// session. Never send a prompt as a side effect of opening a folder.
    func connect(root: URL, preferred: Agent.ID?, kind: String, cluster: ClusterStore,
                 excluded: (Agent.ID) -> Bool, stillOpen: () -> Bool) async throws -> Connection? {
        guard connecting.insert(root).inserted else { return nil }
        defer { connecting.remove(root) }
        let local = Machine.local.id, start = Date()
        await cluster.refresh(machine: local)
        guard stillOpen() else { return nil }
        guard (cluster.lastSuccess[local] ?? .distantPast) >= start else {
            throw MediaProblem("Can’t check the local queue. Reconnect Herdr before starting an agent.")
        }
        let matches = cluster.agents.filter { row in
            guard row.id.machineID == local, !excluded(row.id), !row.isStale,
                  let directory = row.agent.directory, directory.hasPrefix("/") else { return false }
            return MediaFiles.canonicalRoot(URL(fileURLWithPath: directory, isDirectory: true)) == root
        }
        let eligible = matches.compactMap { MediaRecipient($0, root: root) }
        if let match = eligible.first(where: { $0.id == preferred }) { return .existing(match) }
        if let match = eligible.first, matches.count == 1 { return .existing(match) }
        if matches.count > 1 { return .choose }
        if let waiting = matches.first { return .launching(waiting.id) }
        if let waiting = pending[root] { return .launching(waiting) }

        let base = NewSessionSheet.agentName(from: root.lastPathComponent, kind: kind)
        let names = Set(cluster.agents.filter { $0.id.machineID == local }.map { $0.name.lowercased() })
        var name = base, n = 2
        while names.contains(name.lowercased()) {
            let suffix = "-\(n)"
            name = String(base.prefix(max(1, 32 - suffix.count))) + suffix
            n += 1
        }
        let request = NewSessionRequest(directory: root.path, name: name, agentKind: kind)
        let created = try await cluster.createSession(request, onMachine: local)
        return .created(created)
    }
}

extension AppModel {
    var mediaAgentKind: String { NewSessionSheet.lastAgentKind ?? usualAgentKind }

    var localMediaAgents: [AgentRow] {
        agents.filter { mediaSessions.eligible($0) }
    }

    var localStoryboardPaths: Set<String> { Set(localMediaAgents.compactMap(\.agent.directory)) }

    var slopcoreStudio: MediaStudio? {
        guard mode == .agents, let id = selectedID, let row = row(for: id) else { return nil }
        return mediaSessions.studio(for: row)
    }

    var canToggleSlopcore: Bool {
        guard mode == .agents, let id = selectedID, let row = row(for: id),
              mediaSessions.preparation == nil, mediaSessions.activating == nil else { return false }
        return slopcoreStudio != nil || mediaSessions.hasStoryboard(row)
    }

    func mediaRecipient(for studio: MediaStudio) -> MediaRecipient? {
        guard let target = studio.recipient, let row = row(for: target.id),
              MediaRecipient(row, root: target.root) == target else { return nil }
        if let sheet = mediaSessions.preparation {
            return sheet.studio === studio && sheet.target == target && selectedID == target.id ? target : nil
        }
        return slopcoreStudio === studio && selectedID == target.id ? target : nil
    }

    func watchStoryboards() async {
        while !Task.isCancelled {
            let paths = localStoryboardPaths
            let found = await mediaSessions.discovery.find(in: paths)
            if Task.isCancelled { return }
            if mediaSessions.detected != found { mediaSessions.detected = found }
            if onlineMachines.contains(where: { $0.id == Machine.local.id }) {
                mediaSessions.reconcile(cluster.agentsByID, checked: paths)
            }
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
        }
    }

    func selectStoryboardSession() {
        guard let id = selectedID, let row = row(for: id), let target = mediaSessions.enabled[id] else { return }
        mediaSessions.select(row)
        // A save in the shared checkout may still be verifying its previous recipient.
        guard let studio = mediaSessions.editors[target.root], studio.recipient != target, studio.busy != nil else { return }
        Task { [weak self] in
            await studio.waitForJob()
            guard let self, selectedID == id, mediaSessions.enabled[id] == target,
                  let current = self.row(for: id) else { return }
            mediaSessions.select(current)
        }
    }

    func leaveSlopcore(_ id: Agent.ID) {
        mediaSessions.disable(id)
        let workspace = workspace(for: id)
        if workspace.panel?.isProduction == true { workspace.show(nil) }
        if selectedID == id { terminalFocusRequest += 1 }
    }

    /// The menu shortcut opens Scenes or closes the session’s storyboard, even if parked.
    func toggleSlopcore(_ id: Agent.ID) {
        guard mediaSessions.preparation == nil, mediaSessions.activating == nil else { return }
        if let row = row(for: id), mediaSessions.studio(for: row) != nil { leaveSlopcore(id); return }
        toggleStoryboardPanel(.storyboard, for: id)
    }

    /// The rail opens either destination directly. Recheck the file and the exact
    /// local agent before attaching a new recipient to a cached editor.
    func toggleStoryboardPanel(_ panel: SessionPanel, for id: Agent.ID) {
        guard panel.isProduction, mediaSessions.preparation == nil,
              mediaSessions.activating == nil || mediaSessions.activating == id else { return }
        guard let row = row(for: id), !compass.isCompass(id), mediaSessions.panels(for: row).contains(panel) else { return }
        if selectedID != id || mode != .agents { open(id) }
        let workspace = workspace(for: id)
        if mediaSessions.activating == id {
            workspace.openingStoryboard = workspace.openingStoryboard == panel ? nil : panel
        } else if let studio = slopcoreStudio {
            if workspace.panel == panel { leaveSlopcore(id) }
            else { studio.navigate(to: panel, in: workspace) }
        } else if let folder = localFolder(of: id), let target = MediaRecipient(row, root: folder) {
            activateSlopcore(target, panel: panel)
        }
    }

    private func activateSlopcore(_ target: MediaRecipient, panel: SessionPanel = .storyboard) {
        guard mediaSessions.activating == nil else { return }
        let workspace = workspace(for: target.id)
        workspace.openingStoryboard = panel
        mediaSessions.activating = target.id
        Task { [weak self] in
            guard let self else { return }
            defer {
                workspace.openingStoryboard = nil
                mediaSessions.activating = nil
            }
            let root = target.root
            let valid = await StoryboardDiscovery().find(in: [root.path]).contains(root.path)
            guard workspace.openingStoryboard != nil, mode == .agents, selectedID == target.id, let current = row(for: target.id),
                  MediaRecipient(current, root: root) == target else { return }
            guard valid else {
                if let path = current.agent.directory { mediaSessions.detected.remove(path) }
                sessionNotices[target.id] = "The storyboard is missing or invalid. Check storyboard.json."
                return
            }
            let studio = mediaSessions.editor(at: root)
            if studio.busy != nil { await studio.waitForJob() }
            await studio.follow()
            let reload = !studio.hasStoryboard || (studio.diskChanged && !studio.hasUnsavedWork)
            if reload {
                guard !studio.hasUnsavedWork else {
                    sessionNotices[target.id] = "There are local edits in this folder. Review them before reloading the storyboard."
                    return
                }
                studio.open(root)
                await studio.waitForJob()
            }
            guard let destination = workspace.openingStoryboard, mode == .agents, selectedID == target.id, let row = row(for: target.id),
                  MediaRecipient(row, root: root) == target, let path = row.agent.directory else { return }
            guard studio.hasStoryboard, !reload || studio.problem == nil else {
                sessionNotices[row.id] = studio.problem ?? "No compatible storyboard found."
                return
            }
            mediaSessions.detected.insert(path)
            if !mediaSessions.enable(row, in: studio) {
                sessionNotices[row.id] = "Finish the open review before switching agents."
            } else {
                studio.navigate(to: destination, in: workspace)
            }
        }
    }

    func chooseMediaFolder(inspectOnly: Bool = false) {
        guard mediaSessions.preparation == nil else { return }
        let panel = NSOpenPanel()
        panel.title = inspectOnly ? "Inspect local media" : "Open Production Folder"
        panel.message = inspectOnly ? "Inspect a file or folder without starting an agent." :
            "Choose a production root. Shepherdr reuses a local agent or starts \(mediaAgentKind) in Agents."
        panel.prompt = inspectOnly ? "Inspect" : "Open Production"
        panel.canChooseDirectories = true
        panel.canChooseFiles = inspectOnly
        panel.allowedContentTypes = [.folder, .image, .movie, .audio]
            + WritingFile.Format.extensions.compactMap { UTType(filenameExtension: $0) }
        panel.directoryURL = selectedID.flatMap(localFolder(of:))
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openMedia(url, inspectOnly: inspectOnly)
    }

    func prepareStoryboard(for id: Agent.ID) {
        guard let folder = localFolder(of: id), !compass.isCompass(id) else { return }
        if let row = row(for: id) {
            guard MediaRecipient(row, root: folder) != nil else { return }
            if selectedID != id || mode != .agents { open(id) }
            if mediaSessions.hasStoryboard(row) {
                if slopcoreStudio == nil { toggleSlopcore(id) }
                return
            }
            openMedia(folder, from: row)
        } else { openMedia(folder) }
    }

    /// Folder opening is an explicit action in Agents. It can start an ordinary
    /// session. Merely discovering a storyboard never starts or prompts one.
    func openMedia(_ url: URL, from row: AgentRow? = nil, inspectOnly: Bool = false) {
        guard url.isFileURL, mediaSessions.preparation == nil, mediaSessions.activating == nil else { return }
        let folder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        if !inspectOnly, !folder, slopcoreStudio?.inspectProjectLink(url) == true { return }
        let root = MediaFiles.canonicalRoot(folder ? url : url.deletingLastPathComponent())
        let inspecting = inspectOnly || !folder
        let studio = inspecting ? MediaStudio() : mediaSessions.editor(at: root)
        guard studio.busy == nil else { return }
        studio.checkDisk()
        let opening = StoryboardOpening(root: root, studio: studio, inspectOnly: inspecting)
        mediaSessions.preparation = opening
        if studio.root == nil || studio.hasNewStoryboard || (studio.diskChanged && !studio.hasUnsavedWork) {
            studio.open(url, from: row, inspecting: inspecting)
        }
        // A missing or replaced board must still have a recovery path after the
        // director switched back to the terminal. Don't reconnect or discard first.
        if inspecting || (studio.isDirty && studio.diskChanged) { return }
        let preferred = row?.id ?? selectedID
        Task { [weak self] in
            await studio.waitForJob()
            guard let self, mediaSessions.preparation?.id == opening.id, studio.root == root else { return }
            if let row, let target = MediaRecipient(row, root: root) {
                activateMediaAgent(target)
            } else {
                connectMediaAgent(preferred: preferred, manual: false)
            }
        }
    }

    func closeStoryboardSetup() {
        guard let opening = mediaSessions.preparation else { return }
        if opening.inspectOnly { opening.studio.playback.reset() }
        else { mediaSessions.pending[opening.root] = nil }
        mediaSessions.preparation = nil
    }

    func reloadMedia(_ studio: MediaStudio) {
        guard let root = studio.root else { return }
        let recipient = studio.recipient
        studio.open(root) { [weak studio] in studio?.recipient = recipient }
    }

    func activateMediaAgent(_ target: MediaRecipient) {
        guard let row = row(for: target.id), MediaRecipient(row, root: target.root) == target else { return }
        if let opening = mediaSessions.preparation {
            guard opening.root == target.root, !opening.inspectOnly else { return }
            mediaSessions.pending[target.root] = nil
            if !opening.studio.hasStoryboard {
                if selectedID != target.id || mode != .agents { open(target.id) }
                opening.studio.recipient = target
                mediaSessions.preparation?.target = target
                return
            }
            mediaSessions.preparation = nil
        }
        if selectedID != target.id || mode != .agents { open(target.id) }
        activateSlopcore(target)
    }

    func connectMediaAgent(preferred: Agent.ID? = nil, manual: Bool = true) {
        guard let opening = mediaSessions.preparation, !opening.inspectOnly else { return }
        let root = opening.root, studio = opening.studio
        if manual, let id = mediaSessions.pending[root], context(for: id) == nil {
            mediaSessions.pending[root] = nil
        }
        Task { [weak self] in
            guard let self else { return }
            let wanted = { self.mediaSessions.preparation?.id == opening.id }
            do {
                let result = try await mediaSessions.connect(root: root, preferred: preferred, kind: mediaAgentKind,
                    cluster: cluster, excluded: { self.compass.isCompass($0) }, stillOpen: wanted)
                if case .created(let created) = result, let notice = created.notice {
                    let id = Agent.ID(machineID: Machine.local.id, terminalID: created.terminalID)
                    sessionNotices[id] = notice
                }
                guard wanted() else { return }
                switch result {
                case .existing(let target): activateMediaAgent(target)
                case .choose: studio.message = "Several agents work here. Choose a session."
                case .launching(let id):
                    mediaSessions.pending[root] = id
                    refreshStoryboardSessions()
                case .created(let created): openStoryboardSession(created, root: root)
                case nil: break
                }
            } catch {
                if wanted() { studio.problem = Self.failure(error).message }
            }
        }
    }

    func openStoryboardSession(_ created: CreatedSession, root: URL) {
        let id = Agent.ID(machineID: Machine.local.id, terminalID: created.terminalID)
        mediaSessions.pending[root] = id
        if let notice = created.notice { sessionNotices[id] = notice }
        open(id)
        refreshStoryboardSessions()
    }

    func refreshStoryboardSessions() {
        for (root, id) in mediaSessions.pending {
            guard let row = row(for: id), !compass.isCompass(id), let target = MediaRecipient(row, root: root) else { continue }
            mediaSessions.pending[root] = nil
            if mediaSessions.preparation?.root == root || (mediaSessions.preparation == nil && selectedID == id && mode == .agents) {
                activateMediaAgent(target)
            }
        }
        for studio in mediaSessions.editors.values where studio.isSending {
            studio.deliverPending(through: cluster)
        }
    }
}
