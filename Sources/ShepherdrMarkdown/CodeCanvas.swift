import AppKit
import MarkdownEngineCodeBlocks

/// The engine already ships a local tokenizer. Only token colours cross back to
/// the text view. Source is never loaded in a web view, evaluated or reformatted.
private actor SourceColours {
    static let shared = SourceColours()
    private lazy var bridge = HighlightJSBridge(lightTheme: .githubDark, autoSwitchAppearance: false)

    struct Run: Sendable {
        let range: NSRange
        let colour: NSColor
    }

    func tokens(for source: String, language: String) -> [Run] {
        guard !Task.isCancelled, !source.isEmpty, source.utf16.count <= CodeCanvas.colourLimit,
              let text = bridge.highlight(code: source, language: language), !Task.isCancelled,
              text.string.utf8.elementsEqual(source.utf8) else { return [] }
        var result: [Run] = []
        text.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if let colour = value as? NSColor { result.append(Run(range: range, colour: colour)) }
        }
        return result
    }
}

private final class SourceTextView: NSTextView {
    // NSWindow otherwise shares an undo manager across the prompt and all tabs.
    private let history = UndoManager()
    override var undoManager: UndoManager? { history }

    override func insertNewline(_ sender: Any?) {
        guard isEditable else { return }
        let selection = selectedRange()
        let text = string as NSString
        let start = text.lineRange(for: NSRange(location: selection.location, length: 0)).location
        let prefix = text.substring(with: NSRange(location: start, length: selection.location - start))
        let indent = prefix.prefix { $0 == " " || $0 == "\t" }
        insertText("\n" + indent, replacementRange: selection)
    }
}

/// A gutter for visible lines only. The buffer uses one logical line per row.
private final class LineNumbers: NSRulerView {
    private var starts = [0]

    func update(_ text: String) {
        starts = [0]
        for (index, unit) in text.utf16.enumerated() where unit == 10 { starts.append(index + 1) }
        ruleThickness = max(40, 16 + 8 * CGFloat(String(starts.count).count))
        needsDisplay = true
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let view = clientView as? NSTextView, let layout = view.layoutManager,
              let container = view.textContainer else { return }
        let visible = view.visibleRect.offsetBy(dx: 0, dy: -view.textContainerOrigin.y)
        let glyphs = layout.glyphRange(forBoundingRect: visible, in: container)
        let chars = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        var low = 0, high = starts.count
        while low < high {
            let mid = (low + high) / 2
            if starts[mid] <= chars.location { low = mid + 1 } else { high = mid }
        }
        let style: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: NSColor(calibratedWhite: 0.57, alpha: 1)
        ]
        for number in max(0, low - 1)..<starts.count {
            let offset = starts[number]
            if offset > NSMaxRange(chars) { break }
            let line: NSRect
            if offset < layout.textStorage?.length ?? 0 {
                line = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: offset), effectiveRange: nil)
            } else {
                line = layout.extraLineFragmentRect
            }
            let label = String(number + 1) as NSString
            let size = label.size(withAttributes: style)
            let y = convert(NSPoint(x: 0, y: line.midY + view.textContainerOrigin.y), from: view).y
            label.draw(at: NSPoint(x: ruleThickness - size.width - 8, y: floor(y - size.height / 2)), withAttributes: style)
        }
    }
}

@MainActor
public final class CodeCanvas: NSScrollView, NSTextViewDelegate {
    public let document: MarkdownDocument
    public var onClose: (() -> Void)?
    public let language: String
    public nonisolated static let colourLimit = 160_000
    private let editor = SourceTextView(usingTextLayoutManager: false)
    private var revision = -1
    private var colouring: Task<Void, Never>?
    private var monitor: Any?

    public static func language(for url: URL) -> String {
        switch url.lastPathComponent.lowercased() {
        case "makefile": return "makefile"
        case "dockerfile": return "dockerfile"
        case "gemfile", "podfile", "rakefile": return "ruby"
        case "package.resolved", ".prettierrc", ".eslintrc": return "json"
        default: break
        }
        switch url.pathExtension.lowercased() {
        case "js", "mjs", "cjs", "jsx": return "javascript"
        case "ts", "tsx": return "typescript"
        case "py", "pyi", "gd": return "python"
        case "sh", "zsh", "fish", "env": return "bash"
        case "jsonl", "jsonc": return "json"
        case "yml": return "yaml"
        case "svg", "plist", "vue", "svelte", "xhtml", "htm": return "xml"
        case "h", "hpp", "cc", "metal": return "cpp"
        case "m", "mm": return "objectivec"
        case "cs": return "csharp"
        case "rs": return "rust"
        case "rb": return "ruby"
        case "toml", "cfg", "conf", "xcconfig", "strings", "pbxproj": return "ini"
        case "pl": return "perl"
        case "kt": return "kotlin"
        case "ex", "exs": return "elixir"
        case "vert", "frag": return "glsl"
        case "gradle": return "groovy"
        case "tex": return "latex"
        case "patch": return "diff"
        case "", "srt", "vtt", "csv", "tsv": return "plaintext"
        default: return url.pathExtension.lowercased()
        }
    }

    public init(document: MarkdownDocument) {
        self.document = document
        language = Self.language(for: document.url)
        super.init(frame: .zero)
        drawsBackground = false
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        editor.drawsBackground = false
        editor.isRichText = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.isAutomaticLinkDetectionEnabled = false
        editor.isAutomaticTextCompletionEnabled = false
        editor.isAutomaticDataDetectionEnabled = false
        editor.allowsUndo = true
        editor.usesFindBar = true
        editor.isIncrementalSearchingEnabled = true
        editor.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        editor.textColor = NSColor(calibratedWhite: 0.87, alpha: 1)
        editor.insertionPointColor = .white
        editor.textContainerInset = NSSize(width: 6, height: 12)
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = true
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.containerSize = editor.maxSize
        editor.textContainer?.widthTracksTextView = false
        editor.autoresizingMask = [.width]
        editor.delegate = self
        documentView = editor
        let gutter = LineNumbers(scrollView: self, orientation: .verticalRuler)
        gutter.clientView = editor
        verticalRulerView = gutter
        hasVerticalRuler = true
        rulersVisible = true
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: contentView)
        refresh()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func scrolled() { verticalRulerView?.needsDisplay = true }

    public func refresh() {
        editor.isEditable = document.editable
        guard revision != document.revision else { return }
        let cursor = editor.selectedRange().location
        revision = document.revision
        editor.string = document.text
        editor.undoManager?.removeAllActions()
        editor.setSelectedRange(NSRange(location: min(cursor, document.text.utf16.count), length: 0))
        updateColours(debounce: false)
    }

    public func textDidChange(_ notification: Notification) {
        guard !editor.hasMarkedText() else { return }
        document.edit(editor.string, revision: revision)
        updateColours(debounce: true)
    }

    private func updateColours(debounce: Bool) {
        colouring?.cancel()
        let source = editor.string
        (verticalRulerView as? LineNumbers)?.update(source)
        let range = NSRange(location: 0, length: source.utf16.count)
        guard range.length <= Self.colourLimit, language != "plaintext" else {
            editor.layoutManager?.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
            return
        }
        colouring = Task { [weak self, language] in
            if debounce { try? await Task.sleep(for: .milliseconds(130)) }
            guard !Task.isCancelled else { return }
            let tokens = await SourceColours.shared.tokens(for: source, language: language)
            guard !Task.isCancelled, let self, let layout = editor.layoutManager,
                  editor.string.utf8.elementsEqual(source.utf8) else { return }
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: range)
            for run in tokens {
                layout.addTemporaryAttribute(.foregroundColor, value: run.colour, forCharacterRange: run.range)
            }
        }
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window, event.window === window, window.firstResponder === editor,
                  event.modifierFlags.intersection([.command, .shift, .control, .option]) == .command else { return event }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "f": find()
            case "s": document.save()
            case "w": onClose?()
            default: return event
            }
            return nil
        }
    }

    public func find() {
        window?.makeFirstResponder(editor)
        let action = NSMenuItem()
        action.tag = NSTextFinder.Action.showFindInterface.rawValue
        editor.performTextFinderAction(action)
    }
}
