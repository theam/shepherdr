import AppKit
import SwiftUI
import WebKit
import ShepherdrCore

/// A session's own browser. Its tabs stay open, scrolled and signed in while you move between
/// sessions. Links clicked in the terminal open here; ⌘-click opens the default browser instead,
/// as Slack's links always do. Its pages use one browser profile's cookies and sign-ins.
@MainActor @Observable
final class SessionBrowser {
    private(set) var tabs: [BrowserTab] = []
    var selectedID: BrowserTab.ID? { didSet { if selectedID != oldValue { changed() } } }
    var isVisible = false { didSet { if isVisible != oldValue { changed() } } }
    /// The profile its pages use.
    private(set) var profile: BrowserProfile
    /// What its pages start from: the profile's data store and settings.
    @ObservationIgnored private(set) var configuration: WKWebViewConfiguration
    /// Says that the tabs moved to another profile, until you dismiss it.
    var profileNotice: String?
    /// Called whenever the tabs, their pages, the selection or the visibility change, to save them.
    @ObservationIgnored var onChange: (() -> Void)?

    init(profile: BrowserProfile = .standard) {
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
        isVisible = true
        if let tab = tabs.first(where: { $0.url == url }) {
            selectedID = tab.id
        } else {
            add(BrowserTab(url: url, browser: self))
        }
    }

    /// Opens several links at once, each in its own tab unless one already shows it, and shows the
    /// first. The others load when you look at them.
    func open(all urls: [URL]) {
        guard let first = urls.first else { return }
        for url in urls where !tabs.contains(where: { $0.url == url }) {
            tabs.append(BrowserTab(url: url, browser: self, loadsNow: false))
        }
        isVisible = true
        selectedID = tabs.first { $0.url == first }?.id
        changed()
    }

    func newTab() {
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
        selectedID = selected.flatMap { tabs.indices.contains($0) ? tabs[$0].id : nil } ?? tabs.last?.id
        isVisible = visible && !tabs.isEmpty
    }

    func close(_ tab: BrowserTab) {
        guard let index = tabs.firstIndex(where: { $0 === tab }) else { return }
        tab.tearDown()
        tabs.remove(at: index)
        if selectedID == tab.id { selectedID = tabs.indices.contains(index) ? tabs[index].id : tabs.last?.id }
        if tabs.isEmpty { isVisible = false }
        changed()
    }

    func closeAll() {
        tabs.forEach { $0.tearDown() }
        tabs = []
        isVisible = false
        changed()
    }

    fileprivate func changed() { onChange?() }
}

/// Local files the browser shows itself; any other file opens in its default app.
enum LocalPage {
    case markdown, html

    init?(_ url: URL) {
        guard url.isFileURL else { return nil }
        let pathExtension = url.pathExtension.lowercased()
        if MarkdownRenderer.extensions.contains(pathExtension) { self = .markdown }
        else if ["html", "htm", "xhtml"].contains(pathExtension) { self = .html }
        else { return nil }
    }
}

/// A tab of a session's browser. Its web view, and the one that replaces it when it lets go of
/// its page, use its browser's profile, until the browser moves every tab to another.
@MainActor @Observable
final class BrowserTab: NSObject, Identifiable, WKNavigationDelegate, WKUIDelegate {
    let id = UUID()
    /// Replaced by a fresh one when the tab lets go of its page.
    private(set) var webView: WKWebView
    private(set) var title = ""
    private(set) var url: URL?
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
    convenience init(url: URL?, browser: SessionBrowser, userContent: WKUserContentController? = nil, loadsNow: Bool = true) {
        self.init(url: url, browser: browser, configuration: Self.configuration(from: browser.configuration, userContent: userContent),
                  userContent: userContent, isStandard: true, loadsNow: loadsNow)
    }

    /// A page's new window, in the web view WebKit configured for it, with its opener's profile.
    convenience init(window configuration: WKWebViewConfiguration, browser: SessionBrowser) {
        self.init(url: nil, browser: browser, configuration: configuration, userContent: nil, isStandard: false, loadsNow: false)
    }

    private init(url: URL?, browser: SessionBrowser, configuration: WKWebViewConfiguration, userContent: WKUserContentController?,
                 isStandard: Bool, loadsNow: Bool) {
        webView = WKWebView(frame: .zero, configuration: configuration)
        self.configuration = configuration
        self.userContent = userContent
        self.isStandard = isStandard
        self.browser = browser
        self.url = url
        super.init()
        attach(webView)
        if let url { if loadsNow { load(url) } else { pending = url } }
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
    var canUnload: Bool { !isPinned && opensLink == nil && isStandard && !isLoading }

    /// The tab is on screen, or has just left it.
    func shown(_ isShown: Bool) {
        self.isShown = isShown
        lastShown = Date()
    }

    /// Lets go of the page, and of everything it keeps running, for a fresh web view that loads
    /// the same address when the tab is shown again. Its scroll position, history and anything
    /// typed in it are lost.
    func unload() {
        guard holdsPage, !isShown, canUnload else { return }
        let address = url
        tearDown()
        webView = WKWebView(frame: .zero, configuration: configuration)
        attach(webView)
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
        let address = url
        tearDown()
        configuration = Self.configuration(from: profileConfiguration, userContent: userContent)
        isStandard = true
        webView = WKWebView(frame: .zero, configuration: configuration)
        attach(webView)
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

    /// Web pages load as usual. Markdown files are rendered, and other files may read their folder.
    func load(_ url: URL) {
        self.url = url
        pending = nil
        holdsPage = true
        switch LocalPage(url) {
        case .markdown:
            let text = (try? String(contentsOf: url, encoding: .utf8)) ?? "*Could not read \(url.lastPathComponent).*"
            // The base URL lets relative images and links resolve, and WebKit read that folder.
            webView.loadHTMLString(MarkdownRenderer.page(markdown: text, file: url), baseURL: url)
        case .html:
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        // WebKit reads other files, such as pictures, PDFs and text, only through loadFileURL.
        case nil where url.isFileURL:
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        case nil:
            webView.load(URLRequest(url: url))
        }
    }

    /// Markdown is rendered again from the file, so edits show up.
    func reload() {
        if let url, LocalPage(url) == .markdown { load(url) } else { webView.reload() }
    }

    func tearDown() {
        observations = []
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.removeFromSuperview()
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
        let tab = BrowserTab(window: configuration, browser: browser)
        browser.add(tab)
        return tab.webView
    }

    func webViewDidClose(_ webView: WKWebView) {
        browser?.close(self)
    }

    // Mail, app and other non-web links go to the system. Rendered Markdown runs no scripts, and a
    // link from it to another local file opens that file the way a terminal click would.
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
        if url.isFileURL, navigationAction.navigationType == .linkActivated, navigationAction.targetFrame?.isMainFrame != false {
            let file = url.removingFragment
            if LocalPage(file) != nil, file != self.url?.removingFragment { load(file) }
            else if LocalPage(file) == nil { NSWorkspace.shared.open(file) }
            else { return (.allow, preferences) } // An anchor in the same page.
            return (.cancel, preferences)
        }
        if url.isFileURL, LocalPage(url) == .markdown { preferences.allowsContentJavaScript = false }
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
    @ViewState<String> private var address = ""
    @FocusState private var addressFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            tabStrip
            toolbar
            Rectangle().fill(Theme.line).frame(height: 1)
            if let notice = browser.profileNotice { profileNotice(notice) }
            if let tab = browser.selected {
                WebViewHost(webView: tab.webView)
                    .onAppear {
                        tab.shown(true)
                        tab.activate()
                    }
                    .onDisappear { tab.shown(false) }
                    .id(tab.id)
            } else {
                Text("no pages open").font(Theme.mono(11)).foregroundStyle(Theme.faint)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.background)
        .onChange(of: browser.selected?.url, initial: true) {
            if !addressFocused { address = browser.selected?.url?.absoluteString ?? "" }
        }
    }

    private var tabStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(browser.tabs) { tab in tabChip(tab) }
                Button {
                    browser.newTab()
                    address = ""
                    addressFocused = true
                } label: {
                    Text("+").font(Theme.mono(13, .bold)).frame(width: 30, height: 30).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.phosphor)
                .help("New tab")
            }
        }
        .background(Theme.panel)
    }

    private func tabChip(_ tab: BrowserTab) -> some View {
        let selected = tab.id == browser.selected?.id
        return HStack(spacing: 6) {
            if tab.isLoading { Text("◌").foregroundStyle(Theme.phosphor) }
            if tab.isPinned { Text("◈").foregroundStyle(Theme.phosphor) }
            Text(tab.displayTitle).lineLimit(1).truncationMode(.tail)
            if !tab.isPinned {
                Button { browser.close(tab) } label: { Text("×").font(Theme.mono(12)) }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.dim)
                    .help("Close tab")
            }
        }
        .font(Theme.mono(10.5))
        .foregroundStyle(selected ? Theme.text : Theme.dim)
        .frame(maxWidth: 180, alignment: .leading)
        .padding(.horizontal, 10).frame(height: 30)
        .background(selected ? Theme.background : .clear)
        .overlay(alignment: .top) { Rectangle().fill(Theme.phosphor).frame(height: 2).opacity(selected ? 1 : 0) }
        .overlay(alignment: .trailing) { Rectangle().fill(Theme.line).frame(width: 1) }
        .contentShape(Rectangle())
        .onTapGesture { browser.selectedID = tab.id }
        .help(tab.url?.absoluteString ?? tab.displayTitle)
    }

    private var toolbar: some View {
        let tab = browser.selected
        return HStack(spacing: 6) {
            navButton("‹", help: "Back", enabled: tab?.canGoBack == true) { tab?.webView.goBack() }
            navButton("›", help: "Forward", enabled: tab?.canGoForward == true) { tab?.webView.goForward() }
            if tab?.isLoading == true {
                navButton("×", help: "Stop", enabled: true) { tab?.webView.stopLoading() }
            } else {
                navButton("↻", help: "Reload", enabled: tab != nil) { tab?.reload() }
            }
            if let profileMenu { BrowserProfileChip(profile: browser.profile, menu: profileMenu) }
            TextField("address", text: $address)
                .textFieldStyle(.plain).font(Theme.mono(11)).foregroundStyle(Theme.text)
                .focused($addressFocused)
                .onSubmit(go)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Theme.background, in: RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(addressFocused ? Theme.phosphor.opacity(0.6) : Theme.line, lineWidth: 1))
            navButton("⧉", help: "Open in your default browser", enabled: tab?.url != nil) {
                if let url = tab?.url { NSWorkspace.shared.open(url) }
            }
            navButton("⇥", help: "Hide the browser (⌘B). Its tabs stay open.", enabled: true) { browser.isVisible = false }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(Theme.panel)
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
