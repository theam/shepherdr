import AppKit
import SwiftUI
import Testing
@testable import ShepherdrApp
@testable import ShepherdrCore
@testable import ShepherdrMarkdown

@MainActor @Suite(.serialized)
struct MarkdownEditorTests {
    private func fixture(_ text: String = "# Intro\n", name: String = "Script.md",
                         run: (URL, URL) async throws -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = MediaFiles.canonicalRoot(directory)
        let url = root.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        try await run(root, url)
    }

    @Test func agentsAndDirectorsCannotSilentlyOverwriteEachOther() async throws {
        try await fixture { root, url in
            let doc = MarkdownDocument(url: url)
            await doc.reload()
            #expect(doc.editable && !doc.isDirty && doc.isMarkdown)
            let first = doc.revision
            try Data("# Agent\n".utf8).write(to: url, options: .atomic)
            await doc.checkForChanges()
            #expect(doc.text == "# Agent\n")
            doc.edit("late callback", revision: first)
            #expect(doc.text == "# Agent\n")
            doc.edit("# Director\n", revision: doc.revision)
            try Data("# New take\n".utf8).write(to: url, options: .atomic)
            #expect(!doc.save())
            #expect(doc.isDirty && doc.changedElsewhere && !doc.canSave)
            await doc.checkForChanges()
            await doc.reload()
            #expect(doc.text == "# Director\n")
            #expect(try String(contentsOf: url, encoding: .utf8) == "# New take\n")
            let copy = root.appendingPathComponent("Recovered.md")
            #expect(doc.saveCopy(to: copy))
            #expect(try String(contentsOf: copy, encoding: .utf8) == "# Director\n")
            await doc.reload(discard: true)
            #expect(doc.text == "# New take\n" && !doc.isDirty && !doc.changedElsewhere)
            doc.edit("# Final\n", revision: doc.revision)
            #expect(doc.save())
            #expect(try String(contentsOf: url, encoding: .utf8) == "# Final\n")
            #expect(!doc.isDirty && !doc.canSave)
        }
    }

    @Test func rewrittenFileWithTheSameBytesKeepsTheDraftAndItsSelection() async throws {
        try await fixture { _, url in
            let doc = MarkdownDocument(url: url)
            await doc.reload()
            let revision = doc.revision
            doc.edit("# Draft\n", revision: revision)
            try Data("# Intro\n".utf8).write(to: url, options: .atomic)
            await doc.checkForChanges()
            #expect(doc.text == "# Draft\n" && doc.canSave && !doc.changedElsewhere)
            try Data("# Agent\n".utf8).write(to: url, options: .atomic)
            await doc.checkForChanges()
            #expect(doc.changedElsewhere && !doc.canSave)
            try Data("# Draft\n".utf8).write(to: url, options: .atomic)
            await doc.checkForChanges()
            #expect(!doc.isDirty && !doc.changedElsewhere && doc.revision == revision)
        }
    }

    @Test func tabSurvivesNavigationProfileChangesEvictionAndAgentExit() async throws {
        _ = NSApplication.shared
        try await fixture { _, url in
            let browser = SessionBrowser()
            browser.restore([url], selected: 0, visible: true)
            let tab = try #require(browser.selected)
            let doc = try #require(tab.document)
            #expect(tab.webView == nil && !tab.holdsPage && doc.file == nil)
            tab.shown(true)
            await doc.reload()
            doc.edit("Director’s version", revision: doc.revision)
            let editor = tab.editor(for: doc)
            #expect(!tab.canUnload && tab.holdsPage)
            browser.open(URL(string: "#verse", relativeTo: url)!.absoluteURL)
            #expect(browser.tabs.count == 1 && tab.anchor == "verse")
            browser.use(.init(id: "test-profile", name: "Test"))
            #expect(tab.editor(for: doc) === editor && tab.webView == nil)
            tab.shown(false)
            tab.unload()
            #expect(doc.isDirty && doc.text == "Director’s version")
            let recovery = SessionBrowser()
            browser.closeAll(keepingDraftsIn: recovery)
            #expect(browser.tabs.isEmpty)
            #expect(recovery.selected === tab && recovery.isVisible)
            #expect(recovery.selected?.document === doc)
            #expect(doc.save())
            tab.unload()
            #expect(!tab.holdsPage && doc.file == nil)
            await doc.reload()
            #expect(doc.text == "Director’s version")
            recovery.close(tab)
            #expect(recovery.tabs.isEmpty)
        }
    }

    @Test func plainScriptAndReadOnlyInspectionStayOutOfTheCut() async throws {
        try await fixture("INT. OFFICE - DAY\n\n# literal\n", name: "One.fountain") { root, url in
            let studio = MediaStudio()
            studio.open(root)
            await studio.waitForJob()
            #expect(studio.catalog?.documents == ["One.fountain"])
            let shot = MediaShot(id: "s01", title: "Daybreak")
            studio.editShot(shot)
            studio.linkReferences([url], to: shot.id)
            let ref = try #require(studio.shot?.assets?.first)
            #expect(ref.playable == nil)
            let previous = studio.project
            studio.openReference(ref)
            #expect(studio.documentRequest == url)
            #expect(studio.project == previous && studio.surface == .storyboard)
            let preview = MarkdownDocument(url: url, preview: true)
            await preview.reload()
            #expect(preview.source && !preview.editable)
            preview.edit("changed", revision: preview.revision)
            #expect(preview.text.contains("INT.") && !preview.isDirty)
            studio.documentRequest = nil
            #expect(studio.inspectProjectLink(url))
            #expect(studio.documentRequest == url && studio.playback.player == nil)
            #expect(!studio.inspectProjectLink(root.deletingLastPathComponent().appendingPathComponent("outside.md")))
        }
    }

    @Test func localDocumentLinksKeepTheirDestination() {
        let label = NSRange(location: 1, length: 5)
        #expect(MarkdownCanvas.destination(in: "[Verse](../song%20(2).md#intro)", after: label) == "../song%20(2).md#intro")
        #expect(MarkdownCanvas.destination(in: "[Verse](#chorus)", after: label) == "#chorus")
        #expect(MarkdownCanvas.destination(in: "[Verse](missing", after: label) == nil)
        #expect(LocalPage(URL(fileURLWithPath: "/notes.MkDn")) == .document)
        #expect(LocalPage(URL(fileURLWithPath: "/lyrics.lrc")) == .document)
        #expect(LocalPage(URL(fileURLWithPath: "/notes.txt")) == .document)
        #expect(LocalPage(URL(string: "https://example.org/notes.md")!) == nil)
        #expect(LocalPage(URL(fileURLWithPath: "/deck.html")) == .html)
        #expect(LocalPage(URL(fileURLWithPath: "/raw.swift")) == nil)
    }

    @Test func headingNavigationSkipsCodeAndDistinguishesRepeatedChoruses() async throws {
        _ = NSApplication.shared
        let script = "# 🎬 Song\n\n## Chorus\n    # Indented\n~~~\n# Example\n~~~\n" +
            String(repeating: "A line of lyrics\n", count: 60) + "## Chorus\nAnother line\n"
        let headings = MarkdownCanvas.headings(in: script)
        #expect(headings.map(\.title) == ["🎬 Song", "Chorus", "Chorus"])
        #expect(headings.map(\.id) == [1, 3, 68])
        try await fixture(script) { _, url in
            let browser = SessionBrowser()
            browser.open(url)
            let tab = try #require(browser.selected)
            let doc = try #require(tab.document)
            let canvas = tab.editor(for: doc)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 550, height: 330),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = NSHostingView(rootView: BrowserPanel(browser: browser))
            defer { window.contentView = nil }
            try await eventually { canvas.textView(in: canvas)?.string == script }
            let clip = try #require(canvas.textView(in: canvas)?.enclosingScrollView?.contentView)
            canvas.scroll(to: "chorus-1")
            try await eventually { clip.bounds.minY > 700 }
            canvas.jump(toLine: 3)
            try await eventually { clip.bounds.minY < 200 }
            #expect(!doc.isDirty && doc.text == script)
        }
    }

    private func eventually(at location: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async throws {
        let end = ContinuousClock.now.advanced(by: .seconds(4))
        while !condition() && ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(16)) }
        try #require(condition(), sourceLocation: location)
    }

    @Test func nativePlainTextAndReadOnlyInspectionRespectLiteralLyrics() async throws {
        _ = NSApplication.shared
        let lyrics = "[00:05.30] Vuelve **aquí**\n[00:08.02] 🎶\n# literal\n"
        try await fixture(lyrics, name: "Chorus.lrc") { _, url in
            let browser = SessionBrowser()
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 310),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            let view = NSHostingView(rootView: BrowserPanel(browser: browser).preferredColorScheme(.dark))
            window.contentView = view
            defer { window.contentView = nil }
            for preview in [true, false] {
                let tab = BrowserTab(url: url, browser: browser, preview: preview)
                browser.add(tab)
                let doc = try #require(tab.document)
                let canvas = tab.editor(for: doc)
                try await eventually { canvas.textView(in: canvas)?.string == lyrics }
                let text = try #require(canvas.textView(in: canvas))
                #expect(text.isEditable == !preview)
                #expect(doc.source && !doc.isMarkdown && !doc.isDirty)
                let range = (lyrics as NSString).range(of: "aquí")
                text.setSelectedRange(range)
                canvas.format(.bold)
                #expect(text.string == lyrics)
                doc.commands.send(.find, info: ["query": "AQUI", "currentIndex": 0])
                #expect(text.textStorage?.attribute(.backgroundColor, at: range.location, effectiveRange: nil) != nil)
                doc.commands.send(.clearFind)
                #expect(text.textStorage?.attribute(.backgroundColor, at: range.location, effectiveRange: nil) == nil)
                if !preview {
                    text.insertText("a casa", replacementRange: range)
                    try await eventually { doc.canSave }
                    #expect(doc.save())
                    #expect(try String(contentsOf: url, encoding: .utf8) == lyrics.replacingOccurrences(of: "aquí", with: "a casa"))
                }
                browser.close(tab)
                try await eventually { canvas.window == nil }
            }
        }
    }

    @Test func realEditorStylesAndEditsMarkdownWithIsolatedUndo() async throws {
        _ = NSApplication.shared
        let source = """
        # After the storm

        ## Scene 01 · Daybreak
        A distant **signal** crosses the water. A single *voice* answers.

        > Leave a breath before the last line.

        - [x] Record the opening
        - [ ] Rehearse the chorus

        ## Chorus
        All the lights are coming home
        One at a time, across the blue.

        [Production notes](notes.md)

        """
        try await fixture(source) { root, url in
            let browser = SessionBrowser()
            browser.open(url)
            let tab = try #require(browser.selected)
            let doc = try #require(tab.document)
            await doc.reload()
            let canvas = tab.editor(for: doc)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 600),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            let view = NSHostingView(rootView: BrowserPanel(browser: browser).preferredColorScheme(.dark))
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = view
            defer { window.contentView = nil }
            window.displayIfNeeded()
            view.layoutSubtreeIfNeeded()
            try await eventually { canvas.textView(in: canvas)?.string == source }
            let text = try #require(canvas.textView(in: canvas))
            let storage = try #require(text.textStorage)
            try await eventually { storage.attribute(.font, at: 4, effectiveRange: nil) as? NSFont != nil }
            let heading = try #require(storage.attribute(.font, at: 4, effectiveRange: nil) as? NSFont)
            let voice = (source as NSString).range(of: "water")
            let body = try #require(storage.attribute(.font, at: voice.location, effectiveRange: nil) as? NSFont)
            #expect(text.textLayoutManager != nil && heading.pointSize > body.pointSize)
            #expect(text.isEditable && tab.webView == nil)
            try await snapshot(view, name: "markdown-wide")
            window.setContentSize(NSSize(width: 324, height: 650))
            view.layoutSubtreeIfNeeded()
            try await snapshot(view, name: "markdown-narrow")
            let second = root.appendingPathComponent("notes.md")
            try Data("Another file".utf8).write(to: second)
            text.setSelectedRange(voice)
            canvas.format(.bold)
            #expect(text.string.contains("**water**"))
            try await eventually { doc.text.contains("**water**") && doc.canSave }
            #expect(try String(contentsOf: second, encoding: .utf8) == "Another file")
            #expect(doc.save())
            #expect(try String(contentsOf: url, encoding: .utf8) == source.replacingOccurrences(of: "water", with: "**water**"))
            let undo = try #require(text.undoManager)
            try #require(undo.canUndo)
            undo.undo()
            #expect(text.string == source)
            try await eventually { doc.text == source && doc.isDirty }
            try #require(undo.canRedo)
            undo.redo()
            try await eventually { doc.text.contains("**water**") && !doc.isDirty }
            undo.undo()
            try await eventually { doc.text == source && doc.isDirty }
            #expect(doc.save())
            #expect(try String(contentsOf: url, encoding: .utf8) == source)
            #expect(tab.editor(for: doc) === canvas)
            text.setSelectedRange(voice)
            let index = (source as NSString).range(of: "Production").location + 3
            text.scrollRangeToVisible(NSRange(location: index, length: 1))
            try await eventually { storage.attribute(.link, at: index, effectiveRange: nil) as? URL != nil }
            let rect = text.firstRect(forCharacterRange: NSRange(location: index, length: 1), actualRange: nil)
            let point = window.convertPoint(fromScreen: NSPoint(x: rect.midX, y: rect.midY))
            let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                                                      timestamp: 0, windowNumber: window.windowNumber,
                                                      context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            #expect(canvas.followLink(click))
            #expect(browser.selected?.document?.url == second)
            let otherTab = try #require(browser.selected)
            let otherDoc = try #require(otherTab.document)
            let otherCanvas = otherTab.editor(for: otherDoc)
            try await eventually { canvas.window == nil && otherCanvas.textView(in: otherCanvas)?.string == "Another file" }
            let secondText = try #require(otherCanvas.textView(in: otherCanvas))
            secondText.setSelectedRange(NSRange(location: 0, length: 7))
            otherCanvas.format(.italic)
            try await eventually { otherDoc.canSave && otherDoc.text.contains("*Another*") }
            #expect(!doc.isDirty && doc.text == source)
            browser.open(url)
            try await eventually { canvas.window != nil }
            let current = try #require(canvas.textView(in: canvas))
            #expect(current === text)
            #expect(current.selectedRange() == voice)
            #expect(current.undoManager === undo)
            #expect(current.string == source)
            browser.open(second)
            try await eventually { otherCanvas.window != nil && canvas.window == nil }
            #expect(otherCanvas.textView(in: otherCanvas) === secondText)
            #expect(otherDoc.canSave)
            browser.open(url)
            try await eventually { canvas.window != nil && otherCanvas.window == nil }
            #expect(canvas.textView(in: canvas) === current)
            #expect(current.undoManager === undo)
            #expect(current.string == source && !doc.isDirty)
            #expect(otherDoc.canSave && otherDoc.text.contains("*Another*"))
            let currentStorage = try #require(current.textStorage)
            doc.source = true
            try await eventually { currentStorage.attribute(.link, at: index, effectiveRange: nil) == nil }
            #expect(current.string == source && !doc.isDirty)
            current.insertText(" · 2", replacementRange: NSRange(location: NSMaxRange(voice), length: 0))
            try await eventually { doc.text.contains("water · 2") && doc.canSave }
            doc.source = false
            try await eventually { currentStorage.attribute(.font, at: 4, effectiveRange: nil) as? NSFont == heading }
            #expect(doc.save())
            #expect(try String(contentsOf: url, encoding: .utf8) == source.replacingOccurrences(of: "water", with: "water · 2"))
        }
    }

    /// Opt in locally to inspect the actual TextKit layout without opening a
    /// production checkout, launching a second app or contacting a live agent.
    private func snapshot(_ view: NSView, name: String) async throws {
        guard let directory = ProcessInfo.processInfo.environment["SHEPHERDR_MARKDOWN_SNAPSHOTS"] else { return }
        try await Task.sleep(for: .milliseconds(120))
        view.layoutSubtreeIfNeeded()
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: directory).appendingPathComponent("\(name).png"))
    }
}

extension MarkdownEditorTests {
    @Test func sessionPanelsRouteAndRestoreWebAndFilesSeparately() async throws {
        try await fixture { root, script in
            var old = SessionStateStore.State()
            let web = root.appendingPathComponent("index.html")
            let code = root.appendingPathComponent("helper.py")
            try Data("<p>Test</p>".utf8).write(to: web)
            try Data("print(1)".utf8).write(to: code)
            old.tabs = [web, script]
            old.selectedTab = 1
            old.showsBrowser = true
            var snapshot = SessionStateStore.State()
            let session = SessionWorkspace(restoring: old) { snapshot = $0 }
            #expect(session.panel == .files && session.files.selected?.document?.url == script)
            #expect(session.browser.tabs.count == 1 && session.browser.selected?.url == web)
            session.show(.storyboard)
            session.browser.selected?.load(code)
            #expect(session.panel == .files && session.files.selected?.document?.isCode == true)
            #expect(session.browser.selected?.url == web)
            let tab = try #require(session.files.selected)
            let doc = try #require(tab.document)
            await doc.reload()
            doc.edit("print(2)", revision: doc.revision)
            session.show(.storyboard)
            session.browser.open(web)
            #expect(session.panel == .browser && session.browser.tabs.count == 1)
            session.toggle(.files)
            #expect(session.files.selected === tab && doc.isDirty)
            session.files.open(web)
            #expect(session.files.selected?.document?.isCode == true && session.files.selected?.webView == nil)
            session.browser.open(script)
            #expect(session.files.tabs.count == 3 && session.files.selected?.document?.url == script)
            let restored = SessionWorkspace(restoring: snapshot)
            #expect(restored.panel == .files && restored.files.tabs.count == 3 && restored.browser.tabs.count == 1)
            #expect(restored.browser.selected?.url == web && restored.files.selected?.document?.url == script)
            #expect(restored.files.tabs[1].document?.text == "")
            session.browser.open(root.appendingPathComponent("image.png"))
            #expect(session.files.selected?.localFile?.lastPathComponent == "image.png")
            #expect(session.files.selected?.webView == nil && session.files.selected?.document == nil)
            session.browser.open(root.appendingPathComponent("test.mov"))
            #expect(session.files.selected?.localFile?.lastPathComponent == "test.mov")
            session.files.closeAll(keepingDraftsIn: restored.files)
            #expect(restored.files.selected === tab && restored.files.selected?.document?.text == "print(2)")
            #expect(try String(contentsOf: code, encoding: .utf8) == "print(1)")
        }
    }

    @Test func fileTreeOnlyTraversesExpandedRealFoldersAndRevealsNestedTerminalSelection() async throws {
        try await fixture { root, script in
            let manager = FileManager.default
            let src = root.appendingPathComponent("src", isDirectory: true)
            let directory = src.appendingPathComponent("tools", isDirectory: true)
            let file = directory.appendingPathComponent("render.py")
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data("# render".utf8).write(to: file)
            try manager.createDirectory(at: root.appendingPathComponent(".git"), withIntermediateDirectories: true)
            try manager.createSymbolicLink(at: root.appendingPathComponent("loop"), withDestinationURL: root)
            try manager.createSymbolicLink(at: root.appendingPathComponent("linked.md"), withDestinationURL: script)
            let collapsed = try SessionFileTree.read(.init(root: root, expanded: [], reload: 0))
            #expect(collapsed.entries.map(\.url.lastPathComponent) == ["src", "Script.md"])
            let expanded = SessionFileTree.parents(of: file, in: root)
            #expect(expanded == [src, directory])
            let tree = try SessionFileTree.read(.init(root: root, expanded: expanded, reload: 0))
            #expect(tree.entries.map(\.url.lastPathComponent) == ["src", "tools", "render.py", "Script.md"])
            #expect(tree.entries.map(\.depth) == [0, 1, 2, 0])
            #expect(SessionFileTree.parents(of: script, in: directory).isEmpty)
        }
    }

    @Test func nativeCodeEditorColoursSwiftWithoutChangingBytesAndKeepsUndoAndConflictsLocal() async throws {
        _ = NSApplication.shared
        let source = "let planet = \"🌒\"\n    // Start here\n"
        try await fixture(source, name: "Scene.swift") { _, url in
            let session = SessionWorkspace()
            session.browser.open(url)
            let tab = try #require(session.files.selected)
            let document = try #require(tab.document)
            await document.reload()
            #expect(document.isCode && document.editable && !document.isMarkdown)
            let canvas = tab.sourceEditor(for: document)
            let field = try #require(canvas.documentView as? NSTextView)
            let layout = try #require(field.layoutManager)
            #expect(field.string == source && !document.isDirty)
            #expect(canvas.language == "swift" && canvas.hasVerticalRuler)
            let limit = ContinuousClock.now.advanced(by: .seconds(5))
            while layout.temporaryAttribute(.foregroundColor, atCharacterIndex: 0, effectiveRange: nil) == nil,
                  ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(20)) }
            let keyword = try #require(layout.temporaryAttribute(.foregroundColor, atCharacterIndex: 0, effectiveRange: nil) as? NSColor)
            let literal = try #require(layout.temporaryAttribute(.foregroundColor, atCharacterIndex: 13, effectiveRange: nil) as? NSColor)
            #expect(keyword != literal)
            let end = (source as NSString).length
            field.insertText("print(planet)", replacementRange: NSRange(location: end, length: 0))
            #expect(document.canSave && field.string.hasSuffix("print(planet)"))
            session.show(.storyboard)
            session.show(.files)
            #expect(tab.sourceEditor(for: document) === canvas)
            field.undoManager?.undo()
            #expect(document.text == source && !document.isDirty)
            field.undoManager?.redo()
            #expect(document.save())
            #expect(try String(contentsOf: url, encoding: .utf8) == source + "print(planet)")
            field.insertText("\n", replacementRange: NSRange(location: (field.string as NSString).length, length: 0))
            try Data("// agent version".utf8).write(to: url, options: .atomic)
            #expect(!document.save() && document.changedElsewhere && document.isDirty)
            #expect(try String(contentsOf: url, encoding: .utf8) == "// agent version")
        }
    }
}
