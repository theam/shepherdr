import AppKit
import SwiftUI
import Testing
import WebKit
@testable import ShepherdrApp
@testable import ShepherdrCore

private actor QueueClient: HerdrClient {
    let root: URL
    var names: [String]
    var starts = [NewSessionRequest]()
    var prompts = [String]()
    var fails = false
    var pending = false

    init(_ root: URL, names: [String] = []) {
        self.root = root
        self.names = names
    }

    func setFailure() { fails = true }
    func setPending() { pending = true }
    func machines() async throws -> [Machine] { [] }

    func snapshot(for machine: Machine) async throws -> MachineSnapshot {
        if fails { throw MediaProblem("offline") }
        let agents = names.map { name in
            Agent(id: .init(machineID: machine.id, terminalID: "term-\(name)"), name: name,
                  kind: "codex", state: .idle, reportedState: "idle", workspaceID: "ws-\(name)",
                  workspaceName: "Film", tabID: "tab", tabName: name, paneID: "\(name):p1",
                  directory: root.path, project: nil, summary: nil, isLaunchPending: pending)
        }
        return MachineSnapshot(version: "test", protocolVersion: 22, workspaces: [], agents: agents)
    }

    func createSession(_ request: NewSessionRequest, on machine: Machine) async throws -> CreatedSession {
        guard machine.id == Machine.local.id else { throw MediaProblem("not local") }
        starts.append(request)
        names.append(request.name)
        return CreatedSession(workspaceID: "ws-\(request.name)", paneID: "\(request.name):p1", terminalID: "term-\(request.name)")
    }

    func prompt(paneID: String, text: String, on machine: Machine) async throws {
        prompts.append("\(paneID) \(text)")
    }
}

@MainActor
struct MediaSessionTests {
    private let root = URL(fileURLWithPath: "/private/tmp/Orbit", isDirectory: true)

    private func waitForStudio(_ studio: MediaStudio) async throws {
        let limit = ContinuousClock.now.advanced(by: .seconds(8))
        while studio.busy != nil {
            guard ContinuousClock.now < limit else { throw MediaProblem("Studio is still busy.") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func aScriptOnlyFolderCanRequestAStoryboardWithoutSendingAnotherFoldersBrief() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let first = root.appendingPathComponent("first"), second = root.appendingPathComponent("second")
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        try Data("approach".utf8).write(to: second.appendingPathComponent("s01.md"))
        let client = QueueClient(MediaFiles.canonicalRoot(second), names: ["lead"])
        let cluster = ClusterStore(client: client)
        await cluster.refresh()
        let row = try #require(cluster.agents.first)
        let studio = MediaStudio()
        studio.open(first)
        try await waitForStudio(studio)
        #expect(!studio.canSave)
        studio.storyboardBrief = "private draft"
        studio.open(second, from: row)
        try await waitForStudio(studio)
        #expect(studio.storyboardBrief.isEmpty && studio.catalog?.hasFiles == true)
        #expect(studio.catalog?.assets.isEmpty == true)
        studio.requestBoard(importing: true, through: cluster)
        try await waitForStudio(studio)
        let prompt = try #require(await client.prompts.first)
        #expect(prompt.contains("shepherdr-storyboard-import") && !prompt.contains("private draft"))
        #expect(studio.storyboardAuthor == "lead")
        studio.editShot(MediaShot(number: "s01", title: "Director’s version"))
        #expect(studio.canSave && !studio.requestedStoryboard)
    }

    @Test func aFirstBoardFromTheTerminalCanOpenOnReentryWithoutDiscardingEdits() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let studio = MediaStudio()
        studio.open(root)
        try await waitForStudio(studio)
        #expect(!studio.hasNewStoryboard)
        let incoming = MediaProject(shots: [MediaShot(number: "s01", title: "Terminal")])
        _ = try await MediaRepository(root: root).save(incoming, replacing: nil)
        #expect(studio.hasNewStoryboard)
        studio.storyboardBrief = "Preserve my draft"
        #expect(!studio.hasNewStoryboard)
        studio.storyboardBrief = ""
        studio.editShot(MediaShot(number: "s01", title: "Local work"))
        #expect(studio.isDirty && !studio.hasNewStoryboard)
        #expect(studio.shot?.title == "Local work")
    }

    private func join(_ sessions: MediaSessions, _ cluster: ClusterStore, preferred: Agent.ID? = nil,
                      open: Bool = true) async throws -> MediaSessions.Connection? {
        try await sessions.connect(root: root, preferred: preferred, kind: "codex", cluster: cluster,
                                   excluded: { _ in false }, stillOpen: { open })
    }

    @Test func openingAFolderStartsExactlyOneNormalLocalSessionAndReusesIt() async throws {
        let client = QueueClient(root), sessions = MediaSessions()
        let cluster = ClusterStore(client: client)
        await cluster.refresh()
        let result = try await join(sessions, cluster)
        guard case .created(let session) = result else { Issue.record("Expected session creation"); return }
        let row = try #require(cluster.agents.first)
        #expect(row.id.terminalID == session.terminalID)
        #expect(row.agent.paneID == session.paneID)
        let request = try #require(await client.starts.first)
        #expect(request == NewSessionRequest(directory: root.path, name: "orbit", agentKind: "codex"))
        let second = try await join(sessions, cluster)
        guard case .existing(let target) = second else { Issue.record("Expected reuse"); return }
        #expect(target == MediaRecipient(row, root: root))
        #expect(await client.starts.count == 1)
        #expect(await client.prompts.isEmpty)
    }

    @Test func twoMatchingSessionsRequireADeliberateChoiceUnlessAlreadySelected() async throws {
        let client = QueueClient(root, names: ["lead", "editor"])
        let cluster = ClusterStore(client: client), sessions = MediaSessions()
        await cluster.refresh()
        guard case .choose = try await join(sessions, cluster) else { Issue.record("Silently chose a recipient"); return }
        let row = try #require(cluster.agents.first { $0.name == "editor" })
        guard case .existing(let target) = try await join(sessions, cluster, preferred: row.id) else {
            Issue.record("Expected the selected agent"); return
        }
        #expect(target.id == row.id)
        #expect(await client.starts.isEmpty)
        #expect(await client.prompts.isEmpty)
    }

    @Test func pendingAgentStaleQueueAndAbandonedOpeningNeverLaunchDuplicates() async throws {
        let client = QueueClient(root, names: ["lead"]), sessions = MediaSessions()
        await client.setPending()
        let cluster = ClusterStore(client: client)
        await cluster.refresh()
        guard case .launching(let id) = try await join(sessions, cluster) else {
            Issue.record("Expected a pending agent"); return
        }
        #expect(id.terminalID == "term-lead")
        await client.setFailure()
        do { _ = try await join(sessions, cluster); Issue.record("Expected an unavailable queue") }
        catch { #expect(error is MediaProblem) }
        #expect(await client.starts.isEmpty)

        let other = QueueClient(root), fresh = ClusterStore(client: other)
        await fresh.refresh()
        _ = try await join(sessions, fresh, open: false)
        #expect(await other.starts.isEmpty)
    }

    @Test func explicitStoryboardRequestReachesTheSameAgentAndLoadsItsFirstPublication() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let root = MediaFiles.canonicalRoot(dir)
        let client = QueueClient(root, names: ["lead", "editor"]), cluster = ClusterStore(client: client)
        await cluster.refresh()
        let row = try #require(cluster.agents.first { $0.name == "editor" })
        let studio = MediaStudio(), repo = MediaRepository(root: root)
        studio.open(root, from: row)
        let limit = ContinuousClock.now.advanced(by: .seconds(8))
        while studio.busy != nil && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await client.prompts.isEmpty)
        studio.requestBoard(importing: false, brief: "Signal\nReturn", through: cluster)
        while studio.busy != nil && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(5)) }
        #expect(studio.requestedStoryboard && !studio.canSave)
        #expect(try await repo.read() == nil)
        let prompt = try #require(await client.prompts.first)
        #expect(prompt.hasPrefix("editor:p1 ") && prompt.contains("shepherdr-storyboard-new"))
        #expect(prompt.contains("Signal\\nReturn") && prompt.contains("shepherdr.storyboard/1"))
        let project = MediaProject(shots: [MediaShot(number: "s01", title: "Signal")])
        _ = try await repo.save(project, replacing: nil)
        let observation = Task { await studio.monitor() }
        defer { observation.cancel() }
        while studio.project.id != project.id && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(10)) }
        #expect(studio.project == project)
        #expect(!studio.requestedStoryboard && !studio.isDirty && !studio.diskChanged)
        #expect(studio.surface == .storyboard && studio.recipient?.id == row.id)
        studio.requestBoard(importing: true, through: cluster)
        #expect(await client.prompts.count == 1)
    }
}

private func localFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return MediaFiles.canonicalRoot(url)
}

extension MediaSessionTests {
    private func row(in folder: URL, name: String = "lead", machine: String = Machine.local.id, stale: Bool = false,
                     launching: Bool = false, pane: String = "p1", conversation: String? = nil) -> AgentRow {
        let agent = Agent(id: .init(machineID: machine, terminalID: "term-\(name)"), name: name,
                          kind: "codex", state: .idle, reportedState: "idle", workspaceID: "ws",
                          workspaceName: "Film", tabID: name, tabName: name, paneID: pane,
                          directory: folder.path, project: nil, summary: nil,
                          isLaunchPending: launching, conversation: conversation)
        return AgentRow(agent: agent, machineName: machine, isStale: stale)
    }

    @Test func onlyLiveLocalStoryboardSessionsOfferScenesAndPreview() async throws {
        let folder = try localFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let sessions = MediaSessions(), lead = row(in: folder)
        let studio = sessions.editor(at: folder)
        studio.open(folder)
        await studio.waitForJob()
        #expect(!sessions.hasStoryboard(lead))
        let standard: [SessionPanel] = [.browser, .files]
        #expect(sessions.panels(for: nil) == standard)
        #expect(sessions.panels(for: lead) == standard)
        #expect(!studio.hasStoryboard)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        sessions.detected = [folder.path] // an old hint alone cannot enable the editor
        #expect(!sessions.enable(lead, in: studio))
        studio.createEmptyBoard()
        await studio.waitForJob()
        #expect(studio.problem == nil && studio.hasStoryboard)
        let document = try await MediaRepository(root: folder).read()
        #expect(document?.project.shots.isEmpty == true)
        sessions.detected = await sessions.discovery.find(in: [folder.path])
        #expect(sessions.hasStoryboard(lead))
        #expect(sessions.panels(for: lead) == standard + [.scenes, .preview])
        #expect(sessions.studio(for: lead) == nil)
        for other in [row(in: folder, machine: "remote"), row(in: folder, stale: true),
                      row(in: folder, launching: true), row(in: folder, pane: ""),
                      row(in: folder.appendingPathComponent("sibling"))] {
            #expect(!sessions.hasStoryboard(other))
            #expect(sessions.panels(for: other) == standard)
            #expect(!sessions.enable(other, in: studio))
        }
        #expect(sessions.enabled.isEmpty && studio.recipient == nil)
        #expect(sessions.enable(lead, in: studio))
        #expect(sessions.studio(for: lead) === studio)
        #expect(sessions.studio(for: row(in: folder, pane: "changed")) == nil)
        #expect(sessions.studio(for: row(in: folder, conversation: "codex:another")) == nil)
    }

    @Test func twoAgentsCanToggleIndependentlyAndKeepTheSameUnsavedCut() async throws {
        let folder = try localFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let sessions = MediaSessions(), lead = row(in: folder), light = row(in: folder, name: "light", pane: "p2")
        _ = try await MediaRepository(root: folder).save(MediaProject(), replacing: nil)
        sessions.detected = await sessions.discovery.find(in: [folder.path])
        let studio = sessions.editor(at: folder)
        studio.open(folder)
        await studio.waitForJob()
        #expect(sessions.enable(lead, in: studio))
        studio.editShot(MediaShot(number: "s01", title: "Work in progress"))
        sessions.select(light)
        #expect(sessions.studio(for: light) == nil && studio.recipient?.id == lead.id)
        #expect(sessions.editor(at: folder) === studio)
        #expect(sessions.enable(light, in: studio))
        #expect(studio.recipient?.id == light.id)
        #expect(sessions.studio(for: lead) == nil)
        sessions.select(lead)
        #expect(sessions.studio(for: lead) === studio && studio.recipient?.id == lead.id)
        sessions.disable(light.id)
        #expect(sessions.studio(for: lead) === studio)
        sessions.disable(lead.id)
        sessions.trim()
        #expect(sessions.enabled.isEmpty && sessions.hasEdits(for: lead))
        #expect(sessions.editor(at: folder) === studio && studio.shot?.title == "Work in progress")
        #expect(try await MediaRepository(root: folder).read()?.project.shots.isEmpty == true)
        studio.save()
        await studio.waitForJob()
        sessions.trim()
        #expect(sessions.editors.isEmpty)
    }

    @Test func creatingAnEmptyBoardCannotReplaceAnAgentsNewFile() async throws {
        let folder = try localFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let studio = MediaStudio(), repository = MediaRepository(root: folder)
        studio.open(folder)
        await studio.waitForJob()
        let other = MediaProject(shots: [MediaShot(number: "s01", title: "Other writer")])
        _ = try await repository.save(other, replacing: nil)
        studio.createEmptyBoard()
        await studio.waitForJob()
        #expect(studio.problem != nil && studio.diskChanged && !studio.hasStoryboard)
        #expect(try await repository.read()?.project == other)
    }
}

extension MediaSessionTests {
    @Test func aReplacedRootBoardIsDetectedEvenAfterTheEditorWasHidden() async throws {
        let folder = try localFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let board = folder.appendingPathComponent(MediaRepository.path)
        _ = try await MediaRepository(root: folder).save(MediaProject(), replacing: nil)
        let sessions = MediaSessions(), lead = row(in: folder), studio = sessions.editor(at: folder)
        studio.open(folder)
        await studio.waitForJob()
        sessions.detected = await sessions.discovery.find(in: [folder.path])
        #expect(studio.hasStoryboard && !studio.diskChanged)
        #expect(sessions.enable(lead, in: studio))
        try Data("invalid".utf8).write(to: board, options: .atomic)
        studio.checkDisk()
        #expect(studio.diskChanged)
        sessions.detected = await sessions.discovery.find(in: [folder.path])
        sessions.reconcile([lead.id: lead], checked: [folder.path])
        #expect(!sessions.hasStoryboard(lead))
        #expect(sessions.studio(for: lead) == nil)
        #expect(sessions.panels(for: lead) == [.browser, .files])
        #expect(try String(contentsOf: board, encoding: .utf8) == "invalid")
    }

    @Test func invalidatedBoardPreservesAnEditAndNeverRebindsItToAReplacementPane() async throws {
        let folder = try localFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let sessions = MediaSessions(), lead = row(in: folder), studio = sessions.editor(at: folder)
        _ = try await MediaRepository(root: folder).save(MediaProject(), replacing: nil)
        studio.open(folder)
        await studio.waitForJob()
        sessions.detected = await sessions.discovery.find(in: [folder.path])
        #expect(sessions.enable(lead, in: studio))
        studio.editShot(MediaShot(number: "s01", title: "Keep me"))
        try FileManager.default.removeItem(at: folder.appendingPathComponent(MediaRepository.path))
        studio.checkDisk()
        sessions.detected = await sessions.discovery.find(in: [folder.path])
        sessions.reconcile([lead.id: lead], checked: [folder.path])
        #expect(sessions.studio(for: lead) === studio && studio.diskChanged && !studio.canSave)
        #expect(sessions.panels(for: lead).contains(.scenes))
        let replacement = row(in: folder, pane: "p2")
        sessions.reconcile([lead.id: replacement], checked: [folder.path])
        sessions.trim()
        #expect(sessions.enabled.isEmpty && studio.recipient?.pane == "p1")
        #expect(sessions.editors[folder]?.shot?.title == "Keep me")
    }
}

private struct PanelConnection: HerdrTerminalConnection {
    let events: AsyncThrowingStream<TerminalEvent, Error>
    private let continuation: AsyncThrowingStream<TerminalEvent, Error>.Continuation

    init(size: TerminalSize) {
        (events, continuation) = AsyncThrowingStream<TerminalEvent, Error>.makeStream()
        let text = "\u{1B}[32m›\u{1B}[0m Review the opening scene.\r\n\r\n  Orbit · First light\r\n  Flight A.mp4\r\n  Flight B.mp4\r\n\r\n\u{1B}[36m  Ready for feedback.\u{1B}[0m\r\n"
        continuation.yield(.frame(.init(bytes: Data(text.utf8), columns: size.columns, rows: size.rows, isFull: true)))
    }
    func send(_ input: TerminalInput) async throws {}
    func close() { continuation.finish() }
}

private actor PanelTerminalClient: HerdrTerminalClient {
    var connections = [TerminalTarget]()
    func connect(to target: TerminalTarget, mode: TerminalMode, size: TerminalSize) async throws -> any HerdrTerminalConnection {
        connections.append(target)
        return PanelConnection(size: size)
    }
}

extension MediaSessionTests {
    @Test func resourcesStayBesideThePageAndCollapseIndependentlyPerSession() throws {
        _ = NSApplication.shared
        let first = try #require(URL(string: "https://example.test/guide"))
        let second = try #require(URL(string: "https://example.test/notes"))
        var state = SessionStateStore.State()
        state.tabs = [first, second]
        // A session that previously showed the Resources tab has no selected page.
        #expect(SessionWorkspace(restoring: state).browser.selected?.url == second)
        state.selectedTab = 0
        let workspace = SessionWorkspace(restoring: state) { state = $0 }
        let browser = workspace.browser
        let page = try #require(browser.selected)
        let link = try #require(workspace.resourceForAddress(second.absoluteString))
        workspace.collect([link])
        #expect(workspace.panel == nil && browser.selected === page)
        workspace.toggle(.browser)
        #expect(workspace.showsResources && browser.selected === page)
        workspace.openingStoryboard = .scenes
        workspace.toggleResources()
        #expect(workspace.panel == .browser && workspace.openingStoryboard == nil)
        #expect(!workspace.showsResources && browser.selected === page && browser.tabs.count == 2)
        #expect(state.tabs == [first, second] && state.selectedTab == 0 && state.showsResources == false)
        workspace.collect(SessionResources.find(in: "https://github.com/example/orbit/issues/7"))
        #expect(!workspace.showsResources && browser.selected === page)
        let data = try JSONEncoder().encode(state)
        let restored = SessionWorkspace(restoring: try JSONDecoder().decode(SessionStateStore.State.self, from: data))
        #expect(restored.panel == .browser && !restored.showsResources && restored.browser.selected?.url == first)
        #expect(SessionWorkspace().showsResources)
        workspace.show(.files)
        workspace.show(.browser)
        #expect(!workspace.showsResources && browser.selected === page)
        workspace.toggleResources()
        workspace.open(link)
        #expect(browser.selected?.url == second && workspace.showsResources && browser.tabs.count == 2)
        #expect(state.selectedTab == 1 && state.resources.first { $0.key == link.key }?.opens == 1)
        let reopened = SessionWorkspace(restoring: state)
        #expect(reopened.showsResources && reopened.browser.selected?.url == second)
        workspace.remove(link)
        #expect(workspace.showsResources && browser.selected?.url == second)
        workspace.toggle(.browser)
        #expect(workspace.panel == nil && !state.showsBrowser)
    }

    @Test func bookmarkUsesTheAddressWithoutLoadingItOrDuplicatingResources() throws {
        _ = NSApplication.shared
        var state = SessionStateStore.State()
        let current = try #require(URL(string: "https://github.com/example/orbit/pull/12/files"))
        state.tabs = [current]
        state.showsBrowser = true
        let workspace = SessionWorkspace(restoring: state) { state = $0 }
        let page = try #require(workspace.browser.selected)
        let pull = try #require(workspace.resourceForAddress(current.absoluteString))
        #expect(pull.kind == .pullRequest)
        workspace.addResource(pull)
        let duplicate = try #require(workspace.resourceForAddress("https://github.com/example/orbit/issues/12"))
        workspace.addResource(duplicate)
        #expect(workspace.visibleResources.count == 1 && workspace.visibleResources.first?.kind == .pullRequest)
        workspace.open(pull)
        #expect(workspace.browser.selected === page && workspace.browser.tabs.count == 1)
        workspace.toggleResources()
        let pasted = try #require(workspace.resourceForAddress("  https://example.test/notes?a=1#intro  "))
        #expect(pasted.kind == .link && pasted.title == nil)
        workspace.addResource(pasted)
        workspace.addResource(pasted)
        #expect(!workspace.showsResources && workspace.browser.selected === page && workspace.browser.tabs.count == 1)
        #expect(state.resources.count == 2 && state.resources.first?.url.absoluteString == "https://example.test/notes?a=1#intro")
        #expect(SessionWorkspace(restoring: state).visibleResources.count == 2)
        workspace.remove(pasted)
        workspace.collect([pasted.missing()])
        #expect(workspace.visibleResources.count == 1)
        workspace.addResource(pasted)
        #expect(workspace.visibleResources.count == 2 && workspace.resources.count == 2)
        for invalid in ["", "/tmp/file.html", "file:///tmp/file.html", "ftp://example.test", "about:blank",
                        "https://user:pass@example.test", "javascript:alert(1)", "two words"] {
            #expect(workspace.resourceForAddress(invalid) == nil)
        }
    }

    @Test func closingTheLastPageKeepsSessionBrowserAndItsSidebarPreference() throws {
        _ = NSApplication.shared
        var state = SessionStateStore.State()
        let workspace = SessionWorkspace { state = $0 }
        workspace.toggle(.browser)
        let browser = workspace.browser
        #expect(workspace.showsResources && browser.tabs.isEmpty)
        browser.newTab()
        browser.close(try #require(browser.selected))
        #expect(browser.isVisible && workspace.showsResources && browser.tabs.isEmpty)
        workspace.toggleResources()
        browser.newTab()
        browser.close(try #require(browser.selected))
        let restored = SessionWorkspace(restoring: state)
        #expect(restored.panel == .browser && !restored.showsResources && restored.browser.tabs.isEmpty)
        let standalone = SessionBrowser()
        standalone.newTab()
        standalone.close(try #require(standalone.selected))
        #expect(!standalone.isVisible)
    }

    @Test func panelChangesKeepBrowserAndFileTabsAndCancelPendingNavigation() throws {
        _ = NSApplication.shared
        let folder = try localFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("Script.md")
        try Data("# Orbit".utf8).write(to: script)
        let workspace = SessionWorkspace()
        workspace.browser.newTab()
        let tab = try #require(workspace.browser.selected)
        workspace.toggleResources()
        #expect(workspace.panel == .browser && workspace.browser.selected === tab)
        workspace.toggle(.browser)
        #expect(workspace.panel == nil)
        workspace.openingStoryboard = .preview
        workspace.files.open(script)
        let file = try #require(workspace.files.selected)
        #expect(workspace.panel == .files && workspace.openingStoryboard == nil)
        workspace.openingStoryboard = .scenes
        workspace.browser.newTab()
        #expect(workspace.openingStoryboard == nil && workspace.panel == .browser)
        #expect(workspace.browser.tabs.first === tab && workspace.files.selected === file)
        #expect(!workspace.files.isVisible)
    }
}

// Serialize the hosted session, browser and Markdown windows so AppKit can settle
// each layout without another test taking over the main window or its undo state.
extension MarkdownEditorTests {
    @Test func resourceLayoutKeepsTheSameWebViewMountedInBothOrientations() async throws {
        _ = NSApplication.shared
        let workspace = SessionWorkspace()
        workspace.browser.newTab()
        let page = try #require(workspace.browser.selected)
        let web = try #require(page.webView)
        let resources = ResourcesPanel(workspace: workspace, checks: ChecksMonitor())
        let view = NSHostingView(rootView: BrowserPanel(browser: workspace.browser, resources: resources))
        view.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 500),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        defer { window.contentView = nil; workspace.browser.close(page) }

        func layout(_ state: String, _ fits: (CGSize) -> Bool) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(10))
            while true {
                view.layoutSubtreeIfNeeded()
                if web.window === window && fits(web.frame.size) { return }
                // A busy main actor can resume after the deadline with a valid layout.
                guard ContinuousClock.now < deadline else {
                    throw MediaProblem("Browser layout \(state) timed out. Host \(view.frame.size), page \(web.frame.size), mounted \(web.window === window).")
                }
                try await Task.sleep(for: .milliseconds(16))
            }
        }

        try await layout("side by side") { $0.width > 350 && $0.width < 600 && $0.height > 400 }
        let host = try #require(web.superview)
        workspace.toggleResources()
        try await layout("wide page") { $0.width > 700 }
        #expect(web.superview === host && page.isShown)
        workspace.toggleResources()
        window.setContentSize(NSSize(width: 300, height: 500))
        try await layout("stacked") { $0.width > 280 && $0.height > 180 && $0.height < 350 }
        #expect(web.superview === host && page.isShown)
        workspace.toggleResources()
        try await layout("narrow page") { $0.width > 280 && $0.height > 400 }
        #expect(web.superview === host && workspace.browser.selected === page)
    }

    @Test func changingPanelsKeepsTheSameLiveTerminalAndTheSameAgent() async throws {
        _ = NSApplication.shared
        let folder = try localFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let board = MediaProject(shots: [MediaShot(number: "s01", title: "First light")])
        _ = try await MediaRepository(root: folder).save(board, replacing: nil)
        let script = folder.appendingPathComponent("Script.md")
        try Data("# Orbit".utf8).write(to: script)
        let client = QueueClient(folder, names: ["test-panels"])
        let cluster = ClusterStore(client: client)
        cluster.automaticRefresh = false
        await cluster.refresh()
        let domain = "test.Panels.\(UUID().uuidString)"
        let prefs = try #require(UserDefaults(suiteName: domain))
        defer { prefs.removePersistentDomain(forName: domain) }
        let terminal = PanelTerminalClient()
        let model = AppModel(cluster: cluster, order: SessionOrderStore(defaults: prefs), relations: SessionRelationStore(defaults: prefs),
                             sessionStates: SessionStateStore(defaults: prefs), terminalClient: terminal)
        let row = try #require(cluster.agents.first)
        let context = try #require(model.context(for: row.id))
        model.selection = .session(row.id)
        let workspace = model.workspace(for: row.id)
        let holder = model.terminal(for: context, mode: .control)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1030, height: 650),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let view = NSHostingView(rootView: SessionView(context: context, model: model, mode: .control).preferredColorScheme(.dark))
        view.sizingOptions = []
        window.contentView = view
        defer { window.contentView = nil; holder.close() }
        func settle(_ check: () -> Bool) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            repeat {
                view.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(16))
                if check() { return }
            } while ContinuousClock.now < deadline
            throw MediaProblem("The session panel did not settle.")
        }
        try await settle { holder.store.status == .interactive }
        // A resize during initial attachment can restart a connecting store.
        // Measure the live connection from the first interactive frame onward.
        let liveConnections = await terminal.connections
        #expect(!liveConnections.isEmpty && liveConnections.allSatisfy { $0 == context.target })
        workspace.toggle(.files)
        try await settle { workspace.panel == .files }
        model.toggleStoryboardPanel(.preview, for: row.id)
        #expect(model.mediaSessions.activating == nil && workspace.panel == .files)
        model.mediaSessions.detected.insert(folder.path)
        // A slow validation must not move the session back to the storyboard.
        model.toggleStoryboardPanel(.scenes, for: row.id)
        #expect(workspace.openingStoryboard == .scenes)
        workspace.show(.browser)
        try await settle { model.mediaSessions.activating == nil }
        #expect(workspace.panel == .browser && workspace.showsResources && model.slopcoreStudio == nil)
        workspace.browser.newTab()
        // Open Preview directly, without opening Scenes first.
        model.toggleStoryboardPanel(.preview, for: row.id)
        try await settle { workspace.panel == .preview && model.slopcoreStudio?.playback.canInspectCut == true }
        let studio = try #require(model.slopcoreStudio)
        defer { studio.playback.reset() }
        #expect(studio.surface == .finalCut && model.showsStoryboard && !model.canSplit)
        model.toggleStoryboardPanel(.scenes, for: row.id)
        try await settle { workspace.panel == .scenes && studio.surface == .scene }
        model.toggleBrowser()
        try await settle { workspace.panel == .browser }
        #expect(model.slopcoreStudio === studio && model.activeTerminal === holder.store)
        #expect(!model.showsStoryboard && model.canSplit)
        model.openLink(script, from: row.id, external: false)
        try await settle { workspace.panel == .files && workspace.files.selected?.document?.text == "# Orbit" }
        model.toggleStoryboardPanel(.preview, for: row.id)
        try await settle { studio.playback.canInspectCut && workspace.panel == .preview }
        #expect(model.focusedID == row.id && studio.recipient?.id == row.id)
        #expect(workspace.browser.tabs.count == 1 && workspace.files.tabs.count == 1)
        model.toggleStoryboardPanel(.preview, for: row.id)
        try await settle { model.slopcoreStudio == nil && workspace.panel == nil }
        model.toggleSlopcore(row.id)
        try await settle { model.slopcoreStudio === studio && workspace.panel == .scenes }
        model.toggleSlopcore(row.id)
        try await settle { model.slopcoreStudio == nil && workspace.panel == nil }
        #expect(holder.store.status == .interactive && model.activeTerminal === holder.store)
        let connectionsAfterSwitching = await terminal.connections
        #expect(connectionsAfterSwitching == liveConnections)
        #expect(await client.prompts.isEmpty)
    }
}
