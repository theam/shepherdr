import AppKit
import SwiftUI
import WebKit
import ShepherdrCore
import ShepherdrMarkdown

/// A session's own browser. Its tabs stay open, scrolled and signed in while you move between
/// sessions. Links clicked in the terminal open here; ⌘-click opens the default browser instead,
/// as Slack's links always do. Its pages use one browser profile's cookies and sign-ins.
@MainActor @Observable
final class SessionBrowser {
    enum Kind { case standalone, session, files }
    private let kind: Kind
    private(set) var tabs: [BrowserTab] = []
    var selectedID: BrowserTab.ID? { didSet { if selectedID != oldValue { changed() } } }
    var isVisible = false { didSet { if isVisible != oldValue { changed() } } }
    var isFileShelf: Bool { kind == .files }
    /// Only explicit opens choose a session panel. Background navigation, sign-ins
    /// and page title changes must never steal the editor or the review surface.
    @ObservationIgnored var route: ((URL?) -> Bool)?
    @ObservationIgnored weak var links: SessionBrowser?
    /// The profile its pages use.
    private(set) var profile: BrowserProfile
    /// What its pages start from: the profile's data store and settings.
    @ObservationIgnored private(set) var configuration: WKWebViewConfiguration
    /// Says that the tabs moved to another profile, until you dismiss it.
    var profileNotice: String?
    /// Called whenever the tabs, their pages, the selection or the visibility change, to save them.
    @ObservationIgnored var onChange: (() -> Void)?

    init(profile: BrowserProfile = .standard, kind: Kind = .standalone) {
        self.kind = kind
        self.profile = profile
        configuration = BrowserStores.configuration(for: profile)
    }

    /// Moves every tab to another profile, as when you choose one for the session or its machine's
    /// changes, and says so. Each page loads again with that profile's sign-ins: the one on screen
    /// now, the others when shown. A tab never changes profile any other way: one that let go of
    /// its page loads it again in the profile it had.
    func use(_ profile: BrowserProfile) {
        guard profile.id != self.profile.id else {
            // Renamed, perhaps.
            if profile != self.profile { self.profile = profile }
            return
        }
        let previous = self.profile
        self.profile = profile
        configuration = BrowserStores.configuration(for: profile)
        guard !tabs.isEmpty else { return }
        tabs.forEach { $0.move(to: configuration) }
        guard tabs.contains(where: { $0.webView != nil }) else { return }
        profileNotice = "Moved from the \(previous.name) profile to \(profile.name): pages load again with its sign-ins."
    }

    var selected: BrowserTab? { tabs.first { $0.id == selectedID } ?? tabs.last }

    /// Shows a link, reusing a tab already on that page. Links that belong to a Mac app, such as
    /// Slack's, go to macOS instead.
    func open(_ url: URL) {
        if ExternalLinks.contains(url) {
            BrowserTab.openOutside(url)
            return
        }
        if route?(url) == true { return }
        isVisible = true
        let file = WritingFile.location(url)
        if let tab = tabs.first(where: { $0.url == url || (file != nil && $0.document?.url == file) }) {
            selectedID = tab.id
            tab.anchor = url.fragment(percentEncoded: false)
        } else {
            add(BrowserTab(url: url, browser: self))
        }
    }

    /// Opens several links at once, each in its own tab unless one already shows it, and shows the
    /// first. The others load when you look at them.
    func open(all urls: [URL]) {
        guard let first = urls.first else { return }
        if route != nil, urls.contains(where: Self.belongsInFiles) {
            for url in urls.reversed() { open(url) }
            return
        }
        if route?(first) == true { return }
        for url in urls where !tabs.contains(where: { $0.url == url }) {
            tabs.append(BrowserTab(url: url, browser: self, loadsNow: false))
        }
        isVisible = true
        selectedID = tabs.first { $0.url == first }?.id
        changed()
    }

    func newTab() {
        guard !isFileShelf, route?(nil) != true else { return }
        isVisible = true
        add(BrowserTab(url: nil, browser: self))
    }

    func add(_ tab: BrowserTab) {
        tabs.append(tab)
        selectedID = tab.id
        changed()
    }

    /// Moves a tab, such as Compass's page to the front.
    func move(_ tab: BrowserTab, to index: Int) {
        guard let from = tabs.firstIndex(where: { $0 === tab }) else { return }
        tabs.remove(at: from)
        tabs.insert(tab, at: min(max(0, index), tabs.count))
        changed()
    }

    /// Brings back the tabs saved when Shepherdr quit. Each page loads the first time it is shown.
    func restore(_ urls: [URL], selected: Int?, visible: Bool) {
        guard tabs.isEmpty else { return }
        tabs = urls.map { BrowserTab(url: $0, browser: self, loadsNow: false) }
        let selection = selected.flatMap { tabs.indices.contains($0) ? tabs[$0].id : nil }
        selectedID = selection ?? tabs.last?.id
        isVisible = visible && (!tabs.isEmpty || kind == .session)
    }

    func close(_ tab: BrowserTab) {
        guard tab.document?.confirmClose() != false,
              let index = tabs.firstIndex(where: { $0 === tab }) else { return }
        tab.tearDown()
        tabs.remove(at: index)
        if selectedID == tab.id { selectedID = tabs.indices.contains(index) ? tabs[index].id : tabs.last?.id }
        if tabs.isEmpty && kind == .standalone { isVisible = false }
        changed()
    }

    /// An agent can disappear while a document is being edited. Transfer the
    /// actual unsaved tabs to Overview, without moving any web page or cookies.
    func closeAll(keepingDraftsIn destination: SessionBrowser) {
        for tab in tabs where tab.document?.isDirty == true {
            tab.rehome(in: destination)
            destination.add(tab)
            destination.isVisible = true
        }
        tabs.removeAll { $0.document?.isDirty == true }
        tabs.forEach { $0.tearDown() }
        tabs = []
        isVisible = false
        changed()
    }

    static func belongsInFiles(_ url: URL) -> Bool {
        url.isFileURL && ["", "localhost"].contains(url.host()?.lowercased() ?? "") &&
            !url.path.contains("\0") && !url.path(percentEncoded: true).lowercased().contains("%2f") &&
            LocalPage(url) != .html && (WritingFile.Format(url.path) != nil || MediaKind.detect(url.path) != nil)
    }

    func follow(_ url: URL, external: Bool) {
        if url.isFileURL, LocalPage(url) == nil && !(links != nil && Self.belongsInFiles(url)) {
            // A Markdown link can point at an app bundle or shell command.
            // Let the reader inspect an unknown file before deciding to run it.
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else if external || url.scheme?.lowercased() == "mailto" {
            BrowserTab.openOutside(url)
        } else {
            (links ?? self).open(url)
        }
    }

    fileprivate func changed() { onChange?() }
}

/// Local files the browser shows itself; any other file opens in its default app.
enum LocalPage {
    case document, html

    init?(_ url: URL) {
        guard url.isFileURL else { return nil }
        let pathExtension = url.pathExtension.lowercased()
        if ["html", "htm", "xhtml"].contains(pathExtension) { self = .html }
        else if let format = WritingFile.Format(url.path), format != .code { self = .document }
        else { return nil }
    }
}

/// A tab of a session's browser. Its web view, and the one that replaces it when it lets go of
/// its page, use its browser's profile, until the browser moves every tab to another.
@MainActor @Observable
final class BrowserTab: NSObject, Identifiable, WKNavigationDelegate, WKUIDelegate {
    let id = UUID()
    /// Replaced by a fresh one when the tab lets go of its page.
    private(set) var webView: WKWebView?
    let document: MarkdownDocument?
    let localFile: URL?
    var anchor: String?
    @ObservationIgnored private var canvas: MarkdownCanvas?
    @ObservationIgnored private var codeCanvas: CodeCanvas?
    func sourceEditor(for document: MarkdownDocument) -> CodeCanvas {
        if let codeCanvas { return codeCanvas }
        let editor = CodeCanvas(document: document)
        codeCanvas = editor
        return editor
    }
    func editor(for document: MarkdownDocument) -> MarkdownCanvas {
        if let canvas { return canvas }
        let editor = MarkdownCanvas(document: document)
        canvas = editor
        return editor
    }
    private(set) var title = ""
    private(set) var url: URL?
    var resourceKey: String? { url.map { SessionResource(url: $0)?.key ?? $0.absoluteString } }
    private(set) var isLoading = false
    /// A restored or unloaded page waiting to be shown before it loads.
    @ObservationIgnored private var pending: URL?
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private weak var browser: SessionBrowser?
    @ObservationIgnored private var configuration: WKWebViewConfiguration
    /// Its web view comes from its browser's profile, rather than from WebKit for a page's new
    /// window, which has to stay as it is to keep talking to the page that opened it.
    @ObservationIgnored private var isStandard: Bool
    /// Scripts of its own, such as Compass's bridge, that every web view it makes gets.
    @ObservationIgnored private let userContent: WKUserContentController?
    /// Whether its web view holds a page: not a tab waiting to load, nor an empty one.
    @ObservationIgnored private(set) var holdsPage = false
    /// On screen now, and when it last was, or was opened if it never was.
    @ObservationIgnored private(set) var isShown = false
    @ObservationIgnored private(set) var lastShown = Date()
    /// A tab that can't be closed, such as Compass's page.
    var isPinned = false
    /// Links clicked in the page go here instead of loading in this tab, such as Compass's page,
    /// which stays put while its links open in tabs of their own.
    @ObservationIgnored var opensLink: ((URL) -> Void)?

    /// A tab in its browser's profile, with scripts of its own if given.
    convenience init(url: URL?, browser: SessionBrowser, userContent: WKUserContentController? = nil,
                     loadsNow: Bool = true, preview: Bool = false) {
        self.init(url: url, browser: browser, configuration: Self.configuration(from: browser.configuration, userContent: userContent),
                  userContent: userContent, isStandard: true, loadsNow: loadsNow, preview: preview)
    }

    /// A page's new window, in the web view WebKit configured for it, with its opener's profile.
    convenience init(window configuration: WKWebViewConfiguration, browser: SessionBrowser) {
        self.init(url: nil, browser: browser, configuration: configuration, userContent: nil, isStandard: false, loadsNow: false)
    }

    private init(url: URL?, browser: SessionBrowser, configuration: WKWebViewConfiguration, userContent: WKUserContentController?,
                 isStandard: Bool, loadsNow: Bool, preview: Bool = false) {
        self.configuration = configuration
        self.userContent = userContent
        self.isStandard = isStandard
        self.browser = browser
        self.url = url
        localFile = browser.isFileShelf ? url : nil
        if let url, LocalPage(url) == .document || ((browser.isFileShelf || preview) && WritingFile.location(url) != nil) {
            document = MarkdownDocument(url: url, preview: preview)
            anchor = url.fragment(percentEncoded: false)
        } else {
            document = nil
        }
        super.init()
        if document != nil || browser.isFileShelf { return }
        makeWebView()
        if let url { if loadsNow { load(url) } else { pending = url } }
    }

    private func makeWebView() {
        let view = WKWebView(frame: .zero, configuration: configuration)
        webView = view
        attach(view)
    }

    fileprivate func rehome(in destination: SessionBrowser) {
        guard document != nil else { return }
        browser = destination
        configuration = destination.configuration
    }

    /// A profile's configuration, with the tab's own scripts if it has any.
    private static func configuration(from base: WKWebViewConfiguration, userContent: WKUserContentController?) -> WKWebViewConfiguration {
        guard let userContent, let configuration = base.copy() as? WKWebViewConfiguration else { return base }
        configuration.userContentController = userContent
        return configuration
    }

    /// Becomes the web view's delegate and follows its title, address, loading and history.
    private func attach(_ view: WKWebView) {
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = true
        view.allowsMagnification = true
        observations = [
            view.observe(\.title) { [weak self] view, _ in MainActor.assumeIsolated { self?.title = view.title ?? "" } },
            view.observe(\.url) { [weak self] view, _ in
                MainActor.assumeIsolated {
                    guard let self, let url = view.url, url != self.url else { return }
                    self.url = url
                    self.browser?.changed()
                }
            },
            view.observe(\.isLoading) { [weak self] view, _ in MainActor.assumeIsolated { self?.isLoading = view.isLoading } },
            view.observe(\.canGoBack) { [weak self] view, _ in MainActor.assumeIsolated { self?.canGoBack = view.canGoBack } },
            view.observe(\.canGoForward) { [weak self] view, _ in MainActor.assumeIsolated { self?.canGoForward = view.canGoForward } },
        ]
    }

    /// Whether the tab may let go of its page while out of sight. Compass's page and pages
    /// opened as another page's window keep theirs, and so does a page still loading.
    var canUnload: Bool { !isPinned && opensLink == nil && isStandard && !isLoading && document?.isDirty != true }

    /// The tab is on screen, or has just left it.
    func shown(_ isShown: Bool) {
        self.isShown = isShown
        if document != nil && isShown { holdsPage = true }
        lastShown = Date()
    }

    /// Lets go of the page, and of everything it keeps running, for a fresh web view that loads
    /// the same address when the tab is shown again. Its scroll position, history and anything
    /// typed in it are lost.
    func unload() {
        guard holdsPage, !isShown, canUnload else { return }
        if let document {
            canvas = nil
            codeCanvas = nil
            document.releaseIfClean()
            holdsPage = false
            return
        }
        let address = url
        tearDown()
        makeWebView()
        holdsPage = false
        canGoBack = false
        canGoForward = false
        pending = address
    }

    /// Moves the tab to another profile: a fresh web view of that profile loads the same address,
    /// now if the tab is on screen, else when it is shown. As when it lets go of its page, its
    /// scroll position, history and anything typed are lost; a page's new window also loses the
    /// page that opened it.
    func move(to profileConfiguration: WKWebViewConfiguration) {
        configuration = Self.configuration(from: profileConfiguration, userContent: userContent)
        guard document == nil, localFile == nil else { return }
        let address = url
        tearDown()
        isStandard = true
        makeWebView()
        holdsPage = false
        isLoading = false
        canGoBack = false
        canGoForward = false
        pending = address
        if isShown { activate() }
    }

    var displayTitle: String {
        if !title.isEmpty { return title }
        if url?.isFileURL == true { return url?.lastPathComponent ?? "File" }
        return url?.host() ?? "New Tab"
    }

    /// Loads a restored page the first time its tab is shown.
    func activate() {
        guard let pending else { return }
        self.pending = nil
        load(pending)
    }

    private func opensInEditor(_ url: URL) -> Bool {
        LocalPage(url) == .document || (browser?.route != nil && SessionBrowser.belongsInFiles(url))
    }

    /// Opening a file keeps the originating page and its history intact.
    func load(_ url: URL) {
        guard let webView, !opensInEditor(url) else {
            browser?.open(url)
            return
        }
        self.url = url
        pending = nil
        holdsPage = true
        if url.isFileURL {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            webView.load(URLRequest(url: url))
        }
    }

    func reload() { webView?.reload() }

    func tearDown() {
        observations = []
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView?.uiDelegate = nil
        webView?.removeFromSuperview()
        canvas = nil
    }

    /// Where links that leave Shepherdr go: macOS, which opens web links in your default browser.
    static var openOutside: (URL) -> Void = { NSWorkspace.shared.open($0) }

    /// A ⌘-click on a link, which opens it in your default browser instead.
    private static func isCommandClick(_ action: WKNavigationAction) -> Bool {
        action.navigationType == .linkActivated && action.modifierFlags.contains(.command)
    }

    /// A click on a link that belongs to a Mac app, such as Slack's. Redirects and forms that pass
    /// through one, as signing in may, stay in the page.
    private static func isAppLinkClick(_ action: WKNavigationAction) -> Bool {
        guard action.navigationType == .linkActivated, let url = action.request.url else { return false }
        return ExternalLinks.contains(url)
    }

    // Links that ask for a new window open as a tab in the same session's browser, unless they
    // leave Shepherdr.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url, Self.isCommandClick(navigationAction) || ExternalLinks.contains(url) {
            Self.openOutside(url)
            return nil
        }
        guard let browser else { return nil }
        if let url = navigationAction.request.url, opensInEditor(url) {
            if navigationAction.navigationType == .linkActivated { browser.open(url) }
            return nil
        }
        let tab = BrowserTab(window: configuration, browser: browser)
        browser.add(tab)
        return tab.webView
    }

    func webViewDidClose(_ webView: WKWebView) {
        browser?.close(self)
    }

    // Mail, app and other non-web links go to the system. Only a deliberate
    // link click can open another file in the local editor.
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        guard let url = navigationAction.request.url, let scheme = url.scheme?.lowercased() else { return (.allow, preferences) }
        if Self.isCommandClick(navigationAction) || Self.isAppLinkClick(navigationAction) {
            Self.openOutside(url)
            return (.cancel, preferences)
        }
        if let opensLink, navigationAction.navigationType == .linkActivated, navigationAction.targetFrame?.isMainFrame != false,
           ["http", "https", "file"].contains(scheme), url.removingFragment != self.url?.removingFragment {
            opensLink(url)
            return (.cancel, preferences)
        }
        if opensInEditor(url) {
            if navigationAction.navigationType == .linkActivated, navigationAction.targetFrame?.isMainFrame != false {
                browser?.open(url)
            }
            return (.cancel, preferences)
        }
        if url.isFileURL, navigationAction.navigationType == .linkActivated, navigationAction.targetFrame?.isMainFrame != false {
            let file = url.removingFragment
            if LocalPage(file) != nil, file != self.url?.removingFragment { load(file) }
            else if LocalPage(file) == nil { NSWorkspace.shared.open(file) }
            else { return (.allow, preferences) } // An anchor in the same page.
            return (.cancel, preferences)
        }
        guard ["http", "https", "about", "blob", "data", "file"].contains(scheme) else {
            NSWorkspace.shared.open(url)
            return (.cancel, preferences)
        }
        return (.allow, preferences)
    }
}

/// Loads pages out of sight with a session browser's sign-ins, in its profile, to tell whether a
/// link exists and read its title. One page at a time.
@MainActor
final class PageProbe: NSObject, WKNavigationDelegate {
    struct Page {
        /// The main page's HTTP status, if it answered.
        let status: Int?
        /// Where it ended up after redirects, such as a sign-in page.
        let url: URL?
        let title: String?
        /// The host doesn't exist: the link is made up.
        let hostMissing: Bool
    }

    /// The page it loads in, made for the profile of the last link it checked.
    private var webView: WKWebView?
    private var profileID: String?
    /// Its profile is being removed: it lets go of its page once the check under way ends.
    private var lettingGo = false
    private var status: Int?
    private var waiting: CheckedContinuation<Page, Never>?
    private var deadline: Task<Void, Never>?

    func load(_ url: URL, in profile: BrowserProfile) async -> Page {
        let view = view(for: profile)
        return await withCheckedContinuation { continuation in
            waiting = continuation
            status = nil
            view.load(URLRequest(url: url))
            deadline = Task { [weak self] in
                try? await Task.sleep(for: .seconds(20))
                self?.finish(nil)
            }
        }
    }

    private func view(for profile: BrowserProfile) -> WKWebView {
        lettingGo = false
        if let webView, profileID == profile.id { return webView }
        webView?.navigationDelegate = nil
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800), configuration: BrowserStores.configuration(for: profile))
        view.navigationDelegate = self
        webView = view
        profileID = profile.id
        return view
    }

    /// Lets go of its page if it is in a profile being removed, so WebKit can delete the profile's
    /// data: now, or once the check under way ends.
    func letGo(of profile: String) {
        guard profileID == profile else { return }
        if waiting == nil { release() } else { lettingGo = true }
    }

    private func release() {
        lettingGo = false
        webView?.navigationDelegate = nil
        webView?.stopLoading()
        webView = nil
        profileID = nil
    }

    /// Whether a profile is signed in to GitHub, which hides private repositories from visitors.
    static func isSignedIntoGitHub(_ profile: BrowserProfile) async -> Bool {
        await BrowserStores.configuration(for: profile).websiteDataStore.httpCookieStore.allCookies()
            .contains { $0.name == "logged_in" && $0.value == "yes" && $0.domain.hasSuffix("github.com") }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if navigationResponse.isForMainFrame, let response = navigationResponse.response as? HTTPURLResponse {
            status = response.statusCode
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // Single-page apps set their titles, or move to a sign-in page, just after loading.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            self?.finish(nil)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(error) }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(error)
    }

    private func finish(_ error: Error?) {
        guard let waiting else { return }
        self.waiting = nil
        deadline?.cancel()
        let code = (error as NSError?)?.code
        waiting.resume(returning: Page(status: status, url: webView?.url, title: webView?.title,
                                       hostMissing: code == NSURLErrorCannotFindHost || code == NSURLErrorDNSLookupFailed))
        webView?.stopLoading()
        if lettingGo { release() }
    }
}

/// The browser column: tabs, navigation, the profile its pages use and the selected page.
struct BrowserPanel: View {
    let browser: SessionBrowser
    /// What the profile chip offers; without it, as with a single profile, the chip doesn't show.
    var profileMenu: BrowserProfileMenu? = nil
    var fileTree: Binding<Bool>? = nil
    var resources: ResourcesPanel? = nil
    @ViewState<String> private var address = ""
    @ViewState private var compactToolbar = false
    @FocusState private var addressFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if let fileTree {
                HStack(spacing: 0) {
                    MediaIcon("sidebar.left", fileTree.wrappedValue ? "Hide file tree" : "Show file tree",
                              tint: fileTree.wrappedValue ? Theme.cyan : Theme.dim) {
                        fileTree.wrappedValue.toggle()
                    }.padding(.horizontal, 2)
                    tabStrip
                }.background(Theme.panel)
            } else if let resources {
                GeometryReader { area in
                    HStack(spacing: 0) {
                        resourcesButton(resources.workspace, compact: area.size.width < 360 && !browser.tabs.isEmpty)
                        tabStrip
                        newTabButton
                    }
                }.frame(height: 30).background(Theme.panel)
            } else if !browser.isFileShelf || !browser.tabs.isEmpty { tabStrip }
            if !browser.isFileShelf && browser.selected?.document == nil { toolbar }
            Rectangle().fill(Theme.line).frame(height: 1)
            if browser.selected?.document == nil, let notice = browser.profileNotice { profileNotice(notice) }
            if let resources {
                sessionContent(resources)
            } else {
                page
            }
        }
        .background(Theme.background)
        .onChange(of: browser.selectedID) {
            address = browser.selected?.url?.absoluteString ?? ""
        }
        .onChange(of: browser.selected?.url, initial: true) {
            if !addressFocused { address = browser.selected?.url?.absoluteString ?? "" }
        }
    }

    /// One web view stays mounted while the list opens, closes or moves above a narrow page.
    private func sessionContent(_ resources: ResourcesPanel) -> some View {
        GeometryReader { area in
            let sideBySide = area.size.width >= 460
            let layout = sideBySide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            let hasPage = browser.selected != nil
            let expanded = resources.workspace.showsResources
            layout {
                if expanded {
                    resources
                        .frame(width: hasPage && sideBySide ? min(260, max(172, area.size.width * 0.30)) : nil,
                               height: hasPage && !sideBySide ? min(210, area.size.height * 0.35) : nil)
                        .background(Theme.panel)
                        .clipped()
                    if hasPage {
                        Rectangle().fill(Theme.line)
                            .frame(width: sideBySide ? 1 : nil, height: sideBySide ? nil : 1)
                    }
                }
                if hasPage || !expanded {
                    page.frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                }
            }
            .frame(width: area.size.width, height: area.size.height)
        }
    }

    @ViewBuilder private var page: some View {
        if let tab = browser.selected {
            if let document = tab.document {
                MarkdownPane(tab: tab, document: document, close: { browser.close(tab) },
                             hide: { browser.isVisible = false }, follow: browser.follow)
                    .id(tab.id)
            } else if let file = tab.localFile {
                FilePreview(file: file).id(tab.id)
            } else if let view = tab.webView {
                WebViewHost(webView: view)
                    .onAppear {
                        tab.shown(true)
                        tab.activate()
                    }
                    .onDisappear { tab.shown(false) }
                    .id(tab.id)
            }
        } else if browser.isFileShelf {
            VStack(spacing: 10) {
                Image(systemName: "doc.text.magnifyingglass").font(.system(size: 28))
                Text("Select a file to open it here.").font(.system(size: 13))
                Text("Markdown · Code · Images · Video · Audio").font(.system(size: 11))
            }
            .foregroundStyle(Theme.dim).multilineTextAlignment(.center).padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Text("no pages open").font(Theme.mono(11)).foregroundStyle(Theme.faint)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func resourcesButton(_ workspace: SessionWorkspace, compact: Bool) -> some View {
        let expanded = workspace.showsResources
        let count = workspace.visibleResources.count
        let action = expanded ? "Hide resources" : "Show resources"
        return Button {
            addressFocused = false
            workspace.toggleResources()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "sidebar.left").font(.system(size: 12, weight: .medium))
                if !compact { Text("Resources").font(Theme.mono(10.5, .medium)) }
                if count > 0 {
                    Text(count > 99 ? "99+" : String(count)).font(Theme.mono(10, .semibold))
                        .padding(.horizontal, 4).frame(minWidth: 15, minHeight: 15)
                        .background(Theme.line, in: Capsule())
                }
            }
            .padding(.horizontal, 8).frame(height: 24).fixedSize()
            .foregroundStyle(expanded ? Theme.phosphor : Theme.dim)
            .background(expanded ? Theme.phosphor.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 5))
            .padding(.horizontal, 4).frame(height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(action)
        .accessibilityValue(String(count))
        .help(action)
    }

    private func bookmarkButton(_ workspace: SessionWorkspace) -> some View {
        let resource = workspace.resourceForAddress(address)
        let saved = resource.map { candidate in
            workspace.visibleResources.contains { $0.key == candidate.key }
        } ?? false
        let label = saved ? "Already in session resources" : "Add to session resources"
        return Button {
            if let resource { workspace.addResource(resource) }
        } label: {
            Image(systemName: saved ? "bookmark.fill" : "bookmark")
                .font(.system(size: 13, weight: .medium))
                .frame(width: 22, height: 22).contentShape(Rectangle())
                .foregroundStyle(saved ? Theme.phosphor : resource == nil ? Theme.faint : Theme.text)
        }
        .buttonStyle(.plain)
        .disabled(saved || resource == nil)
        .accessibilityLabel(label)
        .help(resource == nil ? "Enter an HTTP or HTTPS address to add a resource" : label)
    }

    private var newTabButton: some View {
        Button {
            browser.newTab()
            address = ""
            addressFocused = true
        } label: {
            Text("+").font(Theme.mono(13, .bold)).frame(width: 30, height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.phosphor)
        .accessibilityLabel("New tab")
        .help("New tab")
    }

    private var tabStrip: some View {
        GeometryReader { area in
            ScrollViewReader { reader in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        ForEach(browser.tabs) { tab in tabChip(tab, available: area.size.width).id(tab.id) }
                        if resources == nil && !browser.isFileShelf { newTabButton }
                    }
                }
                .onChange(of: browser.selectedID, initial: true) {
                    if let id = browser.selectedID { reader.scrollTo(id) }
                }
                // Keep the selected tab visible after a resize or a change to the pinned controls.
                .onChange(of: area.size.width) {
                    if let id = browser.selectedID { reader.scrollTo(id) }
                }
            }
        }
        .frame(height: 30)
        .background(Theme.panel)
    }

    private func tabChip(_ tab: BrowserTab, available: CGFloat) -> some View {
        let selected = tab.id == browser.selected?.id
        return HStack(spacing: 6) {
            if tab.isLoading { Text("◌").foregroundStyle(Theme.phosphor) }
            if tab.isPinned { Text("◈").foregroundStyle(Theme.phosphor) }
            if let document = tab.document {
                Image(systemName: document.isDirty ? "circle.fill" : document.isCode ? "chevron.left.forwardslash.chevron.right" : "doc.text")
                    .font(.system(size: document.isDirty ? 7 : 10))
                    .foregroundStyle(document.isDirty ? Theme.amber : Theme.dim)
                    .accessibilityLabel(document.isDirty ? "Unsaved document" : "Document")
            }
            Text(tab.displayTitle).lineLimit(1).truncationMode(.tail)
            if !tab.isPinned {
                Button { browser.close(tab) } label: {
                    Text("×").font(Theme.mono(12)).frame(width: 18, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.dim)
                .accessibilityLabel("Close tab")
                .help("Close tab")
            }
        }
        .font(Theme.mono(10.5))
        .foregroundStyle(selected ? Theme.text : Theme.dim)
        .padding(.horizontal, 10).frame(height: 30)
        .frame(maxWidth: min(200, available), alignment: .leading)
        .background(selected ? Theme.background : .clear)
        .overlay(alignment: .top) { Rectangle().fill(Theme.phosphor).frame(height: 2).opacity(selected ? 1 : 0) }
        .overlay(alignment: .trailing) { Rectangle().fill(Theme.line).frame(width: 1) }
        .contentShape(Rectangle())
        .onTapGesture { browser.selectedID = tab.id }
        .help(tab.url?.absoluteString ?? tab.displayTitle)
    }

    private var toolbar: some View {
        let tab = browser.selected
        return HStack(spacing: compactToolbar ? 2 : 6) {
            if let tab {
                navButton("‹", help: "Back", enabled: tab.canGoBack) { tab.webView?.goBack() }
                navButton("›", help: "Forward", enabled: tab.canGoForward) { tab.webView?.goForward() }
                if tab.isLoading {
                    navButton("×", help: "Stop", enabled: true) { tab.webView?.stopLoading() }
                } else {
                    navButton("↻", help: "Reload", enabled: true) { tab.reload() }
                }
            }
            if let profileMenu { BrowserProfileChip(profile: browser.profile, menu: profileMenu, compact: compactToolbar) }
            TextField(tab == nil ? "Open a page by address" : "address", text: $address)
                .textFieldStyle(.plain).font(Theme.mono(11)).foregroundStyle(Theme.text)
                .focused($addressFocused)
                .onSubmit(go)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Theme.background, in: RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(addressFocused ? Theme.phosphor.opacity(0.6) : Theme.line, lineWidth: 1))
            if let resources { bookmarkButton(resources.workspace) }
            if let tab {
                navButton("⧉", help: "Open in your default browser", enabled: tab.url != nil) {
                    if let url = tab.url { NSWorkspace.shared.open(url) }
                }
            }
            if resources == nil {
                navButton("⇥", help: "Hide the browser (⌘B). Its tabs stay open.", enabled: true) { browser.isVisible = false }
            }
        }
        .padding(.horizontal, compactToolbar ? 4 : 8).padding(.vertical, 6)
        .background(Theme.panel)
        .onGeometryChange(for: Bool.self) { $0.size.width < 360 } action: { compactToolbar = $0 }
    }

    /// Says that the tabs moved to another profile, so a page that loads signed in to another
    /// account, or signed out, doesn't come as a surprise.
    private func profileNotice(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("◐").font(Theme.mono(11, .bold))
            Text(text).font(Theme.mono(10.5)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            Button { browser.profileNotice = nil } label: { Text("×").font(Theme.mono(12)) }
                .buttonStyle(.plain)
                .help("Dismiss")
        }
        .foregroundStyle(Theme.cyan)
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Theme.cyan.opacity(0.08))
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }

    private func navButton(_ glyph: String, help: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(glyph).font(Theme.mono(13, .semibold)).frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? Theme.phosphor : Theme.faint.opacity(0.5))
        .disabled(!enabled)
        .help(help)
    }

    /// Loads what was typed: a full URL, a host such as `github.com/owner/repo`, or a file on this
    /// Mac by its path or its `file://` URL.
    private func go() {
        guard let url = BrowserAddress.url(from: address) else { return }
        if url.isFileURL {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory),
                  !isDirectory.boolValue else {
                NSSound.beep()
                return
            }
        }
        if ExternalLinks.contains(url) { BrowserTab.openOutside(url) }
        else if let tab = browser.selected { tab.load(url) } else { browser.open(url) }
        addressFocused = false
    }
}

/// Hosts a tab's web view. The view belongs to the tab, not to SwiftUI, so leaving a session
/// detaches it without unloading the page; only the tabs of the sessions you go back to least
/// let it go, when there are too many or macOS is short of memory (`AppModel.trimCaches`).
private struct WebViewHost: NSViewRepresentable {
    let webView: WKWebView

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ container: NSView, context: Context) {
        guard webView.superview !== container else { return }
        container.subviews.forEach { $0.removeFromSuperview() }
        webView.frame = container.bounds
        webView.autoresizingMask = [.width, .height]
        container.addSubview(webView)
    }

    static func dismantleNSView(_ container: NSView, coordinator: ()) {
        container.subviews.forEach { $0.removeFromSuperview() }
    }
}

private extension URL {
    var removingFragment: URL {
        guard var components = URLComponents(url: self, resolvingAgainstBaseURL: false) else { return self }
        components.fragment = nil
        return components.url ?? self
    }
}
