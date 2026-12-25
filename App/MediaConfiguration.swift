import CoreMedia
import ShepherdrCore
import SwiftUI

/// Keep editing text separate from the document until Apply. Preserve original rational
/// ticks when the director only edits wording, even if the displayed clock was rounded.
struct LyricRow: Identifiable {
    let line: MediaLyric
    var id: String { line.id }
    var start: String
    var until: String
    var text: String
    var position: MediaSettings.LyricPosition?

    init(_ line: MediaLyric) {
        self.line = line
        start = line.start.clock
        until = MediaTime(line.end).clock
        text = line.text
        position = line.position
    }

    func parsed() throws -> MediaLyric {
        guard let a = start == line.start.clock ? line.start : MediaTime(position: start),
              let b = until == MediaTime(line.end).clock ? MediaTime(line.end) : MediaTime(position: until),
              b.cmTime > a.cmTime else { throw MediaProblem("The lyric starting at \(start) needs a later end time.") }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MediaProblem("Write a line at \(a.clock) or remove the empty row.")
        }
        let length = a == line.start && b.cmTime == line.end ? line.duration : MediaTime(b.cmTime - a.cmTime)
        var next = MediaLyric(id: id, start: a, duration: length, text: text, words: line.words, position: position)
        next.dropLostWords()
        return next
    }
}

struct MediaConfiguration: View {
    let studio: MediaStudio
    @Environment(\.dismiss) private var dismiss
    @ViewState private var settings: MediaSettings
    @ViewState private var rows: [LyricRow]
    @ViewState private var problem: String?
    @FocusState private var focus: String?
    private let start: MediaTime

    init(studio: MediaStudio) {
        self.studio = studio
        _settings = ViewState(initialValue: studio.project.settings)
        _rows = ViewState(initialValue: studio.project.lyrics.map(LyricRow.init))
        start = studio.cutPosition ?? studio.selectedSpan?.start ?? .zero
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Label("STORYBOARD.JSON", systemImage: "doc.badge.gearshape")
                    .font(Theme.mono(13, .bold)).foregroundStyle(Theme.phosphor)
                Spacer()
                if let root = studio.root, studio.hasStoryboard {
                    Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([root.appendingPathComponent(MediaRepository.path)]) }
                        .buttonStyle(.plain).foregroundStyle(Theme.cyan)
                }
            }
            TextField("Project title", text: $settings.title).font(Theme.mono(15, .medium))
            Picker("Playback", selection: $settings.playback) {
                Text("Video").tag(MediaSettings.Playback.video)
                Text("Presentation").tag(MediaSettings.Playback.presentation)
            }.pickerStyle(.segmented)
            Text(settings.playback == .presentation
                 ? "Wait after each scene. Use Auto in a scene to keep playing. Export one HTML file, a presentation folder or a continuous MP4."
                 : "Play the whole cut continuously. Export a single MP4.")
                .fixedSize(horizontal: false, vertical: true).foregroundStyle(Theme.dim)
            Picker("End of cut", selection: $settings.durationPolicy) {
                Text("Keep the longer track").tag(MediaSettings.DurationPolicy.longest)
                Text("Stop with the picture").tag(MediaSettings.DurationPolicy.picture)
            }
            Picker("Frame rate", selection: Binding(get: { MediaClock.name(of: settings.frame) }, set: { name in
                let frame = MediaClock.rates.first { $0.name == name }?.frame
                settings.frameDuration = frame == MediaClock.default ? nil : frame
            })) {
                ForEach(MediaClock.rates, id: \.name) { Text("\($0.name) fps").tag($0.name) }
            }.help("Of the film: preview, frame steps and export")
            if settings.durationPolicy == .longest {
                Text("Extra music plays over black. Extra picture continues after the song.").foregroundStyle(Theme.dim)
            }
            Divider()
            HStack {
                Text("LYRICS & CAPTIONS").font(Theme.mono(11, .bold)).foregroundStyle(Theme.cyan)
                Spacer()
                Toggle("Show", isOn: Binding(get: { settings.showsLyrics != false }, set: { settings.showsLyrics = $0 ? nil : false }))
                    .toggleStyle(.switch).controlSize(.mini).tint(Theme.phosphor).help("Also decides whether an export has them")
                Picker("Position", selection: $settings.lyricPosition) {
                    ForEach(MediaSettings.LyricPosition.allCases, id: \.self) { position in
                        Text(position.rawValue.capitalized).tag(position)
                    }
                }.frame(width: 174)
            }
            Text("Enter start and end on the final cut in mm:ss.sss or ticks/scale. Lines may cross scenes.").foregroundStyle(Theme.dim)
                .fixedSize(horizontal: false, vertical: true)
            lines
            if let problem { Text(problem).foregroundStyle(Theme.amber).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button("+ Line at \(start.clock)") { insert(at: start) }
                if !rows.isEmpty {
                    Button("+ Append") {
                        insert(at: MediaTime(rows.compactMap { try? $0.parsed().end }.max() ?? .zero))
                    }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") { apply() }.keyboardShortcut(.defaultAction)
            }
        }
        .font(Theme.mono(11)).padding(22).frame(width: 612).background(Theme.panel)
        .onAppear { studio.playback.pause() }
    }

    private var lines: some View {
        ScrollViewReader { reader in
            ScrollView {
                if rows.isEmpty {
                    Text("Add a line to the scene and the final cut.").foregroundStyle(Theme.dim)
                        .frame(maxWidth: .infinity, minHeight: 116)
                }
                LazyVStack(spacing: 7) {
                    ForEach($rows) { $row in
                        HStack(spacing: 6) {
                            TextField("Start", text: $row.start).frame(width: 98)
                            Image(systemName: "arrow.right").foregroundStyle(Theme.dim)
                            TextField("End", text: $row.until).frame(width: 98)
                            TextField("On-screen line", text: $row.text).focused($focus, equals: row.id)
                            if let words = row.line.words?.count {
                                Image(systemName: "highlighter").foregroundStyle(Theme.amber).help("\(words) words light up at their moment")
                            }
                            Menu {
                                Button("Where the others go") { row.position = nil }
                                ForEach(MediaSettings.LyricPosition.allCases, id: \.self) { place in
                                    Button(place.rawValue.capitalized) { row.position = place }
                                }
                            } label: { Image(systemName: "arrow.up.and.down.text.horizontal") }
                                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                                .help("Position of this line · \(row.position?.rawValue ?? "as the others")")
                            MediaIcon("minus.circle", "Remove this line") {
                                let id = row.id
                                rows.removeAll { $0.id == id }
                            }
                        }.id(row.id)
                    }
                }
            }
            .padding(9).frame(height: 154).background(Theme.background, in: RoundedRectangle(cornerRadius: 5))
            .onChange(of: rows.count) {
                if let focus { reader.scrollTo(focus, anchor: .center) }
            }
        }
    }

    private func insert(at time: MediaTime) {
        let next = rows.compactMap { try? $0.parsed().start.cmTime }.filter { $0 > time.cmTime }.min()
        let end = time.cmTime + CMTime(value: 2, timescale: 1)
        let line = MediaLyric(start: time, duration: MediaTime(min(next ?? end, end) - time.cmTime), text: "")
        let index = rows.firstIndex { (try? $0.parsed().start.cmTime) ?? .zero > time.cmTime } ?? rows.count
        rows.insert(LyricRow(line), at: index)
        focus = line.id
    }

    private func apply() {
        do {
            let lyrics = try rows.map { try $0.parsed() }.sorted { $0.start.cmTime < $1.start.cmTime }
            for (a, b) in zip(lyrics, lyrics.dropFirst()) where b.start.cmTime < a.end {
                throw MediaProblem("The lines at \(a.start.clock) and \(b.start.clock) overlap.")
            }
            settings.title = settings.title.trimmingCharacters(in: .whitespacesAndNewlines)
            try studio.configure(settings, lyrics: lyrics)
            dismiss()
        } catch { problem = error.localizedDescription }
    }
}
