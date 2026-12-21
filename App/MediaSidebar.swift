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
            image = nil
            guard let root, let path, kind != .audio else { return }
            if let cached = Self.cache.object(forKey: key as NSString) { image = cached; return }
            guard let url = try? await MediaFiles.verified(MediaTake(path: path), in: root),
                  let sample = try? await MediaSamples.frame(url, at: time, maxSize: size), !Task.isCancelled else { return }
            image = sample.image
            Self.cache.setObject(sample.image, forKey: key as NSString, cost: sample.image.bytesPerRow * sample.image.height)
        }
    }
}

struct MediaSidebar: View {
    @Bindable var studio: MediaStudio
    var inspecting = false
    @ViewState private var kind: MediaKind?
    @ViewState private var textOnly = false
    @ViewState private var expandsDocuments = false
    @ViewState private var hideResolved = false
    @FocusState private var selectingScenes: Bool

    var body: some View {
        VStack(spacing: 0) {
            if let root = studio.root {
                if !inspecting {
                    HStack(spacing: 1) {
                        ForEach(MediaStudio.Rail.allCases, id: \.self) { item in
                            let name = item == .board ? "Scenes" : item.rawValue
                            MediaIcon(item == .board ? "rectangle.stack" : item == .assets ? "photo.stack" : "text.bubble",
                                      name, tint: item == studio.rail ? Theme.phosphor : Theme.dim) {
                                studio.rail = item
                            }
                            .frame(maxWidth: .infinity)
                            .background(item == studio.rail ? Theme.phosphor.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 4))
                            .overlay(alignment: .topTrailing) {
                                if item == .reviews, studio.inbox?.proposals.isEmpty == false {
                                    Circle().fill(Theme.amber).frame(width: 6, height: 6)
                                }
                            }
                        }
                    }.padding(.horizontal, 6).padding(.top, 6)
                }
                HStack(spacing: 6) {
                    Text(studio.rail == .board ? "SCENES" : studio.rail.rawValue.uppercased())
                        .font(Theme.mono(10, .bold)).foregroundStyle(Theme.text).lineLimit(1).minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                    MediaIcon("arrow.clockwise", inspecting ? "Refresh assets" : "Refresh assets and agent replies (⇧⌘R)") {
                        studio.refresh()
                    }
                }
                .padding(.horizontal, 7).padding(.top, 3)
                navigation
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 3) {
                            switch studio.rail {
                            case .board: board
                            case .assets: assets
                            case .reviews: reviews
                            }
                        }.padding(.horizontal, 4).padding(.vertical, 4)
                    }
                    .focusable(studio.rail == .board).focusEffectDisabled().focused($selectingScenes)
                    .onKeyPress(.upArrow) { stepScene(-1) }
                    .onKeyPress(.downArrow) { stepScene(1) }
                    .onChange(of: studio.shotID, initial: true) {
                        if studio.rail == .board, let id = studio.shotID { reader.scrollTo(id) }
                    }
                    .onChange(of: studio.rail) {
                        if studio.rail == .board, let id = studio.shotID { reader.scrollTo(id) }
                    }
                }
                .id(root)
                if !inspecting { footer }
            }
        }
        .background(Theme.panel)
        .disabled(studio.busy != nil)
    }

    private var navigation: some View {
        VStack(spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.dim)
                TextField("Filter", text: $studio.search)
                    .textFieldStyle(.plain).font(Theme.mono(11))
                if !studio.search.isEmpty {
                    MediaIcon("xmark.circle.fill", "Clear filter") { studio.search = "" }
                }
                if studio.rail == .assets {
                    Menu {
                        Button("All files") { kind = nil; textOnly = false }
                        ForEach([MediaKind.video, .image, .audio], id: \.self) { value in
                            Button(value.rawValue.capitalized) { kind = value; textOnly = false }
                        }
                        Button("Text") { kind = nil; textOnly = true }
                    } label: { Image(systemName: textOnly || kind != nil ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Filter by file type")
                }
                if studio.rail == .reviews {
                    MediaIcon("line.3.horizontal.decrease.circle", hideResolved ? "Show resolved" : "Hide resolved",
                              tint: hideResolved ? Theme.phosphor : Theme.dim) { hideResolved.toggle() }
                }
            }
            .frame(height: 27)
        }
        .padding(.horizontal, 12)
        .onChange(of: studio.rail) { studio.search = "" }
    }

    private func matches(_ text: String) -> Bool { studio.search.isEmpty || text.localizedStandardContains(studio.search) }

    private var visibleScenes: [(offset: Int, element: MediaShot)] {
        studio.project.shots.enumerated().filter { matches("\($1.code) \($1.title) \($1.id) \($1.notes)") }
    }

    private func stepScene(_ delta: Int) -> KeyPress.Result {
        guard studio.rail == .board, selectingScenes, studio.busy == nil else { return .ignored }
        let rows = visibleScenes
        guard !rows.isEmpty else { return .ignored }
        let index = rows.firstIndex { $0.element.id == studio.shotID } ?? (delta > 0 ? -1 : rows.count)
        if rows.indices.contains(index + delta) { studio.showScene(rows[index + delta].element) }
        return .handled
    }

    @ViewBuilder private var board: some View {
        let shots = studio.project.shots
        let open = Set(studio.project.reviews.filter { $0.resolved == nil }.compactMap(\.shotID))
        let rows = visibleScenes
        if rows.isEmpty { hint(shots.isEmpty ? "Add a scene or choose a file in Library." : "No matching scenes") }
        ForEach(rows, id: \.element.id) { index, shot in
            let active = shot.id == studio.shotID
            let take = shot.selected
            row(active) {
                studio.showScene(shot)
                selectingScenes = true
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    let poster = take ?? shot.takes.first ?? shot.assets?.compactMap(\.playable).first
                    MediaPoster(root: studio.root, path: poster?.path, time: poster?.inPoint ?? .zero,
                                generation: studio.assetGeneration, size: 360)
                        .aspectRatio(16.0 / 9.0, contentMode: .fit)
                        .overlay {
                            if let card = shot.visibleCard {
                                Color.black.overlay(alignment: .leading) {
                                    Text(card).font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                                        .multilineTextAlignment(.leading).lineLimit(4).minimumScaleFactor(0.65).padding(7)
                                }
                            } else if poster == nil {
                                Theme.raised.overlay {
                                    Text(shot.code).font(Theme.mono(13, .bold)).foregroundStyle(Theme.dim)
                                }
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(active ? Theme.phosphor : Theme.line, lineWidth: active ? 2 : 1))
                    HStack(spacing: 4) {
                        Text(shot.code).foregroundStyle(active ? Theme.phosphor : Theme.cyan)
                        if open.contains(shot.id) || shot.ancestors?.contains(where: open.contains) == true {
                            Image(systemName: "text.bubble.fill").foregroundStyle(Theme.amber)
                                .accessibilityLabel("Open feedback").help("This scene has an open review")
                        }
                        Spacer(minLength: 0)
                        Text(shot.duration.length).foregroundStyle(Theme.dim)
                    }
                    .font(Theme.mono(9.5)).lineLimit(1)
                    Text(shot.title).font(.system(size: 11, weight: .medium))
                        .multilineTextAlignment(.leading).lineLimit(2)
                }
            }
            .id(shot.id)
            .help(shot.title)
            .draggable("shepherdr-shot/\(shot.id)")
            .dropDestination(for: String.self) { payload, _ in
                guard let token = payload.first, let item = shots.first(where: { token == "shepherdr-shot/\($0.id)" }) else { return false }
                studio.move(item.id, to: index)
                return true
            }
            .contextMenu {
                Button("Go to Preview") {
                    if let span = studio.timeline.spans.first(where: { $0.id == shot.id }) { studio.goTo(span) }
                }
                Button("Edit Scene…") { studio.editingShot = shot }
                Button("Link Assets…") { studio.chooseReferences(for: shot) }
                Button("Split Scene…") { studio.dividing = shot }
                Button("Move Earlier") { studio.move(shot.id, to: index - 1) }.disabled(index == 0)
                Button("Move Later") { studio.move(shot.id, to: index + 1) }.disabled(index == shots.count - 1)
                Button("Remove from Cut", role: .destructive) { studio.remove(shot.id) }
            }
        }
    }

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
        let uses = Dictionary(grouping: studio.project.shots.compactMap { $0.selected?.path }, by: { $0 })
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

    @ViewBuilder private var reviews: some View {
        let proposals = studio.inbox?.proposals ?? []
        let messages = studio.project.reviews.reversed().filter {
            (!hideResolved || $0.resolved == nil) && matches("\($0.text) \($0.source?.path ?? $0.sceneNumber ?? "") \($0.shotID ?? "")")
        }
        if proposals.isEmpty && messages.isEmpty { hint("Pause a source and choose Review to leave a note.") }
        ForEach(proposals) { item in
            row(item.id == studio.proposal?.id) { studio.present(item) } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text("INCOMING").font(Theme.mono(10, .bold)).foregroundStyle(Theme.amber)
                    Text(item.message).font(Theme.mono(11)).lineLimit(3)
                }
            }
        }
        ForEach(messages) { note in
            row(note.id == studio.reviewID && !proposals.contains(where: { $0.id == studio.proposal?.id })) {
                studio.showReview(note)
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(note.resolved == nil ? "OPEN" : "RESOLVED").foregroundStyle(note.resolved == nil ? Theme.amber : Theme.dim)
                        Text(note.time.clock).foregroundStyle(Theme.cyan)
                        Spacer()
                        if !note.replies.isEmpty { Text("\(note.replies.count) ↩") }
                    }.font(Theme.mono(10))
                    Text(note.text).font(Theme.mono(11)).lineLimit(3)
                    Text(note.source?.name ?? note.sceneNumber ?? "Placeholder").font(Theme.mono(10)).foregroundStyle(Theme.dim).lineLimit(1)
                }
            }
        }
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

    private var footer: some View {
        VStack(spacing: 5) {
            Text(studio.timeline.duration.clock).font(Theme.mono(10)).foregroundStyle(Theme.dim)
            Button("+ SCENE") { studio.addPlaceholder() }.buttonStyle(ConsoleButtonStyle(compact: true))
                .disabled(studio.requestedStoryboard)
        }.padding(7)
    }
}
