import AppKit
import ImageIO
import MarkdownEngine
import ShepherdrCore
import SwiftUI

/// The command channel belongs to one editor. A hidden tab must never receive
/// another editor's formatting notifications, even when they show the same file.
@MainActor
public final class MarkdownCommands {
    public enum Action: String {
        case bold, italic, heading, highlight, strike, code, quote, bullet, number, link, rule
        case find, results, clearFind
    }

    private let id = UUID().uuidString

    public init() {}

    public func name(_ action: Action) -> Notification.Name {
        Notification.Name("Shepherdr.Markdown.\(id).\(action.rawValue)")
    }

    public func send(_ action: Action, info: [String: Any]? = nil) {
        NotificationCenter.default.post(name: name(action), object: nil, userInfo: info)
    }

    var bus: MarkdownEditorBus {
        MarkdownEditorBus(applyBoldRequest: name(.bold), applyItalicRequest: name(.italic),
                          applyHeadingRequest: name(.heading), applyHighlightRequest: name(.highlight),
                          applyStrikethroughRequest: name(.strike), applyInlineCodeRequest: name(.code),
                          applyBlockquoteRequest: name(.quote), applyUnorderedListRequest: name(.bullet),
                          applyOrderedListRequest: name(.number), applyLinkRequest: name(.link),
                          applyHorizontalRuleRequest: name(.rule), findClearHighlights: name(.clearFind),
                          findQuery: name(.find), findResults: name(.results))
    }
}

/// The tab owns the canvas. SwiftUI can still dismantle a hosted text view
/// when its window detaches. The engine retains the editor for our single
/// main window and keeps undo and selection separately by document ID.
@MainActor
public final class MarkdownCanvas: NSView {
    public enum Request {
        case save, close, find, insertLink
        case follow(URL, external: Bool)
    }

    public let document: MarkdownDocument
    public var onRequest: ((Request) -> Void)?
    private var monitor: Any?

    public init(document: MarkdownDocument) {
        self.document = document
        super.init(frame: .zero)
        let page = NSHostingView(rootView: MarkdownPage(document: document, images: LocalImages(file: document.url)))
        page.sizingOptions = []
        page.autoresizingMask = [.width, .height]
        page.frame = bounds
        addSubview(page)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.removeObserver(self, name: name, object: nil)
            if window != nil {
                NotificationCenter.default.addObserver(self, selector: #selector(undoFinished(_:)), name: name, object: nil)
            }
        }
        guard window != nil else { return }
        // Only the actual text view owns these commands. In particular ⌘B
        // still opens the browser while focus is in the terminal.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
            guard let self, let window, event.window === window, onRequest != nil else { return event }
            if event.type == .leftMouseDown { return followLink(event) ? nil : event }
            guard let field = window.firstResponder as? NSTextView, field.isDescendant(of: self),
                  event.modifierFlags.intersection([.command, .shift, .control, .option]) == .command,
                  let key = event.charactersIgnoringModifiers?.lowercased() else { return event }
            switch key {
            case "s": onRequest?(.save)
            case "w": onRequest?(.close)
            case "f": onRequest?(.find)
            case "b" where canFormat: format(.bold)
            case "i" where canFormat: format(.italic)
            case "k" where canFormat: onRequest?(.insertLink)
            default: return event
            }
            return nil
        }
    }

    /// AppKit can replay a text-storage undo without sending textDidChange,
    /// especially for an offscreen window. Let the engine publish normally
    /// first. If it didn't, ask the same delegate to re-sync the Markdown.
    @objc private func undoFinished(_ notification: Notification) {
        guard let manager = notification.object as? UndoManager, let field = textView(in: self),
              field.undoManager === manager else { return }
        let version = document.revision
        DispatchQueue.main.async { [weak self, weak field] in
            guard let self, let field, document.revision == version, field.isEditable,
                  !field.hasMarkedText() else { return }
            let display = document.source ? document.text : WikiLinkService.makeDisplayState(from: document.text).display
            if !field.string.utf8.elementsEqual(display.utf8) { field.didChangeText() }
        }
    }

    private var canFormat: Bool { document.editable && !document.source }

    func textView(in view: NSView) -> NSTextView? {
        if let text = view as? NSTextView { return text }
        for child in view.subviews {
            if let text = textView(in: child) { return text }
        }
        return nil
    }

    public func focus() {
        if let text = textView(in: self) { window?.makeFirstResponder(text) }
    }

    public struct Heading: Identifiable {
        public let id: Int
        public let level: Int
        public let title: String
    }

    /// Read only when the outline opens or a link targets a section. Two
    /// choruses may have the same title, so a jump uses a line, not the name.
    public var outline: [Heading] { Self.headings(in: textView(in: self)?.string ?? document.text) }

    static func headings(in source: String) -> [Heading] {
        var result: [Heading] = []
        var fence: Substring?
        var number = 0
        source.enumerateLines { value, _ in
            number += 1
            let line = value.drop(while: { $0 == " " })
            guard value.utf8.count - line.utf8.count < 4, let first = line.first else { return }
            if first == "`" || first == "~" {
                let run = line.prefix(while: { $0 == first })
                if let marker = fence {
                    if run.hasPrefix(marker), line.dropFirst(run.count).allSatisfy(\.isWhitespace) { fence = nil }
                } else if run.count >= 3 { fence = run }
                return
            }
            guard fence == nil, first == "#" else { return }
            let level = line.prefix(while: { $0 == "#" }).count
            let rest = line.dropFirst(level)
            guard level <= 6, rest.first?.isWhitespace == true else { return }
            let title = rest.trimmingCharacters(in: .whitespaces)
            if !title.isEmpty { result.append(Heading(id: number, level: level, title: title)) }
        }
        return result
    }

    public func scroll(to anchor: String) {
        if anchor.isEmpty { jump(toLine: 1); return }
        if anchor.first == "L", let number = Int(anchor.dropFirst()) { jump(toLine: number); return }
        var used: [String: Int] = [:]
        for heading in outline {
            let slug = heading.title.lowercased().filter { $0.isLetter || $0.isNumber || " -_".contains($0) }
                .trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "-")
            let index = used[slug, default: 0]
            used[slug] = index + 1
            if anchor.lowercased() == (index == 0 ? slug : "\(slug)-\(index)") {
                jump(toLine: heading.id)
                return
            }
        }
    }

    public func jump(toLine number: Int) {
        guard let text = textView(in: self), number > 0 else { return }
        let source = text.string as NSString
        var start = 0
        for _ in 1..<number {
            guard start < source.length else { return }
            start = NSMaxRange(source.lineRange(for: NSRange(location: start, length: 0)))
        }
        guard let layout = text.textLayoutManager,
              let location = layout.textContentManager?.location(layout.documentRange.location, offsetBy: start),
              let clip = text.enclosingScrollView?.contentView else { return }
        layout.enumerateTextLayoutFragments(from: location, options: [.ensuresLayout]) { fragment in
            let frame = text.convert(fragment.layoutFragmentFrame.offsetBy(dx: 0, dy: text.textContainerOrigin.y), to: clip)
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: frame.minY - 24))
            return false
        }
    }

    public func format(_ action: MarkdownCommands.Action, level: Int = 1, url: String = "") {
        guard canFormat else { return }
        focus()
        document.commands.send(action, info: ["level": level, "url": url])
    }

    /// The engine treats destinations without a scheme as web hosts. For a
    /// repository document, resolve the destination as written, including
    /// relative paths. Bare web URLs still use their native link attribute.
    func followLink(_ event: NSEvent) -> Bool {
        guard let parent = superview, let window,
              let text = hitTest(parent.convert(event.locationInWindow, from: nil)) as? NSTextView,
              let storage = text.textStorage else { return false }
        let point = text.convert(event.locationInWindow, from: nil)
        let index = text.characterIndexForInsertion(at: point)
        let screen = window.convertPoint(toScreen: event.locationInWindow)
        for offset in [index, index - 1] where offset >= 0 && offset < storage.length {
            var range = NSRange()
            guard let link = storage.attribute(.link, at: offset, longestEffectiveRange: &range,
                                               in: NSRange(location: 0, length: storage.length)) as? URL,
                  text.firstRect(forCharacterRange: NSRange(location: offset, length: 1), actualRange: nil)
                    .insetBy(dx: -1, dy: -1).contains(screen) else { continue }
            let target = Self.destination(in: text.string as NSString, after: range) ?? link.absoluteString
            guard let url = WritingFile.link(target, from: document.url) else { NSSound.beep(); return true }
            onRequest?(.follow(url, external: event.modifierFlags.contains(.command)))
            return true
        }
        return false
    }

    static func destination(in source: NSString, after label: NSRange) -> String? {
        let start = NSMaxRange(label)
        guard start + 2 <= source.length, source.substring(with: NSRange(location: start, length: 2)) == "](" else { return nil }
        let body = start + 2
        var depth = 1
        for end in body..<source.length {
            switch source.character(at: end) {
            case 10, 13: return nil
            case 40: depth += 1
            case 41:
                depth -= 1
                if depth == 0 {
                    let path = source.substring(with: NSRange(location: body, length: end - body))
                    return path.trimmingCharacters(in: CharacterSet(charactersIn: "<> "))
                }
            default: break
            }
        }
        return nil
    }
}

private struct MarkdownPage: View {
    let document: MarkdownDocument
    let images: LocalImages

    var body: some View {
        let version = document.revision
        if document.file != nil {
            NativeTextViewWrapper(
                text: Binding(get: { document.text }, set: { document.edit($0, revision: version) }),
                configuration: configuration,
                fontName: document.source ? "Menlo" : "SF Pro", fontSize: document.source ? 14 : 16,
                documentId: "\(document.id)-\(version)",
                parkingKey: document.editable ? "Shepherdr.main.writing" : nil,
                isEditable: document.editable,
                placeholder: NSAttributedString(string: "Start writing…", attributes: [
                    .foregroundColor: NSColor.secondaryLabelColor, .font: NSFont.systemFont(ofSize: 16)
                ])
            )
            .id(version)
            .frame(maxWidth: 740, maxHeight: .infinity)
            .frame(maxWidth: .infinity)
            .environment(\.colorScheme, .dark)
            .accessibilityLabel(document.url.lastPathComponent)
        }
    }

    private var configuration: MarkdownEditorConfiguration {
        var config = MarkdownEditorConfiguration()
        config.theme = MarkdownEditorTheme(
            bodyText: NSColor(white: 0.91, alpha: 1),
            mutedText: NSColor(white: 0.60, alpha: 1),
            headingMarker: NSColor(srgbRed: 0.45, green: 0.71, blue: 0.58, alpha: 1),
            link: NSColor(srgbRed: 0.37, green: 0.91, blue: 0.70, alpha: 1),
            findMatchHighlight: .systemYellow.withAlphaComponent(0.25),
            findCurrentMatchHighlight: .systemOrange.withAlphaComponent(0.55),
            highlightColor: .systemYellow.withAlphaComponent(0.24)
        )
        config.services = MarkdownEditorServices(images: images.forRevision(document.revision), bus: document.commands.bus)
        config.textInsets = TextInsets(horizontal: 24, vertical: 22)
        config.paragraph = ParagraphStyle(spacingFactor: 0.23, lineHeightExtraSpacing: 4)
        config.headings = HeadingStyle(fontMultipliers: [1.85, 1.45, 1.22, 1.12, 1.06, 1.0])
        config.spellChecking = SpellCheckingPolicy(continuousSpellChecking: false, grammarChecking: false,
                                                   automaticSpellingCorrection: false, automaticQuoteSubstitution: false)
        config.extensions = [HighlightExtension(), StrikethroughExtension()]
        config.rawSourceMode = document.source
        return config
    }
}

/// Keep decoded thumbnails bounded. The engine asks synchronously each time
/// it styles a paragraph, so avoid decoding the same image on each keystroke.
private final class LocalImages: EmbeddedImageProvider, @unchecked Sendable {
    private let file: URL
    private let cache = NSCache<NSString, NSImage>()
    @MainActor private var revision: Int?

    init(file: URL) {
        self.file = file
        cache.totalCostLimit = 12 * 1024 * 1024
    }

    // Two tabs may edit the same path. A new provider also changes the bus
    // that the parked editor uses for formatting and find commands.
    func fingerprint() -> AnyHashable { ObjectIdentifier(self) }

    @MainActor func forRevision(_ version: Int) -> LocalImages {
        if revision != version {
            cache.removeAllObjects()
            revision = version
        }
        return self
    }

    func image(for reference: EmbeddedImageRequest) -> NSImage? {
        let name = reference.name as NSString
        if let image = cache.object(forKey: name) { return image }
        guard let data = WritingFile.imageData(reference.name, beside: file),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let frame = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1400
              ] as CFDictionary) else { return nil }
        let image = NSImage(cgImage: frame, size: .zero)
        cache.setObject(image, forKey: name, cost: frame.bytesPerRow * frame.height)
        return image
    }
}
