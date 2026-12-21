import SwiftUI
import ShepherdrCore
import ShepherdrTerminalUI
import ShepherdrMarkdown

// Use the public State property wrapper explicitly. This also supports SDKs that
// export a same-named macro unavailable to standalone command-line toolchains.
typealias ViewState<Value> = SwiftUI.State<Value>

@main
struct ShepherdrApp: App {
    @ViewState<AppModel> private var model = AppModel()
    @NSApplicationDelegateAdaptor(MediaTerminationGuard.self) private var termination
    @FocusedValue(\.writingDocument) private var writingDocument

    init() {
        ConsoleFonts.registerBundled()
        // One window, never merged into tabs.
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    var body: some Scene {
        Window("Shepherdr", id: "main") {
            MainView(model: model)
                .frame(minWidth: 820, minHeight: 520)
                .onAppear { termination.model = model }
        }
        .defaultSize(width: 1_280, height: 800)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { Task { await model.updates.check(asked: true) } }
            }
            CommandGroup(replacing: .newItem) {
                Button("New Session…") { model.startNewSession() }
                    .keyboardShortcut("n", modifiers: .command)
                    .disabled(model.onlineMachines.isEmpty)
                Button("New Session in Same Folder…") {
                    if model.slopcoreStudio != nil { model.startMediaSession() }
                    else if let id = model.selectedID { model.startNewSession(besides: id) }
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(model.slopcoreStudio != nil ? !model.canStartMediaSession :
                          !(model.selectedID.map(model.canStartNewSession(besides:)) ?? false))
                Divider()
                Button("Open Production Folder…") { model.chooseMediaFolder() }
                    .keyboardShortcut("o")
                Button("Inspect Media…") { model.chooseMediaFolder(inspectOnly: true) }
                Button("Open Markdown or Text…") { model.chooseDocument() }
                    .keyboardShortcut("o", modifiers: [.command, .option])
                if let document = writingDocument {
                    Button("Save \(document.url.lastPathComponent)") { document.save() }
                        .keyboardShortcut("s").disabled(!document.canSave)
                }
                Divider()
                Button("Refresh Sessions") { Task { await model.refreshNow() } }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(model.cluster.isRefreshing)
            }
            CommandGroup(after: .sidebar) {
                Toggle("Gather Sessions by Project", isOn: Binding { model.order.gathersProjects }
                                                               set: { model.order.gathersProjects = $0 })
            }
            CommandMenu("Compass") {
                Button("Compass") { model.mode = .compass }
                    .keyboardShortcut("1", modifiers: [.command, .option])
                Button("Agents") { model.mode = .agents }
                    .keyboardShortcut("2", modifiers: [.command, .option])
                Divider()
                Button("Run Compass Now") {
                    model.mode = .compass
                    model.compass.runNow()
                }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(!model.compass.isSetUp || model.compass.openRun != nil)
                Button("Show Today's Page") {
                    model.mode = .compass
                    model.compass.show(.today)
                }
                .disabled(!model.compass.hasTodaysPage)
                Button("Open Compass Folder") { NSWorkspace.shared.open(model.compass.folder.root) }
                    .disabled(!model.compass.isSetUp)
            }
            if let studio = model.slopcoreStudio {
                CommandMenu("Storyboard") {
                    Button("Refresh Assets") { studio.refresh() }
                        .keyboardShortcut("r", modifiers: [.command, .shift])
                        .disabled(studio.root == nil)
                    Button("Save Storyboard") { studio.save() }
                        .keyboardShortcut(writingDocument == nil ? KeyboardShortcut("s") : nil)
                        .disabled(!studio.canSave)
                    Button("Save Copy of Edits…") { studio.saveCopy() }
                        .disabled(studio.root == nil || studio.busy != nil)
                    if studio.project.settings.playback == .presentation {
                        Button("Export Single HTML…") { studio.exportDraft(presentation: .singleHTML) }
                            .disabled(!studio.canExport)
                        Button("Export Presentation Folder…") { studio.exportDraft(presentation: .folder) }
                            .disabled(!studio.canExport)
                    }
                    Button("Export Continuous MP4…") { studio.exportDraft() }
                        .keyboardShortcut("e", modifiers: [.command, .shift])
                        .disabled(!studio.canExport)
                    Divider()
                    Button("Undo Cut Edit") { studio.undo() }.disabled(!studio.canUndo)
                    Button("Redo Cut Edit") { studio.redo() }.disabled(!studio.canRedo)
                    Button("Scenes") {
                        if let id = model.selectedID { studio.navigate(to: .scenes, in: model.workspace(for: id)) }
                    }.disabled(studio.root == nil)
                    Button("Preview") {
                        if let id = model.selectedID { studio.navigate(to: .preview, in: model.workspace(for: id)) }
                    }.disabled(!studio.hasCut)
                    Button("Show Original") {
                        if let id = model.selectedID { model.workspace(for: id).show(.scenes) }
                        studio.showSource()
                    }
                        .disabled(!studio.canShowOriginal)
                    Button("Review Soundtrack Here…") {
                        if let id = model.selectedID { model.workspace(for: id).show(.scenes) }
                        studio.showSource(soundtrack: true, review: true)
                    }
                        .disabled(!studio.hasMusicHere)
                    Button(studio.playback.pictureOnly ? "Enable Playback Sound" : "Play Pictures Only") {
                        studio.playback.toggleSound()
                    }.disabled(studio.root == nil)
                }
            }
            CommandMenu("Session") {
                // Built once per update: each of these walks the whole queue.
                let rows = model.visibleRows
                let selected = model.selectedID
                if model.canToggleSlopcore, let id = selected {
                    Button(model.slopcoreStudio == nil ? "Open Storyboard" : "Close Storyboard") {
                        model.toggleSlopcore(id)
                    }.keyboardShortcut("3", modifiers: [.command, .option])
                    Divider()
                } else if model.mode == .agents, let id = selected, let row = model.row(for: id),
                          model.mediaSessions.eligible(row), !model.mediaSessions.hasStoryboard(row) {
                    Button("Prepare Storyboard…") { model.prepareStoryboard(for: id) }
                    Divider()
                }
                Button("Overview") {
                    model.mode = .agents
                    model.selection = .overview
                }
                    .keyboardShortcut("0", modifiers: .command)
                Button("Go to Session…") { model.toggleSwitcher() }
                    .keyboardShortcut("t", modifiers: .command)
                Button("Next Session") { model.step(1) }
                    .keyboardShortcut("]", modifiers: .command)
                Button("Previous Session") { model.step(-1) }
                    .keyboardShortcut("[", modifiers: .command)
                Divider()
                Button("Prompt Editor") { model.togglePromptEditor() }
                    .keyboardShortcut("l", modifiers: .command)
                    .disabled(model.activeTerminal == nil)
                Button("Browser") { model.toggleBrowser() }
                    .keyboardShortcut("b", modifiers: .command)
                Button("Files") { if let selected { model.workspace(for: selected).toggle(.files) } }
                    .keyboardShortcut("f", modifiers: [.option, .command])
                    .disabled(selected == nil || model.mode != .agents)
                Button("Show Folder in Finder") { if let id = model.selectedID { model.showFolder(of: id) } }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                    .disabled(selected?.machineID != Machine.local.id)
                Button(model.dictation.isRecording ? "Stop Dictation" : "Dictate Prompt") { model.toggleDictation() }
                    .keyboardShortcut("m", modifiers: [.command, .shift])
                    .disabled(model.focusedID == nil && !model.dictation.isRecording)
                Button(model.activeTerminal?.mode == .observe ? "Unlock Session" : "Lock Session (Read-Only)") { model.toggleLive() }
                    .keyboardShortcut("e", modifiers: .command)
                    .disabled(!model.canToggleLive)
                Button("Send Escape") { model.activeTerminal?.press(.escape) }
                    .keyboardShortcut(.escape, modifiers: .command)
                    .disabled(model.activeTerminal?.status != .interactive)
                Divider()
                Button("Split Right") { model.split(.right) }
                    .keyboardShortcut("d", modifiers: .command)
                    .disabled(!model.canSplit)
                Button("Split Down") { model.split(.down) }
                    .keyboardShortcut("d", modifiers: [.command, .shift])
                    .disabled(!model.canSplit)
                // ⌘W in a split closes it; the menu's Close keeps closing the window.
                Button("Close Split") { if let id = model.selectedID { model.requestCloseSplit(model.focusedPane(in: id)) } }
                    .disabled(model.mode != .agents || model.showsStoryboard || model.selectedID.map { model.focusedPane(in: $0) == $0 } ?? true)
                Divider()
                ForEach(0..<9, id: \.self) { position in
                    Button(Self.sessionTitle(position, in: rows)) { model.open(position: position) }
                        .keyboardShortcut(KeyEquivalent(Character("\(position + 1)")), modifiers: .command)
                        .disabled(!rows.indices.contains(position))
                }
                Divider()
                // Moves are only worked out for a selected session.
                Button("Raise Priority") { model.moveSelection(.up) }
                    .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                    .disabled(selected == nil || !model.canMove(selected, .up))
                Button("Lower Priority") { model.moveSelection(.down) }
                    .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                    .disabled(selected == nil || !model.canMove(selected, .down))
                Button("Move to Top") { model.moveSelection(.first) }
                    .keyboardShortcut(.upArrow, modifiers: [.command, .option, .shift])
                    .disabled(selected == nil || !model.canMove(selected, .first))
                Divider()
                Button("Wait For…") { if let id = selected { model.pickWaits(for: id) } }
                    .disabled(selected.flatMap(model.row(for:)) == nil || model.cluster.agents.count < 2)
                Button("New Group…") { model.promptNewGroup(with: selected) }
            }
            CommandGroup(replacing: .help) {
                Button("Shepherdr Guide") { if let guide = AppModel.guide { model.openHelp(guide) } }
                    .keyboardShortcut("?", modifiers: .command)
                Button("Herdr Documentation") { model.openHelp(AppModel.herdrDocumentation) }
            }
        }

        Settings {
            SettingsView(model: model)
        }
    }

    private static func sessionTitle(_ position: Int, in rows: [AgentRow]) -> String {
        guard rows.indices.contains(position) else { return "Session \(position + 1)" }
        return "\(rows[position].workspace) — \(rows[position].title)"
    }
}
