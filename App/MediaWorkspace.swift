import AVFoundation
import SwiftUI
import ShepherdrCore

/// Lives in the session's right panel. The terminal and its input stay mounted
/// in SessionView while the director moves among scenes, preview, files and web.
struct MediaWorkArea: View {
    let model: AppModel
    @Bindable var studio: MediaStudio
    let workspace: SessionWorkspace
    @ViewState private var showsWarnings = false
    @ViewState private var toolTarget: MediaRecipient?
    @ViewState private var dropTarget = false
    @ViewState private var showsBatch = false

    private var hasContent: Bool {
        !studio.project.shots.isEmpty || studio.playback.a != nil || studio.review != nil || studio.proposal != nil || studio.hasCut
    }
    private var inspecting: Bool { hasContent && studio.showsInspector }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if let problem = studio.diskProblem { changed(problem) }
            if studio.isSending {
                HStack {
                    Text("Batch queued for \(studio.recipient?.name ?? "agent") · sends when ready")
                        .font(Theme.mono(10)).foregroundStyle(Theme.amber).lineLimit(1)
                    Spacer()
                    Button("STOP SENDING") { studio.cancelPendingReviews() }
                        .buttonStyle(ConsoleButtonStyle(compact: true)).disabled(studio.busy != nil)
                }.padding(8).background(Theme.raised)
            }
            editor
            if let busy = studio.busy {
                HStack {
                    ProgressView().controlSize(.mini)
                    Text(busy)
                    if studio.canCancel { Button("Cancel") { studio.cancelJob() }.controlSize(.small) }
                }
                    .font(Theme.mono(11)).frame(maxWidth: .infinity).padding(6).background(Theme.raised)
            } else if let problem = studio.problem {
                banner(problem, error: true)
            } else if let issue = studio.playback.playbackIssue {
                banner(issue, error: true)
            } else if let message = studio.message {
                banner(message, error: false)
            }
        }
        .background(Theme.background)
        .overlay { if dropTarget { RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.phosphor, lineWidth: 2) } }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, url.isFileURL else { return false }
            model.openMedia(url)
            return true
        } isTargeted: { dropTarget = $0 }
        .sheet(item: $toolTarget) { target in
            MediaToolsSheet(model: model, studio: studio, target: target)
        }
        .sheet(isPresented: $studio.showsConfiguration) { MediaConfiguration(studio: studio) }
        .sheet(isPresented: $studio.showsGraphics) { MediaGraphicsSheet(studio: studio) }
        .sheet(item: $studio.editingShot) { shot in
            MediaShotEditor(studio: studio, original: shot)
        }
        .sheet(item: $studio.dividing) { scene in
            MediaSplitSheet(studio: studio, scene: scene)
        }
        .sheet(item: $studio.noteDraft) { draft in
            MediaReviewSheet(model: model, studio: studio, draft: draft)
        }
        .sheet(isPresented: $showsBatch) {
            MediaBatchSheet(model: model, studio: studio)
        }
        .sheet(isPresented: $studio.showsHistory) { MediaHistorySheet(studio: studio) }
        .task { await studio.monitor() }
        .onChange(of: studio.documentRequest, initial: true) {
            guard let url = studio.documentRequest else { return }
            studio.documentRequest = nil
            workspace.files.open(url)
        }
        .onAppear { studio.navigate(to: .storyboard, in: workspace) }
        .onChange(of: studio.project.shots.first?.id) { showFirst() }
        .onChange(of: studio.busy) { if studio.busy == nil { showFirst() } }
        .onChange(of: studio.showsLibrary) { studio.search = "" }
        .onDisappear {
            studio.playback.pause()
            studio.search = ""
        }
    }

    /// A storyboard that just got its first scene has nothing on screen yet.
    private func showFirst() {
        guard studio.surface == .storyboard, studio.busy == nil, studio.review == nil, studio.proposal == nil else { return }
        studio.showCurrent()
    }

    private var toolbar: some View {
        HStack(spacing: 4) {
            MediaIcon("photo.stack", "Library", tint: studio.showsLibrary ? Theme.phosphor : Theme.cyan) { studio.showsLibrary.toggle() }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 7) {
                    Text(studio.project.settings.title)
                        .font(Theme.mono(11, .bold)).foregroundStyle(Theme.text)
                    Text(headerState).font(Theme.mono(10)).foregroundStyle(studio.isDirty ? Theme.amber : Theme.dim)
                }.fixedSize()
                Text(headerState).font(Theme.mono(10)).foregroundStyle(studio.isDirty ? Theme.amber : Theme.dim).fixedSize()
                Color.clear.frame(width: 0, height: 0)
            }.frame(maxWidth: .infinity, alignment: .leading).layoutPriority(-1)
            if !studio.warnings.isEmpty {
                MediaIcon("exclamationmark.triangle", "Draft and import warnings", tint: Theme.amber) { showsWarnings.toggle() }
                    .popover(isPresented: $showsWarnings) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                ForEach(studio.warnings.indices, id: \.self) { i in
                                    Text(studio.warnings[i]).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                }
                            }.font(Theme.mono(11)).padding(16)
                        }.frame(width: 380, height: 300).background(Theme.panel)
                    }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 2) {
                    MediaIcon("slider.horizontal.3", "Storyboard, lyrics and presentation settings", tint: Theme.cyan) {
                        studio.showsConfiguration = true
                    }
                    MediaIcon("wand.and.stars", "Generation tools", tint: Theme.lilac) { tools() }
                        .disabled(model.mediaRecipient(for: studio) == nil)
                    MediaIcon("clock.arrow.circlepath", "Versions of this storyboard", tint: Theme.cyan) { studio.showsHistory = true }
                        .disabled(studio.history == nil)
                    MediaIcon("arrow.uturn.backward", "Undo cut edit") { studio.undo() }.disabled(!studio.canUndo)
                    MediaIcon("arrow.uturn.forward", "Redo cut edit") { studio.redo() }.disabled(!studio.canRedo)
                }.fixedSize()
                Color.clear.frame(width: 0, height: 0)
            }
            Menu {
                Button("Storyboard Settings…") { studio.showsConfiguration = true }
                Button("Graphics…") { studio.showsGraphics = true }
                Button("Generation Tools…") { tools() }.disabled(model.mediaRecipient(for: studio) == nil)
                Button("Versions…") { studio.showsHistory = true }.disabled(studio.history == nil)
                Button("Add Scene…") { studio.addPlaceholder() }
                Button("Undo Cut Edit") { studio.undo() }.disabled(!studio.canUndo)
                Button("Redo Cut Edit") { studio.redo() }.disabled(!studio.canRedo)
                Button("Refresh Files and Replies") { studio.refresh() }
                Divider()
                if studio.project.settings.playback == .presentation {
                    Button("Export Single HTML…") { studio.exportDraft(presentation: .singleHTML) }.disabled(!studio.canExport)
                    Button("Export Presentation Folder…") { studio.exportDraft(presentation: .folder) }.disabled(!studio.canExport)
                }
                Button("Export Continuous MP4…") { studio.exportDraft() }.disabled(!studio.canExport)
            } label: {
                Image(systemName: "ellipsis.circle").frame(width: 22, height: 23)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Storyboard actions and export")
            // Only the first storyboard needs a decision. After that every edit saves itself.
            if !studio.hasStoryboard, studio.hasCut {
                Button("SAVE") { studio.save() }
                    .buttonStyle(ConsoleButtonStyle(tint: Theme.amber, compact: true))
                    .fixedSize().disabled(!studio.canSave).help("Create storyboard.json (⌘S)")
            }
            Button {
                studio.playback.pause()
                showsBatch = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "paperplane")
                    Text("SEND \(studio.batchCount)")
                }
            }
            .buttonStyle(ConsoleButtonStyle(tint: studio.batchCount == 0 ? Theme.dim : Theme.phosphor,
                                            prominent: studio.batchCount > 0, compact: true))
            .fixedSize().disabled(studio.batchCount == 0).help("Send the new reviews and approved scenes to the agent")
            if hasContent {
                MediaIcon("sidebar.right", "Toggle scene details and reviews", tint: inspecting ? Theme.phosphor : Theme.dim) {
                    studio.showsInspector.toggle()
                }
            }
        }
        .lineLimit(1).padding(.horizontal, 7).frame(height: 35).background(Theme.panel)
        .disabled(studio.busy != nil)
    }

    private func tools() {
        studio.playback.pause()
        toolTarget = model.mediaRecipient(for: studio)
    }

    private var headerState: String {
        if studio.previous != nil { return "Previous edit" }
        if studio.playback.isCut && studio.playback.stale { return studio.playback.building ? "Building…" : "Stale draft" }
        if studio.isDirty { return studio.hasStoryboard ? "Saving…" : "Unsaved" }
        if studio.playback.isCut { return studio.isolatesScene ? "Scene" : "Saved" }
        if studio.surface == .source { return "SOURCE" }
        if let revision = studio.revision { return "Saved · \(revision.prefix(7))" }
        return "In memory"
    }

    private func changed(_ problem: String) -> some View {
        HStack {
            Text(problem).font(Theme.mono(11)).foregroundStyle(Theme.amber).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("RESTORE FILE") { studio.rewriteStoryboard() }
                .buttonStyle(ConsoleButtonStyle(tint: Theme.amber, compact: true)).disabled(studio.busy != nil)
                .help("Write the version on screen to storyboard.json. The broken file is kept with the history.")
        }.padding(9).background(Theme.amber.opacity(0.08))
    }

    private var editor: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let railWidth = studio.showsLibrary ? min(235, max(120, width * 0.29)) : 0
            let sideBySide = width - railWidth >= 476
            let infoWidth = min(290, max(222, width * 0.32))
            HStack(spacing: 0) {
                if studio.showsLibrary {
                    MediaSidebar(studio: studio).frame(width: railWidth).clipped()
                    Divider()
                }
                VStack(spacing: 0) {
                    if studio.surface == .storyboard && studio.project.shots.isEmpty {
                        MediaBoard(model: model, studio: studio) { studio.showsLibrary = true }.disabled(studio.busy != nil)
                    } else {
                        MediaViewer(studio: studio, playback: studio.playback)
                            .disabled(studio.busy != nil).clipped()
                    }
                    if studio.hasCut {
                        MediaFilmstrip(studio: studio, small: geo.size.height < 500 || (inspecting && !sideBySide))
                    }
                    if inspecting && !sideBySide {
                        Divider()
                        MediaInspector(model: model, studio: studio).frame(height: min(280, geo.size.height * 0.4))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                if inspecting && sideBySide {
                    Divider()
                    MediaInspector(model: model, studio: studio).frame(width: infoWidth)
                }
            }
        }
    }

    private func banner(_ text: String, error: Bool) -> some View {
        HStack {
            Text(text).font(Theme.mono(10.5)).foregroundStyle(error ? Theme.amber : Theme.phosphor)
                .lineLimit(3).textSelection(.enabled)
            Spacer()
            MediaIcon("xmark", "Dismiss") {
                studio.problem = nil
                studio.message = nil
                studio.playback.playbackIssue = nil
            }
        }
        .padding(.horizontal, 12).background(Theme.raised)
    }
}

private struct MediaFilmstrip: View {
    let studio: MediaStudio
    let small: Bool
    private var playback: MediaPlayback { studio.playback }
    @ViewState private var zoom: Double = 1
    @ViewState private var bed = [Float]()
    @ViewState private var bedDuration = 0.0
    private var cutSeconds: Double {
        if studio.surface == .finalCut, !playback.stale, let preview = playback.preview {
            return preview.duration.seconds
        }
        let picture = studio.timeline.duration.seconds
        return studio.project.settings.durationPolicy == .longest || picture == 0 ? max(picture, bedDuration) : picture
    }
    private var tail: Double { max(0, cutSeconds - studio.timeline.duration.seconds) }
    private var onTail: Bool {
        studio.surface == .finalCut && tail > 0 && playback.current.cmTime >= studio.timeline.duration.cmTime
    }

    var body: some View {
        let active = studio.activeSpan?.id
        let cues = Dictionary(grouping: studio.timelineCues, by: \.sceneID)
        let track = studio.project.soundtrack
        VStack(alignment: .leading, spacing: 6) {
            header
            GeometryReader { geo in
                let seconds = cutSeconds
                let available = geo.size.width - Double(max(0, studio.project.shots.count - 1)) * 3
                let scale = max(31, available / max(0.01, seconds)) * zoom
                if studio.timeline.spans.isEmpty {
                    MediaWaveform(peaks: bed, progress: playback.isCut ? playback.current.seconds / max(bedDuration, 0.01) : -1)
                        .contentShape(Rectangle())
                        .onTapGesture { location in
                            studio.showCut(at: MediaTime(seconds: bedDuration * location.x / max(1, geo.size.width)))
                        }
                } else {
                    ScrollViewReader { reader in
                        ScrollView(.horizontal) {
                            LazyHStack(spacing: 3) {
                                ForEach(studio.timeline.spans) { span in
                                    cell(span, active: span.id == active, scale: scale, cues: (cues[span.id] ?? []).map(\.cue))
                                }
                                if tail > 0 { musicTail(scale: scale).id("tail/") }
                            }
                        }
                        .scrollIndicators(.hidden)
                        .onChange(of: onTail) { if onTail { reader.scrollTo("tail/") } }
                        .onChange(of: active, initial: true) { if let active { reader.scrollTo(active) } }
                    }
                }
            }
            .frame(height: small ? 40 : track == nil ? 67 : 88)
            .onWheel { studio.playback.step(frames: $0) }
        }
        .padding(.horizontal, 12).padding(.top, 5).padding(.bottom, 10)
        .background(Theme.raised.opacity(0.5))
        .disabled(studio.busy != nil)
        .onChange(of: playback.stale ? nil : active, initial: true) { studio.followPlayhead() }
        .task(id: "\(studio.assetGeneration)-\(track?.id ?? "")-\(track?.sha256 ?? "")-\(track?.inPoint.seconds ?? 0)") {
            bed = []
            bedDuration = 0
            guard let track, let root = studio.root, let url = try? await MediaFiles.verified(track, in: root),
                  let length = try? await MediaFiles.avAsset(url).load(.duration), length.isNumeric, length > .zero,
                  !Task.isCancelled else { return }
            bedDuration = max(0, length.seconds - track.inPoint.seconds)
            guard bedDuration > 0, let samples = try? await MediaSamples.waveform(url, bins: 8192), !Task.isCancelled else { return }
            bed = MediaSource.displayPeaks(Array(samples.dropFirst(Int(Double(samples.count) * track.inPoint.seconds / length.seconds))))
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            if !studio.project.shots.isEmpty {
                Picker("Play", selection: Binding(get: { studio.isolatesScene }, set: { studio.isolateScene($0) })) {
                    Text("All").tag(false)
                    Text("Scene").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().controlSize(.mini).fixedSize()
                .help("Play the whole cut or loop through one scene at a time")
            }
            Text(MediaTime(seconds: cutSeconds).clock)
                .foregroundStyle(Theme.text).fixedSize()
            if studio.project.unpinnedCount > 0 {
                Button("PIN \(studio.project.unpinnedCount)") { studio.pinCut() }
                    .buttonStyle(ConsoleButtonStyle(tint: Theme.amber, compact: true)).fixedSize()
                    .help("These inputs follow paths. Pin their SHA-256 revisions without changing the files.")
            } else {
                Image(systemName: "lock.fill").foregroundStyle(Theme.dim).help("Selected inputs are pinned to revisions")
            }
            if studio.canSplitHere {
                ViewThatFits(in: .horizontal) {
                    Button("SPLIT HERE") { studio.splitHere() }.buttonStyle(ConsoleButtonStyle(compact: true)).fixedSize()
                    MediaIcon("scissors", "Split here", tint: Theme.phosphor) { studio.splitHere() }
                }
            }
            Spacer(minLength: 0)
            if let bed = studio.project.soundtrack {
                Button {
                    if studio.hasMusicHere { studio.showSource(soundtrack: true) }
                    else { studio.inspect(bed) }
                } label: {
                    Label(bed.name, systemImage: "waveform").lineLimit(1).truncationMode(.middle)
                }.buttonStyle(.plain).foregroundStyle(Theme.cyan)
                    .help(studio.hasMusicHere ? "Inspect the soundtrack at the playhead" : "Inspect the soundtrack")
                MediaIcon("xmark", "Remove soundtrack") { studio.removeSoundtrack() }
            } else {
                // The first thing to go in a narrow panel.
                ViewThatFits(in: .horizontal) {
                    Text("Clip audio").foregroundStyle(Theme.dim)
                    Color.clear.frame(width: 0, height: 1)
                }
            }
            if !studio.project.shots.isEmpty {
                MediaIcon("plus", "Add scene") { studio.addPlaceholder() }.disabled(studio.requestedStoryboard)
                MediaIcon("minus.magnifyingglass", "Zoom out") { zoom /= 2 }.disabled(zoom <= 0.5)
                MediaIcon("plus.magnifyingglass", "Zoom in") { zoom *= 2 }.disabled(zoom >= 8)
            }
        }.font(Theme.mono(10)).lineLimit(1).frame(height: 23)
    }

    private func musicTail(scale: Double) -> some View {
        let start = studio.timeline.duration.seconds
        let width = min(1400, max(64, tail * scale))
        let lo = Int(min(Double(bed.count), Double(bed.count) * start / max(0.001, bedDuration)))
        let progress = onTail ? (playback.current.seconds - start) / max(0.001, tail) : -1
        return VStack(spacing: 3) {
            Label("Audio only · \(MediaTime(seconds: tail).length)", systemImage: "waveform")
                .lineLimit(1).font(Theme.mono(10)).foregroundStyle(Theme.cyan)
                .frame(maxWidth: .infinity, maxHeight: .infinity).background(.black)
            if !small { MediaWaveform(peaks: Array(bed.dropFirst(lo)), progress: progress).frame(height: 19) }
        }
        .frame(width: width)
        .overlay(alignment: .leading) {
            if progress >= 0 { Rectangle().fill(Theme.amber).frame(width: 2).offset(x: width * progress) }
        }
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(onTail ? Theme.phosphor : Theme.line))
        .contentShape(Rectangle())
        .onTapGesture { location in
            let first = MediaClock.snap(studio.timeline.duration.cmTime, to: studio.project.settings.frame, up: true)
            let point = MediaTime(seconds: start + tail * location.x / width)
            studio.showCut(at: MediaTime(max(first, point.cmTime)))
        }
        .help("The picture ends at \(studio.timeline.duration.clock). Review the rest of the soundtrack over black.")
    }

    private func cell(_ span: MediaTimeline.Span, active: Bool, scale: Double, cues: [MediaStudio.Cue]) -> some View {
        let shot = span.shot
        let width = min(1400, max(52, shot.duration.seconds * scale))
        let take = shot.picture
        let beside = studio.comparison?.b.sceneID == shot.id
        let graphics = studio.project.placedGraphics, showsGraphics = studio.project.settings.showsGraphics != false
        let progress = active && studio.cutPosition != nil ? (studio.scenePosition?.seconds ?? 0) / shot.duration.seconds : -1
        return VStack(spacing: 3) {
            ZStack(alignment: .bottomLeading) {
                if let card = shot.visibleCard {
                    Color.black.overlay {
                        Text(card).font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
                            .minimumScaleFactor(0.75).lineLimit(2).padding(.bottom, 14).padding(.horizontal, 4)
                    }
                } else {
                    MediaPoster(root: studio.root, path: take?.path, time: take?.inPoint ?? .zero, generation: studio.assetGeneration)
                }
                HStack(spacing: 4) {
                    Text(shot.code).lineLimit(1)
                    if studio.isApproved(shot) { Image(systemName: "wand.and.stars").foregroundStyle(Theme.lilac).help("Approved to generate") }
                    else if shot.generation?.isRunning == true { Image(systemName: "hourglass").foregroundStyle(Theme.lilac).help("Sent to generate") }
                    if width > 78, shot.lipSync == true { Image(systemName: "mouth").help("Lip sync") }
                    if studio.project.settings.playback == .presentation, shot.advance != .auto { Image(systemName: "pause.fill") }
                    if width > 78, shot.clipAudio == .mute { Image(systemName: "speaker.slash") }
                    if width > 90, !(shot.effects ?? []).isEmpty { Image(systemName: "camera.filters") }
                    if width > 116 {
                        Spacer(minLength: 0)
                        Text(shot.duration.length).foregroundStyle(Theme.dim)
                    }
                }
                .font(Theme.mono(9.5, .medium)).padding(5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.black.opacity(0.75)).foregroundStyle(active ? Theme.phosphor : Theme.text)
            }
            .overlay(alignment: .topLeading) {
                ForEach(studio.project.lyrics.compactMap { $0.within(span) }) { line in
                    Capsule().fill(Theme.lilac)
                        .frame(width: max(1, width * line.duration.seconds / shot.duration.seconds), height: 3)
                        .offset(x: width * line.start.seconds / shot.duration.seconds, y: 3)
                        .help(line.text)
                }
                ForEach(graphics.compactMap { $0.within(span) }) { item in
                    Capsule().fill(Theme.amber.opacity(item.hidden == true || !showsGraphics ? 0.35 : 1))
                        .frame(width: max(1, width * item.duration.seconds / shot.duration.seconds), height: 3)
                        .offset(x: width * item.start.seconds / shot.duration.seconds, y: 8)
                        .help("Graphic · \(item.name)")
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(active ? Theme.phosphor : beside ? Theme.cyan : Theme.line, lineWidth: active || beside ? 2 : 1))
            if studio.project.soundtrack != nil && !small {
                sound(in: span, width: width).frame(height: 19)
            }
        }
        .frame(width: width)
        .overlay(alignment: .leading) {
            if progress >= 0 { Rectangle().fill(Theme.amber).frame(width: 2).offset(x: width * progress) }
        }
        .contentShape(Rectangle())
        .onTapGesture { location in
            let time = MediaTime(seconds: span.start.seconds + shot.duration.seconds * location.x / width)
            studio.choose(span, near: time)
        }
        .overlay(alignment: .topLeading) {
            ForEach(cues) { cue in
                Button { studio.focusReview(cue.note) } label: {
                    MediaReviewMark(note: cue.note, exact: cue.exact, tint: studio.tint(of: cue.note)).frame(width: 15, height: 15).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .offset(x: max(0, min(width - 15, width * (cue.time.seconds - span.start.seconds) / shot.duration.seconds - 7.5)), y: 5)
                .help("\(cue.note.stage.label) · \(cue.note.text)")
                .accessibilityLabel("Open review: \(cue.note.text)")
            }
        }
        .draggable("shepherdr-shot/\(shot.id)")
        .dropDestination(for: String.self) { payload, _ in
            let shots = studio.project.shots
            guard let token = payload.first, let item = shots.first(where: { token == "shepherdr-shot/\($0.id)" }),
                  let index = shots.firstIndex(where: { $0.id == shot.id }) else { return false }
            studio.move(item.id, to: index)
            return true
        }
        .contextMenu { menu(for: shot) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Go to \(shot.title) at \(span.start.clock)")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { studio.choose(span) }
        .help("\(span.start.clock) · \(shot.title) · \(shot.duration.length)")
        .id(span.id)
    }

    @ViewBuilder private func menu(for shot: MediaShot) -> some View {
        let index = studio.project.shots.firstIndex { $0.id == shot.id } ?? 0
        Button("Add Review…") { studio.reviewScene(shot) }
        if studio.project.shots.count > 1 {
            Menu("Compare with") { SceneComparisons(studio: studio, scene: shot) }
        }
        Divider()
        Button("Edit Scene…") { studio.editingShot = shot }
        Button("Set Concept…") { studio.chooseReferences(for: shot, as: .concept) }
        Button("Link Files…") { studio.chooseReferences(for: shot) }
        Button("Split Scene…") { studio.dividing = shot }
        Divider()
        Button("Move Earlier") { studio.move(shot.id, to: index - 1) }.disabled(index == 0)
        Button("Move Later") { studio.move(shot.id, to: index + 1) }.disabled(index + 1 >= studio.project.shots.count)
        Button("Remove from Cut", role: .destructive) { studio.remove(shot.id) }
    }

    private func sound(in span: MediaTimeline.Span, width: CGFloat) -> some View {
        let count = Double(bed.count)
        let unit = count / max(0.001, bedDuration)
        let lo = Int(min(count, span.start.seconds * unit))
        let hi = Int(min(count, span.end.seconds * unit))
        let fraction = max(0, min(1, (bedDuration - span.start.seconds) / span.shot.duration.seconds))
        return MediaWaveform(peaks: Array(bed[lo..<hi]), progress: -1)
            .frame(width: width * fraction).frame(width: width, alignment: .leading)
            .background(Theme.cyan.opacity(0.07), in: RoundedRectangle(cornerRadius: 2))
    }
}

/// A folder can be inspected without an agent. Authoring starts in a real
/// session, and the editor opens only after the storyboard passes validation.
struct StoryboardSetup: View {
    let model: AppModel
    let opening: StoryboardOpening
    @Bindable var studio: MediaStudio
    @ViewState private var preview: BrowserTab?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: opening.inspectOnly ? "photo.stack" : "rectangle.grid.2x2")
                    .foregroundStyle(Theme.cyan)
                Text(opening.inspectOnly ? "INSPECT MEDIA" : "PREPARE STORYBOARD")
                    .font(Theme.mono(11, .bold)).foregroundStyle(Theme.text)
                Text(opening.root.lastPathComponent).font(Theme.mono(11)).foregroundStyle(Theme.dim)
                    .lineLimit(1).truncationMode(.middle).help(opening.root.path)
                Spacer()
                Button(opening.inspectOnly ? "Done" : (studio.requestedStoryboard ? "Back to session" : "Cancel")) {
                    model.closeStoryboardSetup()
                }
                .keyboardShortcut(.cancelAction).disabled(studio.busy != nil)
            }.padding(14).background(Theme.panel)
            Divider()
            if let busy = studio.busy {
                waiting(busy)
            } else if opening.inspectOnly {
                HStack(spacing: 0) {
                    MediaSidebar(studio: studio, inspecting: true).frame(width: 220)
                    Divider()
                    if let tab = preview, let document = tab.document {
                        MarkdownPane(tab: tab, document: document, close: { preview = nil }) { url, external in
                            if !external, studio.inspectProjectLink(url) { return }
                            if url.isFileURL, LocalPage(url) == nil {
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            } else {
                                BrowserTab.openOutside(url)
                            }
                        }.id(tab.id)
                    } else {
                        MediaViewer(studio: studio, playback: studio.playback, inspecting: true)
                    }
                }
                .onChange(of: studio.documentRequest, initial: true) {
                    guard let url = studio.documentRequest else { return }
                    studio.documentRequest = nil
                    preview = BrowserTab(url: url, browser: model.overviewBrowser, preview: true)
                }
                .onChange(of: studio.playback.a.map(ObjectIdentifier.init)) { preview = nil }
            } else if studio.root == nil {
                VStack(spacing: 12) {
                    Text("Unable to open this storyboard.").font(Theme.mono(14, .semibold))
                    Text("Check storyboard.json and try again.")
                        .font(Theme.mono(11)).foregroundStyle(Theme.dim)
                    Button("Try Again") { studio.open(opening.root) }
                }.frame(maxHeight: .infinity)
            } else if studio.diskProblem != nil && studio.isDirty {
                VStack(alignment: .leading, spacing: 16) {
                    Label("The storyboard changed on disk", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Theme.amber).font(Theme.mono(14, .semibold))
                    Text("This folder has unsaved edits. You can save them to a separate JSON file before reloading.")
                        .font(Theme.mono(12)).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Save Copy…") { studio.saveCopy() }
                        Button("Reload…") { model.reloadMedia(studio) }
                    }
                    if let message = studio.message { Text(message).font(Theme.mono(11)).foregroundStyle(Theme.dim) }
                }.padding(24).frame(maxHeight: .infinity)
            } else if let target = model.mediaRecipient(for: studio) {
                if studio.diskProblem != nil && !studio.requestedStoryboard {
                    VStack(spacing: 18) {
                        Text("The storyboard changed on disk.")
                        Button("Reload") { model.reloadMedia(studio) }
                    }.frame(maxHeight: .infinity)
                } else if studio.hasStoryboard {
                    Button("Open in \(target.name)") { model.activateMediaAgent(target) }
                        .frame(maxHeight: .infinity)
                } else {
                    MediaBoard(model: model, studio: studio)
                }
            } else {
                sessions
            }
            if let issue = studio.problem ?? studio.playback.playbackIssue {
                Text(issue).font(Theme.mono(11)).foregroundStyle(Theme.amber).padding(12)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
        .background(Theme.background)
        .frame(width: opening.inspectOnly ? 800 : 540, height: 480)
        .interactiveDismissDisabled()
        .task { if !opening.inspectOnly { await studio.monitor() } }
        .onChange(of: studio.hasStoryboard && studio.busy == nil) { _, ready in
            guard ready, model.mediaSessions.preparation?.id == opening.id,
                  let target = model.mediaRecipient(for: studio) else { return }
            model.activateMediaAgent(target)
        }
    }

    private func waiting(_ title: String) -> some View {
        HStack(spacing: 12) {
            ProgressView().controlSize(.small)
            Text(title).font(Theme.mono(12)).foregroundStyle(Theme.dim)
        }.frame(maxHeight: .infinity)
    }

    @ViewBuilder private var sessions: some View {
        let options = model.localMediaAgents.compactMap { MediaRecipient($0, root: opening.root) }
        if model.mediaSessions.connecting.contains(opening.root) {
            waiting("Connecting to the local queue…")
        } else if let id = model.mediaSessions.pending[opening.root] {
            VStack {
                waiting("Waiting for the local agent…")
                Button("Show in Agents") {
                    model.closeStoryboardSetup()
                    model.open(id)
                }.padding(.bottom, 30)
            }
        } else if options.isEmpty {
            VStack(spacing: 18) {
                Text("Open a session in this folder to prepare the storyboard.")
                    .font(Theme.mono(12)).foregroundStyle(Theme.dim)
                Button("Connect or start \(model.mediaAgentKind)") { model.connectMediaAgent() }
                    .buttonStyle(ConsoleButtonStyle(tint: Theme.cyan))
            }.frame(maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Choose the session that will receive your feedback.")
                        .font(Theme.mono(12)).foregroundStyle(Theme.dim)
                    ForEach(options) { target in
                        Button { model.activateMediaAgent(target) } label: {
                            HStack {
                                Label(target.name, systemImage: "terminal").foregroundStyle(Theme.cyan)
                                Spacer()
                                Text("\(target.kind) · \(target.pane)").foregroundStyle(Theme.dim)
                                Image(systemName: "chevron.right")
                            }
                            .font(Theme.mono(12)).padding(12)
                            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 5))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }.padding(24)
            }
        }
    }
}
