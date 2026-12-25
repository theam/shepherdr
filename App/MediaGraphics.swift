import AppKit
import CoreMedia
import ShepherdrCore
import SwiftUI

/// Editing text stays apart from the document until Apply, and an untouched time keeps its exact ticks.
struct GraphicRow: Identifiable {
    var item: MediaGraphic
    /// Where it is on the film, whatever it follows.
    let place: MediaTime
    var start: String
    var until: String
    var id: String { item.id }

    init(_ item: MediaGraphic) {
        self.item = item
        place = item.start
        start = item.start.clock
        until = MediaTime(item.end).clock
    }

    func parsed(in project: MediaProject) throws -> MediaGraphic {
        guard let a = start == place.clock ? place : MediaTime(position: start),
              let b = until == MediaTime(item.end).clock ? MediaTime(item.end) : MediaTime(position: until), b.cmTime > a.cmTime else {
            throw MediaProblem("\(item.name) needs a start and a later end.")
        }
        var next = item
        if a != place || b.cmTime != item.end { next.duration = MediaTime(b.cmTime - a.cmTime) }
        return project.placing(next, at: a, following: item.anchor)
    }
}

struct MediaGraphicsSheet: View {
    let studio: MediaStudio
    @Environment(\.dismiss) private var dismiss
    @ViewState private var rows: [GraphicRow]
    @ViewState private var shows: Bool
    @ViewState private var problem: String?
    @ViewState private var adding = false
    private let playhead: MediaTime

    init(studio: MediaStudio) {
        self.studio = studio
        _rows = ViewState(initialValue: studio.project.placedGraphics.reversed().map(GraphicRow.init))
        _shows = ViewState(initialValue: studio.project.settings.showsGraphics != false)
        playhead = studio.cutPosition ?? studio.selectedSpan?.start ?? .zero
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("GRAPHICS", systemImage: "square.2.layers.3d").font(Theme.mono(13, .bold)).foregroundStyle(Theme.phosphor)
                Spacer()
                Toggle("Show over the film", isOn: $shows).toggleStyle(.switch).controlSize(.mini).tint(Theme.phosphor)
                    .help("Also decides whether an export has them")
            }
            Text("ProRes 4444 movies with transparency, on the clock of the film. They cross cuts and stay in place when a take changes. The first one goes on top.")
                .foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                if rows.isEmpty {
                    Text("Add a movie, or ask the agent to design one and register it.").foregroundStyle(Theme.dim).frame(maxWidth: .infinity, minHeight: 150)
                }
                VStack(spacing: 8) { ForEach($rows) { $row in card($row) } }
            }
            .padding(9).frame(height: 300).background(Theme.background, in: RoundedRectangle(cornerRadius: 5))
            if let problem { Text(problem).foregroundStyle(Theme.amber).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button("+ Movie at \(playhead.clock)") { add() }.disabled(adding || studio.root == nil)
                if adding { ProgressView().controlSize(.mini) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") { apply() }.keyboardShortcut(.defaultAction).disabled(adding)
            }
        }
        .font(Theme.mono(11)).padding(22).frame(width: 640).background(Theme.panel)
        .onAppear { studio.playback.pause() }
    }

    private func card(_ row: Binding<GraphicRow>) -> some View {
        let item = row.wrappedValue.item
        let index = rows.firstIndex { $0.id == item.id } ?? 0
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                MediaIcon(item.hidden == true ? "eye.slash" : "eye", item.hidden == true ? "Show it" : "Hide it",
                          tint: item.hidden == true ? Theme.dim : Theme.phosphor) { row.wrappedValue.item.hidden = item.hidden == true ? nil : true }
                TextField(item.id, text: row.item.label)
                MediaIcon("arrow.up", "Bring forward") { rows.swapAt(index, index - 1) }.disabled(index == 0)
                MediaIcon("arrow.down", "Send backward") { rows.swapAt(index, index + 1) }.disabled(index + 1 >= rows.count)
                MediaIcon("minus.circle", "Take it off the film. The file stays.") { rows.removeAll { $0.id == item.id } }
            }
            HStack(spacing: 6) {
                TextField("Start", text: row.start).frame(width: 98)
                Image(systemName: "arrow.right").foregroundStyle(Theme.dim)
                TextField("End", text: row.until).frame(width: 98).help("Exclusive: the frame here no longer shows it")
                Menu(follows(item.anchor)) {
                    Button("The film") { row.wrappedValue.item.anchor = nil }
                    if !studio.project.lyrics.isEmpty {
                        Menu("A line") {
                            ForEach(studio.project.lyrics) { line in
                                Button(line.text) { row.wrappedValue.item.anchor = MediaAnchor(kind: .lyric, id: line.id) }
                            }
                        }
                    }
                    if !studio.project.shots.isEmpty {
                        Menu("A scene") {
                            ForEach(studio.project.shots) { shot in
                                Button("\(shot.code) · \(shot.title)") { row.wrappedValue.item.anchor = MediaAnchor(kind: .scene, id: shot.id) }
                            }
                        }
                    }
                }.menuStyle(.borderlessButton).fixedSize().help("What it moves with when the cut changes")
                Spacer(minLength: 0)
                Slider(value: row.item.opacity, in: 0...1).frame(width: 90).help("Opacity")
                Text("\(Int((item.opacity * 100).rounded()))%").frame(width: 38, alignment: .trailing)
            }
            HStack(spacing: 6) {
                Text(item.path).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.middle).help(item.path)
                Spacer(minLength: 0)
                if let marks = item.keyframes?.count { Text("\(marks) keyframes").foregroundStyle(Theme.dim) }
                if let versions = item.versions, !versions.isEmpty {
                    Menu("\(versions.count) earlier") {
                        ForEach(versions) { version in
                            Button("Go back to \((version.path as NSString).lastPathComponent)") { row.wrappedValue.item.restore(version) }
                        }
                    }.menuStyle(.borderlessButton).fixedSize()
                }
            }.font(Theme.mono(10))
            if let warning = warning(item) {
                Text(warning).font(Theme.mono(10)).foregroundStyle(Theme.amber).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(9).background(Theme.raised, in: RoundedRectangle(cornerRadius: 5))
    }

    private func follows(_ anchor: MediaAnchor?) -> String {
        guard let anchor else { return "Follows the film" }
        switch anchor.kind {
        case .lyric: return "Follows \(studio.project.lyrics.first { $0.id == anchor.id }.map { "“\($0.text.prefix(18))”" } ?? "a lost line")"
        case .scene:
            let shot = studio.project.shots.first { $0.id == anchor.id } ?? studio.project.shots.first { $0.ancestors?.contains(anchor.id) == true }
            return "Follows \(shot?.code ?? "a lost scene")"
        }
    }

    private func warning(_ item: MediaGraphic) -> String? {
        if let root = studio.root, MediaFiles.resolve(item.path, in: root) == nil { return "The file is missing, so the film leaves it out." }
        if let anchor = item.anchor, studio.project.origin(of: anchor) == nil { return studio.lostAnchorWarning(item) }
        return nil
    }

    private func add() {
        guard let root = studio.root else { return }
        let panel = NSOpenPanel()
        panel.directoryURL = root
        panel.allowedContentTypes = [.quickTimeMovie]
        panel.message = "Choose a ProRes 4444 movie with transparency inside this project."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let path = studio.relativePath(of: url, in: root) else {
            problem = "Choose a regular file inside this project."
            return
        }
        adding = true
        problem = nil
        Task {
            defer { adding = false }
            do { rows.insert(GraphicRow(try await MediaGraphic.load(path, in: root, at: playhead)), at: 0) }
            catch { problem = error.localizedDescription }
        }
    }

    private func apply() {
        do {
            var settings = studio.project.settings
            if shows != (settings.showsGraphics != false) { settings.showsGraphics = shows ? nil : false }
            let project = studio.project
            // The list goes from the top to the bottom. Keep the layers when the order is the same.
            var graphics = try rows.reversed().map { try $0.parsed(in: project) }
            if !zip(graphics, graphics.dropFirst()).allSatisfy({ $0.layer <= $1.layer }) {
                for i in graphics.indices { graphics[i].layer = i }
            }
            try studio.configure(settings, lyrics: project.lyrics, graphics: graphics)
            dismiss()
        } catch { problem = error.localizedDescription }
    }
}

/// What to see over the picture. Only the switches of the film change an export.
struct MediaLayersMenu: View {
    let studio: MediaStudio
    @Bindable var playback: MediaPlayback
    @Binding var guides: Bool

    var body: some View {
        let clean = playback.showsClean
        Menu {
            Toggle("Clean picture, to compare", isOn: $playback.showsClean).disabled(playback.preview?.clean == nil)
            Toggle("Safe areas", isOn: $guides)
            Divider()
            Toggle("Graphics in the film", isOn: Binding(get: { studio.project.settings.showsGraphics != false }, set: { studio.show(graphics: $0) }))
                .disabled(studio.project.graphics.isEmpty)
            Toggle("Captions in the film", isOn: Binding(get: { studio.project.settings.showsLyrics != false }, set: { studio.show(lyrics: $0) }))
                .disabled(studio.project.lyrics.isEmpty)
            Divider()
            Button("Graphics…") { studio.showsGraphics = true }
        } label: {
            Image(systemName: clean ? "square.3.layers.3d.slash" : "square.2.layers.3d")
                .foregroundStyle(clean ? Theme.amber : guides ? Theme.phosphor : Theme.dim).frame(width: 26, height: 26)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help(clean ? "Showing the picture without graphics or captions" : "Graphics, captions, clean picture and safe areas")
    }
}

/// Action and title safe areas, over the picture and never over the bars around it.
struct MediaSafeAreas: View {
    var body: some View {
        GeometryReader { geo in
            let height = min(geo.size.height, geo.size.width * 9 / 16), width = height * 16 / 9
            ZStack {
                Rectangle().strokeBorder(.white.opacity(0.7), lineWidth: 1).frame(width: width * 0.93, height: height * 0.93)
                Rectangle().strokeBorder(Theme.amber.opacity(0.8), style: StrokeStyle(lineWidth: 1, dash: [5, 3])).frame(width: width * 0.9, height: height * 0.9)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .allowsHitTesting(false).accessibilityLabel("Action and title safe areas")
    }
}
