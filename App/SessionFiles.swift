import SwiftUI
import ShepherdrCore

/// Read only expanded directories. A session can point at a whole home folder,
/// a monorepo or an unhydrated checkout. Never read every file to populate this list.
struct SessionFileTree: Sendable {
    struct Entry: Identifiable, Sendable {
        let url: URL
        let isFolder: Bool
        let depth: Int
        var id: String { url.path }
        var symbol: String {
            if isFolder { return "folder" }
            switch MediaKind.detect(url.path) {
            case .audio: return "waveform"
            case .video: return "film"
            case .image: return "photo"
            case nil: break
            }
            switch WritingFile.Format(url.path) {
            case .code: return "chevron.left.forwardslash.chevron.right"
            case .markdown, .plain: return "doc.text"
            case nil: return "doc"
            }
        }
    }

    struct Request: Equatable, Sendable {
        let root: URL
        let expanded: Set<URL>
        let reload: Int
    }

    var entries: [Entry] = []
    var unreadable: [String] = []
    private var modified = [URL: Date]()

    static func parents(of selected: URL, in root: URL) -> Set<URL> {
        var path = selected.deletingLastPathComponent()
        var result = Set<URL>()
        while path.path != root.path && path.path.hasPrefix(root.path == "/" ? "/" : root.path + "/") {
            guard result.insert(path).inserted else { break }
            path.deleteLastPathComponent()
        }
        return result
    }

    static func read(_ request: Request) throws -> SessionFileTree {
        var result = SessionFileTree()
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isAliasFileKey, .isPackageKey]
        func visit(_ folder: URL, depth: Int) throws {
            try Task.checkCancellation()
            result.modified[folder] = stamp(folder)
            guard let children = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys)) else {
                result.unreadable.append(folder.lastPathComponent)
                return
            }
            let rows = children.compactMap { url -> Entry? in
                guard ![".git", ".DS_Store"].contains(url.lastPathComponent),
                      let values = try? url.resourceValues(forKeys: keys),
                      values.isSymbolicLink != true, values.isAliasFile != true,
                      values.isDirectory == true || values.isRegularFile == true else { return nil }
                return Entry(url: url, isFolder: values.isDirectory == true && values.isPackage != true, depth: depth)
            }.sorted {
                if $0.isFolder != $1.isFolder { return $0.isFolder }
                return $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
            }
            for row in rows {
                try Task.checkCancellation()
                result.entries.append(row)
                if row.isFolder && request.expanded.contains(row.url) {
                    try visit(row.url, depth: depth + 1)
                }
            }
        }
        try visit(request.root, depth: 0)
        return result
    }

    private static func stamp(_ folder: URL) -> Date {
        (try? FileManager.default.attributesOfItem(atPath: folder.path)[.modificationDate] as? Date) ?? .distantPast
    }

    var changed: Bool { modified.contains { Self.stamp($0.key) != $0.value } }
}

struct SessionFiles: View {
    @Bindable var workspace: SessionWorkspace
    let root: URL?
    let folderHelp: String
    let showFolder: () -> Void
    @ViewState private var directory = SessionFileTree()
    @ViewState private var refresh = 0
    @ViewState private var loading = false
    @ViewState private var compactTree = false
    @ViewState private var focus: String?
    @FocusState private var treeFocused: Bool

    private var selected: URL? { workspace.files.selected?.document?.url ?? workspace.files.selected?.localFile }
    private var canonicalRoot: URL? { root.map(MediaFiles.canonicalRoot) }
    private var request: SessionFileTree.Request? {
        canonicalRoot.map { .init(root: $0, expanded: workspace.expandedFolders, reload: refresh) }
    }

    var body: some View {
        GeometryReader { proxy in
            let narrow = proxy.size.width < 444
            HStack(spacing: 0) {
                if workspace.showsFileTree && !narrow {
                    explorer
                        .frame(width: min(232, max(124, proxy.size.width * 0.26)))
                    Divider()
                }
                BrowserPanel(browser: workspace.files, fileTree: $workspace.showsFileTree)
                    .accessibilityHidden(narrow && workspace.showsFileTree)
            }
            .overlay(alignment: .leading) {
                if narrow && workspace.showsFileTree {
                    ZStack(alignment: .leading) {
                        if selected != nil {
                            Button { workspace.showsFileTree = false } label: {
                                Color.black.opacity(0.25).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityHidden(true)
                        }
                        explorer
                            .frame(width: selected == nil ? proxy.size.width : min(215, proxy.size.width * 0.68))
                            .shadow(color: .black.opacity(0.35), radius: 8, x: 4)
                    }
                    .accessibilityAction(.escape) { workspace.showsFileTree = false }
                }
            }
            .onChange(of: selected?.path, initial: true) {
                focus = selected?.path
                if let selected, let canonicalRoot {
                    workspace.expandedFolders.formUnion(SessionFileTree.parents(of: selected, in: canonicalRoot))
                }
                if narrow { treeFocused = false; workspace.showsFileTree = selected == nil }
            }
            .onChange(of: narrow, initial: true) {
                if narrow { workspace.showsFileTree = selected == nil }
                else if compactTree { workspace.showsFileTree = true }
                compactTree = narrow
            }
        }
        .task(id: request) {
            guard let request else { directory = SessionFileTree(); return }
            loading = true
            while !Task.isCancelled {
                let read = Task.detached(priority: .userInitiated) { try SessionFileTree.read(request) }
                guard let next = try? await withTaskCancellationHandler(operation: { try await read.value }, onCancel: { read.cancel() }),
                      !Task.isCancelled else { return }
                directory = next
                loading = false
                repeat {
                    do { try await Task.sleep(for: .seconds(3)) } catch { return }
                } while !(await Task.detached(priority: .utility) { next.changed }.value)
            }
        }
    }

    private var explorer: some View {
        VStack(spacing: 0) {
            HStack(spacing: 1) {
                if compactTree {
                    MediaIcon("sidebar.left", "Hide file tree", tint: Theme.cyan) { workspace.showsFileTree = false }
                }
                Text(root?.lastPathComponent ?? "FILES").font(Theme.mono(11, .semibold)).lineLimit(1)
                    .truncationMode(.middle).help(root?.path ?? "Session files")
                Spacer(minLength: 0)
                if loading { ProgressView().controlSize(.mini) }
                MediaIcon("folder", folderHelp, perform: showFolder)
                    .disabled(root == nil)
                    .accessibilityLabel("Show the session’s folder in Finder")
                MediaIcon("arrow.clockwise", "Refresh files") { refresh += 1 }
            }.foregroundStyle(Theme.text).padding(.leading, compactTree ? 2 : 9).frame(height: 30)
            Divider()
            if let selected, !directory.entries.contains(where: { $0.id == selected.path }) {
                row(.init(url: selected, isFolder: false, depth: 0))
                Divider()
            }
            if root == nil {
                Text("The file tree needs a session folder on this Mac.")
                    .font(.system(size: 12)).foregroundStyle(Theme.dim).padding(10)
                Spacer()
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(directory.entries) { entry in row(entry).id(entry.id) }
                            if !directory.unreadable.isEmpty {
                                Text("Can’t read " + directory.unreadable.joined(separator: ", "))
                                    .font(.caption).foregroundStyle(Theme.amber).padding(8)
                            } else if directory.entries.isEmpty && !loading {
                                Text("Empty folder").font(.caption).foregroundStyle(Theme.dim).padding(8)
                            }
                        }.padding(.vertical, 4)
                    }
                    .onChange(of: focus) { if let focus { reader.scrollTo(focus) } }
                    .onChange(of: directory.entries.count, initial: true) { if let focus { reader.scrollTo(focus) } }
                }
            }
        }
        .frame(maxHeight: .infinity).background(Theme.panel)
        .focusable().focusEffectDisabled().focused($treeFocused)
        .onKeyPress(.upArrow) { step(-1) }
        .onKeyPress(.downArrow) { step(1) }
        .onKeyPress(.return) {
            guard let entry = directory.entries.first(where: { $0.id == focus }) else { return .ignored }
            choose(entry)
            return .handled
        }
    }

    private func step(_ delta: Int) -> KeyPress.Result {
        guard !directory.entries.isEmpty else { return .ignored }
        let index = directory.entries.firstIndex { $0.id == focus } ?? -1
        focus = directory.entries[max(0, min(index + delta, directory.entries.count - 1))].id
        return .handled
    }

    private func choose(_ entry: SessionFileTree.Entry) {
        focus = entry.id
        if entry.isFolder {
            treeFocused = true
            if !workspace.expandedFolders.insert(entry.url).inserted { workspace.expandedFolders.remove(entry.url) }
        } else {
            treeFocused = false
            let reselected = entry.url.path == selected?.path
            workspace.files.open(entry.url)
            if reselected && compactTree { workspace.showsFileTree = false }
        }
    }

    private func row(_ entry: SessionFileTree.Entry) -> some View {
        let active = entry.id == selected?.path
        let expanded = workspace.expandedFolders.contains(entry.url)
        return Button { choose(entry) } label: {
            HStack(spacing: 5) {
                if entry.isFolder {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.system(size: 9)).frame(width: 8)
                }
                Image(systemName: expanded && entry.isFolder ? "folder.fill" : entry.symbol)
                    .font(.system(size: 11)).frame(width: 14)
                    .foregroundStyle(active ? Theme.phosphor : entry.isFolder ? Theme.cyan : Theme.dim)
                Text(entry.url.lastPathComponent).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(active ? Theme.phosphor : Theme.text)
                Spacer(minLength: 2)
            }
            .padding(.leading, 8 + CGFloat(min(entry.depth, 6)) * 11 + (entry.isFolder ? 0 : 13))
            .frame(height: 25).contentShape(Rectangle())
            .background(active ? Theme.phosphor.opacity(0.13) : treeFocused && focus == entry.id ? Theme.raised : .clear)
        }
        .buttonStyle(.plain)
        .help(entry.url.path)
        .contextMenu {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }
            if LocalPage(entry.url) == .html { Button("Open in Browser") { workspace.browser.open(entry.url) } }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(entry.url.path, forType: .string)
            }
        }
    }
}

/// Read a single source directly. No project scan, storyboard, session creation or
/// automatic playback is needed to inspect a file from an ordinary coding session.
struct FilePreview: View {
    let file: URL
    @ViewState private var studio = MediaStudio()

    var body: some View {
        if MediaKind.detect(file.path) != nil {
            MediaViewer(studio: studio, playback: studio.playback, inspecting: true)
                .onAppear {
                    studio.playback.open(MediaTake(path: file.lastPathComponent), in: MediaFiles.canonicalRoot(file.deletingLastPathComponent()))
                }
                .onDisappear { studio.playback.reset() }
        } else {
            VStack(spacing: 10) {
                Image(systemName: "doc").font(.system(size: 24))
                Text(file.lastPathComponent).lineLimit(2)
                Text("No preview available").foregroundStyle(Theme.dim)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
            }.padding(12).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
