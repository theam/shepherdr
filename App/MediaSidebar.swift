import SwiftUI
import ShepherdrCore

extension MediaTime {
    var clock: String {
        let ms = Int((seconds * 1_000).rounded())
        return String(format: "%02d:%02d.%03d", ms / 60_000, ms / 1_000 % 60, ms % 1_000)
    }

    var length: String { String(format: "%.2fs", seconds) }
}

extension MediaKind {
    var symbol: String {
        switch self {
        case .audio: "waveform"
        case .video: "film"
        case .image: "photo"
        }
    }
}

struct MediaIcon: View {
    let name: String
    let label: String
    var tint: Color = Theme.dim
    let perform: () -> Void
    @Environment(\.isEnabled) private var enabled
    @ViewState private var hovered = false

    init(_ name: String, _ label: String, tint: Color = Theme.dim, perform: @escaping () -> Void) {
        self.name = name
        self.label = label
        self.tint = tint
        self.perform = perform
    }

    var body: some View {
        Button(action: perform) {
            Image(systemName: name).font(.system(size: 13, weight: .medium))
                .frame(width: 26, height: 26)
                .foregroundStyle(hovered ? Theme.phosphor : tint)
                .background(hovered ? Theme.line : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .opacity(enabled ? 1 : 0.35)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// A lazy row requests only a small oriented poster. Cache just the visible neighbourhood.
/// Unverified posters are navigation aids. The viewer verifies a take before showing it.
struct MediaPoster: View {
    let root: URL?
    let path: String?
    var time: MediaTime = .zero
    var generation = 0
    var size = 192
    @ViewState private var image: CGImage?
    @ViewState private var shown: String?
    private static let cache: NSCache<NSString, CGImage> = {
        let result = NSCache<NSString, CGImage>()
        result.totalCostLimit = 32 * 1024 * 1024
        return result
    }()

    var body: some View {
        let kind = path.flatMap(MediaKind.detect)
        let key = "\(size)|\(generation)|\(root?.path ?? "")|\(time.value)/\(time.timescale)|\(path ?? "")"
        GeometryReader { geo in
            ZStack {
                Theme.background
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height).clipped()
                } else {
                    Image(systemName: kind?.symbol ?? "rectangle.dashed")
                        .font(.system(size: 14)).foregroundStyle(Theme.dim)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .task(id: key) {
            // Keep the picture while a refresh decodes the same file again.
            if shown != path { image = nil }
            shown = path
            guard let root, let path, kind != .audio else { return }
            if let cached = Self.cache.object(forKey: key as NSString) { image = cached; return }
            guard let url = try? await MediaFiles.verified(MediaTake(path: path), in: root),
                  let sample = try? await MediaSamples.frame(url, at: time, maxSize: size), !Task.isCancelled else { return }
            image = sample.image
            Self.cache.setObject(sample.image, forKey: key as NSString, cost: sample.image.bytesPerRow * sample.image.height)
        }
    }
}

/// The project's files. Scenes live in the timeline and reviews in the inspector.
struct MediaSidebar: View {
    @Bindable var studio: MediaStudio
    var inspecting = false
    @ViewState private var kind: MediaKind?
    @ViewState private var textOnly = false
    @ViewState private var expandsDocuments = false

    var body: some View {
        VStack(spacing: 0) {
            if let root = studio.root {
                HStack(spacing: 6) {
                    Text("LIBRARY").font(Theme.mono(10, .bold)).foregroundStyle(Theme.text)
                    Spacer(minLength: 0)
                    MediaIcon("arrow.clockwise", inspecting ? "Refresh files" : "Refresh files and agent replies (⇧⌘R)") { studio.refresh() }
                    if !inspecting { MediaIcon("xmark", "Hide library") { studio.showsLibrary = false } }
                }
                .padding(.horizontal, 7).padding(.top, 3)
                navigation
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) { assets }.padding(4)
                }.id(root)
            }
        }
        .background(Theme.panel)
        .disabled(studio.busy != nil)
    }

    private var navigation: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.dim)
            TextField("Filter", text: $studio.search)
                .textFieldStyle(.plain).font(Theme.mono(11))
            if !studio.search.isEmpty {
                MediaIcon("xmark.circle.fill", "Clear filter") { studio.search = "" }
            }
            Menu {
                Button("All files") { kind = nil; textOnly = false }
                ForEach([MediaKind.video, .image, .audio], id: \.self) { value in
                    Button(value.rawValue.capitalized) { kind = value; textOnly = false }
                }
                Button("Text") { kind = nil; textOnly = true }
            } label: { Image(systemName: textOnly || kind != nil ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Filter by file type")
        }
        .frame(height: 27).padding(.horizontal, 12)
    }

    private func matches(_ text: String) -> Bool { studio.search.isEmpty || text.localizedStandardContains(studio.search) }

    private func documentRows(_ documents: [String]) -> some View {
        ForEach(documents, id: \.self) { path in
            row(false) { studio.openAsset(path) } label: {
                Image(systemName: "doc.text").foregroundStyle(Theme.cyan).frame(width: 22)
                VStack(alignment: .leading, spacing: 3) {
                    Text((path as NSString).lastPathComponent).font(Theme.mono(11))
                    Text(path).font(Theme.mono(9)).foregroundStyle(Theme.dim)
                }.lineLimit(1).truncationMode(.middle)
            }
            .help("Open \(path)")
            .contextMenu {
                if !inspecting, let shot = studio.shot, let root = studio.root {
                    Button("Link to \(shot.code)") {
                        studio.linkReferences([root.appendingPathComponent(path)], to: shot.id)
                    }
                }
                Button("Show in Finder") {
                    if let root = studio.root, let url = MediaFiles.resolve(path, in: root) {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                }
            }
        }
    }

    @ViewBuilder private var assets: some View {
        let uses = Dictionary(grouping: studio.project.shots.compactMap { $0.picture?.path }, by: { $0 })
        let files = textOnly ? [] : (studio.catalog?.assets ?? []).filter { (kind == nil || kind == $0.kind) && matches($0.path) }
        let documents = kind == nil ? (studio.catalog?.documents ?? []).filter { matches($0) } : []
        if files.isEmpty && documents.isEmpty { hint("No matching files. Refresh after adding a file.") }
        if !documents.isEmpty {
            if files.isEmpty || !studio.search.isEmpty {
                documentRows(documents)
            } else {
                DisclosureGroup("Text · \(documents.count)", isExpanded: $expandsDocuments) {
                    documentRows(documents)
                }
                .font(Theme.mono(11, .medium)).foregroundStyle(Theme.text)
                .padding(.horizontal, 4).padding(.bottom, 6)
            }
        }
        ForEach(files) { file in
            let selected = !studio.playback.isCut && file.path == studio.playback.a?.take.path
            HStack(spacing: 5) {
                row(selected) { studio.openAsset(file.path) } label: {
                    MediaPoster(root: studio.root, path: file.path, generation: studio.assetGeneration).frame(width: 53, height: 36)
                    VStack(alignment: .leading, spacing: 5) {
                        Text((file.path as NSString).lastPathComponent).font(Theme.mono(11)).lineLimit(1).truncationMode(.middle)
                        if let count = uses[file.path]?.count {
                            Text("\(count) \(count == 1 ? "SCENE" : "SCENES") IN CUT").font(Theme.mono(9)).foregroundStyle(Theme.cyan)
                        } else if studio.project.soundtrack?.path == file.path {
                            Text("SOUNDTRACK").font(Theme.mono(9)).foregroundStyle(Theme.cyan)
                        }
                        Text(file.lfsSHA256 == nil ? assetDetail(file) : "LFS POINTER")
                            .foregroundStyle(file.lfsSHA256 == nil ? Theme.dim : Theme.amber)
                            .font(Theme.mono(9)).lineLimit(1).truncationMode(.middle)
                    }
                }
                if !selected, studio.playback.a != nil, file.lfsSHA256 == nil {
                    Button("B") { studio.playback.compare(MediaTake(path: file.path), in: studio.root, offset: .zero) }
                        .buttonStyle(ConsoleButtonStyle(tint: Theme.cyan, compact: true))
                        .help("Compare at the same source time")
                }
            }
            .help(file.path)
            .contextMenu {
                if !inspecting, let shot = studio.shot, let root = studio.root {
                    let url = root.appendingPathComponent(file.path)
                    Menu("Link to \(shot.code)") {
                        if file.kind == .image { Button("As Concept") { studio.linkReferences([url], to: shot.id, as: .concept) } }
                        if file.kind == .image { Button("As Frame") { studio.linkReferences([url], to: shot.id, as: .frame) } }
                        Button("As Reference") { studio.linkReferences([url], to: shot.id, as: .reference) }
                    }
                }
                Button("Compare as B") { studio.playback.compare(MediaTake(path: file.path), in: studio.root, offset: .zero) }
                    .disabled(studio.playback.a == nil || studio.playback.isCut)
                Button("Show in Finder") {
                    if let root = studio.root, let url = MediaFiles.resolve(file.path, in: root) {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                }
            }
        }
    }

    private func assetDetail(_ file: MediaAsset) -> String {
        let parent = (file.path as NSString).deletingLastPathComponent
        let size = ByteCountFormatter.string(fromByteCount: file.bytes, countStyle: .file)
        return parent.isEmpty ? size : "\(size) · \(parent)"
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(Theme.mono(11)).foregroundStyle(Theme.dim).padding(8)
    }

    private func row(_ active: Bool, action: @escaping () -> Void, @ViewBuilder label: () -> some View) -> some View {
        Button(action: action) {
            HStack(spacing: 9) { label() }
                .foregroundStyle(active ? Theme.phosphor : Theme.text)
                .padding(5).frame(maxWidth: .infinity, alignment: .leading)
                .background(active ? Theme.phosphor.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(active ? Theme.phosphor.opacity(0.33) : Color.clear))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
