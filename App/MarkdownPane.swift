import AppKit
import SwiftUI
import ShepherdrCore
import ShepherdrMarkdown
import UniformTypeIdentifiers

private struct WritingFocus: FocusedValueKey {
    typealias Value = MarkdownDocument
}

extension FocusedValues {
    var writingDocument: MarkdownDocument? {
        get { self[WritingFocus.self] }
        set { self[WritingFocus.self] = newValue }
    }
}

extension AppModel {
    func chooseDocument() {
        let panel = NSOpenPanel()
        panel.title = "Open Markdown or Text"
        panel.directoryURL = selectedID.flatMap(localFolder(of:))
        panel.allowedContentTypes = WritingFile.Format.extensions.compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url, WritingFile.Format(url.path) != nil else { return }
        if mode == .compass, compass.isSetUp { compass.open(url) }
        else {
            mode = .agents
            openHelp(url)
        }
    }
}

extension MarkdownDocument {
    func confirmClose() -> Bool {
        guard isDirty else { return true }
        let needsCopy = changedElsewhere || !editable
        let alert = NSAlert()
        alert.messageText = "Save changes to \(url.lastPathComponent)?"
        alert.informativeText = needsCopy ?
            "The original changed or is read-only. Save your draft to a new file to keep both versions." :
            "Your changes will be lost if you don’t save them."
        alert.addButton(withTitle: needsCopy ? "Save a Copy…" : "Save")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: "Discard Changes").hasDestructiveAction = true
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            let saved = needsCopy ? chooseCopy() : save()
            if !saved, let error {
                let message = NSAlert()
                message.messageText = "Couldn’t save \(url.lastPathComponent)"
                message.informativeText = error
                message.runModal()
            }
            return saved
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }

    @discardableResult
    func chooseCopy() -> Bool {
        let panel = NSSavePanel()
        panel.directoryURL = url.deletingLastPathComponent()
        panel.nameFieldStringValue = "\(url.deletingPathExtension().lastPathComponent) copy.\(url.pathExtension)"
        panel.message = "Choose a new file. The original and its open tab stay as they are."
        guard panel.runModal() == .OK, let location = panel.url else { return false }
        return saveCopy(to: location)
    }

    func requestReload() {
        if isDirty {
            let alert = NSAlert()
            alert.messageText = "Reload \(url.lastPathComponent) from disk?"
            alert.informativeText = "Reloading discards the edits in this tab."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Discard and Reload").hasDestructiveAction = true
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        Task { await reload(discard: true) }
    }
}

/// One document and save policy for formatted writing, plain text and source.
/// File controls stay outside the writing column, including on narrow splits.
struct MarkdownPane: View {
    let tab: BrowserTab
    let document: MarkdownDocument
    let close: () -> Void
    var hide: (() -> Void)?
    let follow: (URL, Bool) -> Void
    @ViewState private var searching = false
    @ViewState private var outlining = false
    @ViewState private var query = ""
    @ViewState private var count = 0
    @ViewState private var match = 0
    @ViewState private var linking = false
    @ViewState private var destination = ""
    @ViewState private var copied = false
    @FocusState private var searchFocused: Bool
    @FocusState private var linkFocused: Bool

    private var canvas: MarkdownCanvas { tab.editor(for: document) }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if let error = document.error {
                warning(error)
            } else if document.changedElsewhere {
                warning("Changed on disk. Your draft is still here.")
            } else if document.isDirty && !document.editable {
                warning("The file is now read-only. Save a copy to keep your draft.")
            }
            if copied {
                HStack {
                    Label("Copy saved. The original is unchanged.", systemImage: "checkmark.circle")
                        .font(.system(size: 12)).foregroundStyle(Theme.phosphor)
                    Spacer(minLength: 0)
                    MediaIcon("xmark", "Dismiss") { copied = false }
                }.padding(.horizontal, 10).padding(.vertical, 4).background(Theme.raised)
            }
            if searching { searchBar }
            if document.file != nil && document.isCode {
                CodeHost(canvas: tab.sourceEditor(for: document), revision: document.revision,
                         editable: document.editable, close: close)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if document.file != nil {
                CanvasHost(canvas: canvas, onRequest: handle)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onChange(of: tab.anchor, initial: true) { navigateToAnchor() }
            } else if document.error == nil {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Button("Open in Default App") { BrowserTab.openOutside(document.url) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.background)
        .focusedSceneValue(\.writingDocument, document)
        .onAppear { tab.shown(true) }
        .onDisappear {
            tab.shown(false)
            document.commands.send(.clearFind)
        }
        .task { await document.watch() }
        .onReceive(NotificationCenter.default.publisher(for: document.commands.name(.results))) { note in
            count = note.userInfo?["count"] as? Int ?? 0
            match = min(match, max(0, count - 1))
        }
        .onChange(of: document.revision) {
            outlining = false
            copied = false
            if searching { find() }
        }
        .onChange(of: document.isDirty) { copied = false }
    }

    private var toolbar: some View {
        HStack(spacing: 3) {
            if document.isMarkdown {
                Picker("Markdown view", selection: Binding(get: { document.source }, set: { source in
                    if searching { endFind() }
                    document.source = source
                })) {
                    Image(systemName: "textformat").help("Formatted editor").tag(false)
                    Image(systemName: "chevron.left.forwardslash.chevron.right").help("Markdown source").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 76)
                .disabled(document.file == nil).accessibilityLabel("Formatted editor or Markdown source")
                .help(document.source ? "Markdown source · Switch to formatted text" : "Formatted text · Switch to Markdown source")
            } else if document.isCode {
                let plain = document.text.utf16.count > CodeCanvas.colourLimit
                Text(plain ? "LARGE FILE" : CodeCanvas.language(for: document.url).uppercased())
                    .font(Theme.mono(10, .medium)).foregroundStyle(Theme.cyan).lineLimit(1)
                    .help(plain ? "Syntax colours paused for large files" : document.url.path)
            } else if let hide {
                MediaIcon("sidebar.right", "Hide panel and keep tabs open", perform: hide)
            } else {
                MediaIcon("chevron.left", "Return to production", tint: Theme.phosphor, perform: close)
                Text(document.url.lastPathComponent).font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle)
                    .help(document.url.path).layoutPriority(-1)
            }
            if document.isMarkdown && document.editable && !document.source {
                formatting
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 2) {
                        basicFormatting
                        MediaIcon("highlighter", "Highlight") { canvas.format(.highlight) }
                        MediaIcon("list.bullet", "Bulleted list") { canvas.format(.bullet) }
                        MediaIcon("link", "Insert link (⌘K)") { showLink() }
                    }.fixedSize()
                    basicFormatting.fixedSize()
                    Color.clear.frame(width: 0, height: 0)
                }.layoutPriority(-2)
            }
            Spacer(minLength: 0)
            if document.isAttachment || document.isPreview || (document.file != nil && !document.editable) {
                Text(document.isAttachment ? "INBOX COPY" : "READ ONLY")
                    .font(Theme.mono(10)).foregroundStyle(Theme.dim).lineLimit(1)
            }
            if document.isMarkdown && document.file != nil {
                MediaIcon("list.bullet.rectangle", "Jump to heading", tint: outlining ? Theme.phosphor : Theme.dim) {
                    outlining.toggle()
                }
                .popover(isPresented: $outlining, arrowEdge: .bottom) { outline }
            }
            MediaIcon("magnifyingglass", "Find in document (⌘F)", tint: searching ? Theme.phosphor : Theme.dim) {
                if document.isCode { tab.sourceEditor(for: document).find() }
                else if searching { endFind() } else { startFind() }
            }.disabled(document.file == nil)
            documentMenu
            if document.editable {
                Button(document.isDirty ? "SAVE" : "SAVED") { document.save() }
                    .buttonStyle(ConsoleButtonStyle(tint: document.isDirty ? Theme.amber : Theme.phosphor, compact: true))
                    .disabled(!document.canSave)
                    .fixedSize()
                    .help("Save \(document.url.lastPathComponent) (⌘S)")
            }
        }
        .padding(.horizontal, 9).frame(height: 39).background(Theme.panel)
        .popover(isPresented: $linking) { linkForm }
    }

    private var outline: some View {
        let headings = canvas.outline
        return VStack(alignment: .leading, spacing: 10) {
            Text("Jump to heading").font(.headline)
            if headings.isEmpty {
                Text("Start a line with # or ## followed by a space to add a heading.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(headings) { heading in
                            Button {
                                outlining = false
                                canvas.jump(toLine: heading.id)
                            } label: {
                                HStack {
                                    Text(heading.title).lineLimit(1).truncationMode(.middle)
                                        .font(.system(size: 13, weight: heading.level == 1 ? .semibold : .regular))
                                        .padding(.leading, CGFloat(heading.level - 1) * 10)
                                    Spacer()
                                    Text("L\(heading.id)").font(Theme.mono(10)).foregroundStyle(.secondary)
                                }
                                .frame(height: 27).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }.frame(height: min(324, CGFloat(headings.count) * 27))
            }
        }.padding(14).frame(width: 290)
    }

    private var basicFormatting: some View {
        HStack(spacing: 2) {
            MediaIcon("bold", "Bold (⌘B)") { canvas.format(.bold) }
            MediaIcon("italic", "Italic (⌘I)") { canvas.format(.italic) }
        }
    }

    private var formatting: some View {
        Menu {
            ForEach(1...3, id: \.self) { level in
                Button("Heading \(level)") { canvas.format(.heading, level: level) }
            }
            Divider()
            Button("Bold") { canvas.format(.bold) }
            Button("Italic") { canvas.format(.italic) }
            Button("Highlight") { canvas.format(.highlight) }
            Button("Strikethrough") { canvas.format(.strike) }
            Button("Inline Code") { canvas.format(.code) }
            Button("Insert Link…") { showLink() }
            Divider()
            Button("Bulleted List") { canvas.format(.bullet) }
            Button("Numbered List") { canvas.format(.number) }
            Button("Block Quote") { canvas.format(.quote) }
            Button("Divider") { canvas.format(.rule) }
        } label: {
            Image(systemName: "textformat").frame(width: 26, height: 26)
        }
        .menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize()
        .help("Format Markdown").accessibilityLabel("Format Markdown")
    }

    private var documentMenu: some View {
        Menu {
            Text((document.url.path as NSString).abbreviatingWithTildeInPath)
            if document.isMarkdown {
                Button(document.source ? "Show Formatted Text" : "Show Markdown Source") {
                    endFind()
                    document.source.toggle()
                }
                .disabled(document.file == nil)
            }
            Divider()
            Button("Reload from Disk…") { document.requestReload() }
            Button("Save a Copy…") { copied = document.chooseCopy() }.disabled(document.file == nil)
            Divider()
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([document.url]) }
            Button("Open in Default App") { BrowserTab.openOutside(document.url) }
        } label: {
            Image(systemName: "ellipsis.circle").frame(width: 26, height: 26)
        }
        .menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize()
        .help(document.url.path).accessibilityLabel("Document options")
    }

    private func warning(_ text: String) -> some View {
        HStack {
            Text(text).font(.system(size: 12)).foregroundStyle(Theme.amber).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if document.isDirty {
                Button("Save Copy…") { copied = document.chooseCopy() }
            }
            Button("Reload…") { document.requestReload() }
        }
        .controlSize(.small)
        .padding(9).background(Theme.amber.opacity(0.08))
    }

    private func handle(_ action: MarkdownCanvas.Request) {
        switch action {
        case .save: document.save()
        case .close: close()
        case .find: startFind()
        case .insertLink: showLink()
        case .follow(let url, let external): follow(url, external)
        }
    }

    private func navigateToAnchor() {
        guard let anchor = tab.anchor else { return }
        Task { @MainActor in
            await Task.yield()
            guard tab.isShown, tab.anchor == anchor else { return }
            canvas.scroll(to: anchor)
            tab.anchor = nil
        }
    }

    private func showLink() {
        destination = ""
        linking = true
    }

    private var linkForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Insert Link").font(.headline)
            TextField("URL or relative path", text: $destination)
                .focused($linkFocused).onSubmit(insertLink)
            HStack {
                Spacer()
                Button("Cancel") { linking = false }.keyboardShortcut(.cancelAction)
                Button("Insert", action: insertLink).keyboardShortcut(.defaultAction)
                    .disabled(WritingFile.link(destination, from: document.url) == nil)
            }
        }.padding(16).frame(width: 310)
            .onAppear { linkFocused = true }
    }

    private func insertLink() {
        let target = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        guard WritingFile.link(target, from: document.url) != nil else { return }
        linking = false
        canvas.format(.link, url: target.replacingOccurrences(of: " ", with: "%20"))
    }

    private var searchBar: some View {
        HStack(spacing: 4) {
            TextField("Find in document", text: $query).focused($searchFocused)
                .textFieldStyle(.plain).onSubmit { step(1) }.onExitCommand { endFind() }
                .onChange(of: query) { match = 0; find() }
            Text(count > 0 ? "\(match + 1)/\(count)" : "0").font(Theme.mono(11)).foregroundStyle(Theme.dim)
            MediaIcon("chevron.up", "Previous match") { step(-1) }.disabled(count == 0)
            MediaIcon("chevron.down", "Next match") { step(1) }.disabled(count == 0)
            MediaIcon("xmark", "Close search") { endFind() }
        }.padding(.horizontal, 12).frame(height: 34).background(Theme.raised)
            .onChange(of: document.text) { if !query.isEmpty { find() } }
    }

    private func startFind() {
        searching = true
        searchFocused = true
        find()
    }

    private func step(_ delta: Int) {
        guard count > 0 else { return }
        match = (match + count + delta) % count
        find()
    }

    private func find() {
        document.commands.send(.find, info: ["query": query, "currentIndex": match])
    }

    private func endFind() {
        document.commands.send(.clearFind)
        searching = false
        canvas.focus()
    }
}

private struct CodeHost: NSViewRepresentable {
    let canvas: CodeCanvas
    let revision: Int
    let editable: Bool
    let close: () -> Void

    func makeNSView(context: Context) -> CodeCanvas { canvas }
    func updateNSView(_ view: CodeCanvas, context: Context) {
        view.onClose = close
        view.refresh()
    }

    static func dismantleNSView(_ view: CodeCanvas, coordinator: ()) { view.onClose = nil }
}

private struct CanvasHost: NSViewRepresentable {
    let canvas: MarkdownCanvas
    let onRequest: (MarkdownCanvas.Request) -> Void

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ container: NSView, context: Context) {
        canvas.onRequest = onRequest
        guard canvas.superview !== container else { return }
        canvas.frame = container.bounds
        canvas.autoresizingMask = [.width, .height]
        container.addSubview(canvas)
    }

    static func dismantleNSView(_ container: NSView, coordinator: ()) {
        for case let canvas as MarkdownCanvas in container.subviews {
            canvas.onRequest = nil
            canvas.removeFromSuperview()
        }
    }
}
