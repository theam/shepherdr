import SwiftUI
import ShepherdrCore

extension MediaGenerated {
    var terms: String {
        let options = (generation.options ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }
        return ([generation.provider, generation.model].compactMap { $0 } + options
            + [generation.estimate].compactMap { $0 }).joined(separator: " · ")
    }

    /// Asking a run for lip sync doesn't mean that this clip has it.
    var lips: (text: String, applied: Bool)? {
        switch lipSyncApplied {
        case true?: ("Lip sync applied to this clip", true)
        case false?: ("Lip sync not applied to this clip", false)
        case nil: lipSync == true ? ("Lip sync requested, not confirmed in this clip", false) : nil
        }
    }

    var inputs: String? {
        let list = [generation.base.map { "from \($0.name)\($0.at)" }, generation.voice.map { "voice \($0.name)\($0.at)" }].compactMap { $0 }
        return list.isEmpty ? nil : list.joined(separator: " · ")
    }
}

extension MediaInput {
    var at: String { inPoint.map { $0.value > 0 ? " at \($0.clock)" : "" } ?? "" }
}

extension MediaReview.Stage {
    var label: String {
        switch self {
        case .pending: "To send"
        case .sent: "With the agent"
        case .blocked: "Blocked"
        case .done: "To validate"
        case .accepted: "Accepted"
        }
    }
    var tint: Color {
        switch self {
        case .pending: Theme.amber
        case .sent: Theme.lilac
        case .blocked: Theme.red
        case .done: Theme.phosphor
        case .accepted: Theme.dim
        }
    }
    var symbol: String {
        switch self {
        case .pending: "circle"
        case .sent: "hourglass"
        case .blocked: "exclamationmark.octagon.fill"
        case .done: "checkmark.circle"
        case .accepted: "checkmark.circle.fill"
        }
    }
}

extension MediaStudio.Lane {
    var label: String {
        switch self {
        case .validate: "TO VALIDATE"
        case .blocked: "BLOCKED"
        case .send: "TO SEND"
        case .agent: "WITH THE AGENT"
        }
    }
    var tint: Color {
        switch self {
        case .validate: Theme.phosphor
        case .blocked: Theme.red
        case .send: Theme.amber
        case .agent: Theme.lilac
        }
    }
}

extension MediaStudio {
    /// The color of its place in the queue. One that a decided run will answer follows that run.
    func tint(of note: MediaReview) -> Color { (lane(of: note) ?? (note.stage == .accepted ? nil : .send))?.tint ?? note.stage.tint }
}

/// A review on the timeline. Hollow when its picture was replaced and only the moment remains.
struct MediaReviewMark: View {
    let note: MediaReview
    let exact: Bool
    let tint: Color
    var body: some View {
        Circle().fill(exact ? tint : Theme.background)
            .overlay(Circle().strokeBorder(exact ? Theme.background : tint, lineWidth: 2))
            .frame(width: 11, height: 11)
    }
}

/// The scene under the playhead, everything that describes it and its reviews as tasks.
struct MediaInspector: View {
    let model: AppModel
    @Bindable var studio: MediaStudio
    @ViewState private var deleting = false
    @ViewState private var showsClosed = false
    @ViewState private var showsTakes = true
    @ViewState private var showsFiles = true
    @ViewState private var showsHistory = false
    @ViewState private var showsClips = false
    @ViewState private var showsGeneration = true
    private var playback: MediaPlayback { studio.playback }
    private var currentShot: MediaShot? {
        guard let scene = studio.activeSpan?.shot ?? studio.shot else { return nil }
        return studio.surface == .finalCut && studio.activeSpan == nil ? nil : scene
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Inspector", selection: Binding(get: { studio.inspector }, set: { studio.inspector = $0; studio.listReviews() })) {
                    Text(currentShot.map { "Scene \($0.code)" } ?? "Scene").tag(MediaStudio.Inspector.scene)
                    Text("Queue · \(studio.queueCount)").tag(MediaStudio.Inspector.queue)
                }.pickerStyle(.segmented).labelsHidden().controlSize(.small)
                MediaIcon("xmark", "Hide details") { studio.showsInspector = false }
            }.padding(.horizontal, 12).padding(.vertical, 7)
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    let open = studio.review != nil || studio.proposal != nil
                    if open { detailPanel }
                    // An open review never hides the scene it belongs to.
                    if studio.inspector == .scene {
                        if open { Divider() }
                        scenePanel
                    } else if !open { queuePanel }
                }
                .font(Theme.mono(11)).foregroundStyle(Theme.text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 13).padding(.bottom, 14)
            }
        }
        .background(Theme.panel)
        .disabled(studio.busy != nil)
    }

    // MARK: Scene

    @ViewBuilder private var scenePanel: some View {
        if let shot = currentShot { shotInfo(shot) }
        if studio.surface == .source, let source = playback.a { sourceInfo(source) }
        if let shot = currentShot {
            sceneReviews(shot)
            if let state = studio.scheduled(shot) {
                Divider()
                MediaScheduledRun(studio: studio, shot: shot, state: state)
            }
            // With a clip in the cut, changes are reviews. This returns when the agent proposes another run.
            if studio.showsGeneration(shot) { section(shot.hasClip ? "NEW GENERATION" : "GENERATE", isOn: $showsGeneration) { MediaGenerationPanel(model: model, studio: studio, shot: shot).id(shot.id) } }
            section("PICTURES AND FILES · \(shot.assets?.count ?? 0)", isOn: $showsFiles) { files(shot) }
            section("TAKES · \(shot.takes.count)", isOn: $showsTakes) { takes(shot) }
            if let clips = shot.generations, !clips.isEmpty { section("GENERATED CLIPS · \(clips.count)", isOn: $showsClips) { generated(clips, of: shot) } }
            section("PREVIOUS EDITS · \(shot.versions?.count ?? 0)", isOn: $showsHistory) { history(shot) }
            closed(studio.acceptedReviews.filter(shot.owns), proposals.filter { item in
                item.shotID == shot.id || studio.project.reviews.contains { $0.id == item.reviewID && shot.owns($0) }
            })
        } else if playback.a == nil {
            if studio.hasMusicHere {
                heading("AUDIO ONLY")
                detail("The soundtrack continues over black. A review here is about the original audio.")
            } else { detail("Choose a scene or open a file from Library.") }
        }
    }

    private func section(_ title: String, isOn: Binding<Bool>, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Divider()
            Button { isOn.wrappedValue.toggle() } label: {
                HStack {
                    heading(title)
                    Spacer()
                    Image(systemName: isOn.wrappedValue ? "chevron.down" : "chevron.right").font(.system(size: 9)).foregroundStyle(Theme.dim)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityValue(isOn.wrappedValue ? "Expanded" : "Collapsed")
            if isOn.wrappedValue { content() }
        }
    }

    private func shotInfo(_ shot: MediaShot) -> some View {
        let index = studio.project.shots.firstIndex(where: { $0.id == shot.id }) ?? 0
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Text(shot.code).foregroundStyle(Theme.cyan)
                Text(shot.duration.length).foregroundStyle(Theme.phosphor)
                Spacer()
                MediaIcon("arrow.left", "Move earlier") { studio.move(shot.id, to: index - 1) }.disabled(index == 0)
                MediaIcon("arrow.right", "Move later") { studio.move(shot.id, to: index + 1) }
                    .disabled(index + 1 == studio.project.shots.count)
                MediaIcon("scissors", "Split scene…") { studio.dividing = shot }
                MediaIcon("pencil", "Edit scene and duration") { studio.editingShot = shot }
            }
            Text(shot.title).font(Theme.mono(12, .semibold)).fixedSize(horizontal: false, vertical: true)
            if !shot.notes.isEmpty { detail(shot.notes) }
            if let group = shot.group { detail(group) }
            if studio.project.settings.playback == .presentation {
                detail(shot.advance == .auto ? "Continue to next scene" : "Wait for presenter")
            }
            if let card = shot.visibleCard { detail(card.isEmpty ? "Black screen" : "On screen · \(card)") }
            if let fx = shot.effects, !fx.isEmpty { detail(fx.map(\.label).joined(separator: " · ")) }
            if let audio = shot.clipAudio, audio != .auto { detail(audio == .mix ? "Include clip sound" : "Clip sound muted") }
            if let take = shot.selected {
                detail("In cut · \(take.name) · from \(take.inPoint.clock)")
                if let warning = take.warning { Text(warning).font(Theme.mono(10)).foregroundStyle(Theme.amber) }
            } else if shot.picture != nil { detail("In cut · concept picture, until there is a take") }
            else if shot.card == nil { detail("No take or concept · slate in cut") }
            if let version = studio.previous {
                Text("PREVIOUS EDIT · \(version.number)").font(Theme.mono(10, .semibold)).foregroundStyle(Theme.amber)
                detail("\(version.take?.name ?? "Placeholder") · \(version.duration.length)")
                if version.take?.sha256 == nil && version.take != nil { detail("Unpinned · shows the file currently at this path") }
            }
            if studio.surface == .source || studio.previous != nil {
                Button("BACK TO CUT") { studio.backToCut() }.buttonStyle(ConsoleButtonStyle(tint: Theme.cyan, compact: true))
            }
        }
    }

    private func files(_ scene: MediaShot) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let concept = scene.concept {
                Button { studio.openReference(concept) } label: {
                    MediaPoster(root: studio.root, path: concept.path, generation: studio.assetGeneration, size: 480)
                        .aspectRatio(16.0 / 9.0, contentMode: .fit)
                        .overlay(alignment: .bottomLeading) {
                            Text("CONCEPT").font(Theme.mono(9, .bold)).foregroundStyle(Theme.phosphor)
                                .padding(4).background(.black.opacity(0.7))
                        }.clipShape(RoundedRectangle(cornerRadius: 4)).contentShape(Rectangle())
                }.buttonStyle(.plain).help(concept.path).contextMenu { roles(concept, in: scene) }
            } else {
                Button("+ CONCEPT") { studio.chooseReferences(for: scene, as: .concept) }
                    .buttonStyle(ConsoleButtonStyle(tint: Theme.cyan, compact: true)).help("The scene’s master picture. It fills the cut until there is a take.")
            }
            group("Frames", .frame, in: scene, hint: "Stills of the shot, such as its first and last frame.")
            group("References", .reference, in: scene, hint: "Pictures and clips that guide the generation.")
            group("Sources", .source, in: scene, hint: "Blender scenes, scripts and other project files.")
        }
    }

    private func group(_ title: String, _ role: MediaReference.Role, in scene: MediaShot, hint: String) -> some View {
        let items = scene.assets(role)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("\(title) · \(items.count)").foregroundStyle(Theme.dim)
                Spacer()
                MediaIcon("plus", "Add to \(title.lowercased())", tint: Theme.cyan) { studio.chooseReferences(for: scene, as: role) }
            }.help(hint)
            if role == .frame, !items.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 68), spacing: 5)], spacing: 5) {
                    ForEach(items) { ref in
                        Button { studio.openReference(ref) } label: {
                            MediaPoster(root: studio.root, path: ref.path, generation: studio.assetGeneration)
                                .aspectRatio(16.0 / 9.0, contentMode: .fit).contentShape(Rectangle())
                        }.buttonStyle(.plain).help(ref.path).contextMenu { roles(ref, in: scene) }
                    }
                }
            } else {
                ForEach(items) { ref in
                    let writing = WritingFile.Format(ref.path) != nil
                    HStack(spacing: 6) {
                        Button { studio.openReference(ref) } label: {
                            HStack(spacing: 6) {
                                if MediaKind.detect(ref.path) == .image || MediaKind.detect(ref.path) == .video {
                                    MediaPoster(root: studio.root, path: ref.path, generation: studio.assetGeneration).frame(width: 40, height: 24)
                                } else {
                                    Image(systemName: writing ? "doc.text" : (MediaKind.detect(ref.path)?.symbol ?? "doc")).frame(width: 18)
                                }
                                Text(ref.name).lineLimit(1).truncationMode(.middle)
                            }.foregroundStyle(Theme.cyan)
                        }
                        .buttonStyle(.plain).help(writing ? "Open \(ref.path) in the editor" :
                            (ref.playable == nil ? "Show \(ref.path) in Finder" : ref.path))
                        Spacer(minLength: 0)
                        MediaIcon("minus", "Unlink without deleting") { studio.unlink(ref, from: scene) }
                    }.contextMenu { roles(ref, in: scene) }
                }
            }
        }
    }

    @ViewBuilder private func roles(_ ref: MediaReference, in scene: MediaShot) -> some View {
        let kind = MediaKind.detect(ref.path), isImage = kind == .image
        if isImage || kind == .video {
            Button("Compare as B") { studio.compare(file: ref.path) }.disabled(!studio.canCompare)
            Divider()
        }
        if isImage {
            Button("Use as Concept") { studio.assign(.concept, to: ref, in: scene) }.disabled(ref.role == .concept)
            Button("Move to Frames") { studio.assign(.frame, to: ref, in: scene) }.disabled(ref.role == .frame)
        }
        Button("Move to References") { studio.assign(.reference, to: ref, in: scene) }.disabled(ref.kind == .reference)
        Button("Move to Sources") { studio.assign(.source, to: ref, in: scene) }.disabled(ref.kind == .source)
        Divider()
        Button("Unlink", role: .destructive) { studio.unlink(ref, from: scene) }
    }

    private func sourceInfo(_ source: MediaSource) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            heading("ORIGINAL · A")
            Text(source.take.path).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if let frame = source.frame, !playback.playing {
                detail("\(frame.width) × \(frame.height) · \(frame.time.value)/\(frame.time.timescale)s")
            }
            if source.duration.value > 0 { detail("Full file · \(source.duration.clock)") }
            ForEach(studio.sourceUsages) { use in
                Button { studio.showScene(use.span.shot) } label: {
                    Label("\(use.span.shot.code)  \(use.start.clock) – \(use.end.clock)", systemImage: "scissors")
                        .font(Theme.mono(10))
                }.buttonStyle(.plain).foregroundStyle(Theme.cyan)
                    .help("Preview the selected edit in this scene")
            }
            if let digest = source.take.sha256 {
                detail("SHA-256 · \(digest.prefix(14))…")
            } else { detail("Local file · unpinned") }
            if let start = playback.start {
                detail("In \(start.clock) · out \(playback.end?.clock ?? "—")")
                Button("Set out at end of source") { playback.markOut(atEnd: true) }
                    .buttonStyle(.plain).foregroundStyle(Theme.cyan).disabled(!playback.canMark)
            }
            if let region = playback.region {
                detail("Box \(region.x), \(region.y) · \(region.width) × \(region.height) px")
            }
            if source.isEvidence {
                detail("Saved frame for reference. Review and edit the original source.")
            } else if !source.loading && source.error == nil {
                if source.kind == .audio {
                    Button("USE AS SOUNDTRACK") { studio.use(source, as: .soundtrack) }.buttonStyle(ConsoleButtonStyle(tint: Theme.cyan))
                    detail("Auto mutes clip audio under a soundtrack. Select Mix on a scene to keep it.")
                }
                HStack {
                    Button("+ NEW SCENE") { studio.use(source, as: .append) }.buttonStyle(ConsoleButtonStyle())
                    if studio.shot != nil {
                        Button("+ TAKE") { studio.use(source, as: .alternative) }.buttonStyle(ConsoleButtonStyle(tint: Theme.dim))
                    }
                }
                if studio.shot != nil {
                    Button(playback.end == nil ? "USE A IN CUT" : "TRIM SCENE TO RANGE") {
                        studio.use(source, as: playback.end == nil ? .select : .trim)
                    }.buttonStyle(ConsoleButtonStyle(prominent: true))
                }
            }
            if let b = playback.b { alternative(b) }
            Divider()
        }
    }

    private func alternative(_ b: MediaSource) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            heading("COMPARING B")
            Text(b.take.path).textSelection(.enabled)
            // Another scene's clip is there to look at, not to replace this one.
            if let scene = studio.shot, studio.comparison?.b.sceneID.map({ $0 == scene.id }) ?? true {
                Button("USE B IN CUT") { studio.use(b, as: .select) }
                    .buttonStyle(ConsoleButtonStyle(tint: Theme.cyan)).disabled(b.loading || b.error != nil)
            }
        }
    }

    private func takes(_ shot: MediaShot) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            if shot.takes.isEmpty { detail("Open a file in Library, then add a take to this scene.") }
            ForEach(shot.takes) { take in
                HStack(spacing: 6) {
                    Button { studio.select(shot, take: take) } label: {
                        HStack(spacing: 7) {
                            MediaPoster(root: studio.root, path: take.path, time: take.inPoint, generation: studio.assetGeneration)
                                .frame(width: 50, height: 33)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(take.name).lineLimit(2).truncationMode(.middle)
                                    .foregroundStyle(playback.a?.take.id == take.id ? Theme.cyan : Theme.text)
                                if take.id == shot.selectedID { Text("IN CUT").font(Theme.mono(9, .bold)).foregroundStyle(Theme.phosphor) }
                            }
                            Spacer(minLength: 0)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    if studio.canCompare, take.id != (playback.isCut ? shot.selectedID : playback.a?.take.id) {
                        Button("B") { studio.compare(with: .init(take: take, in: shot) ?? .init(file: take)) }
                            .buttonStyle(ConsoleButtonStyle(tint: Theme.cyan, compact: true)).help("Compare with \(take.name)")
                    }
                }.help(take.path)
            }
        }
    }

    /// What each run gave and what it was asked for, whether or not the clip is still in the cut.
    private func generated(_ clips: [MediaGenerated], of shot: MediaShot) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            ForEach(clips) { clip in
                let take = shot.takes.first { $0.path == clip.path } ?? MediaTake(id: clip.id, path: clip.path)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 7) {
                        Button { studio.select(shot, take: take) } label: {
                            HStack(spacing: 7) {
                                MediaPoster(root: studio.root, path: clip.path, time: take.inPoint, generation: studio.assetGeneration)
                                    .frame(width: 50, height: 33)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text((clip.path as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
                                        .foregroundStyle(playback.a?.take.path == clip.path ? Theme.cyan : Theme.text)
                                    if clip.path == shot.selected?.path { Text("IN CUT").font(Theme.mono(9, .bold)).foregroundStyle(Theme.phosphor) }
                                }
                                Spacer(minLength: 0)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).help(clip.path)
                        if studio.canCompare, clip.path != (playback.isCut ? shot.selected?.path : playback.a?.take.path) {
                            Button("B") { studio.compare(with: .init(take: take, in: shot) ?? .init(file: take)) }
                                .buttonStyle(ConsoleButtonStyle(tint: Theme.cyan, compact: true)).help("Compare with this clip")
                        }
                    }
                    detail(clip.terms + day(clip.generation.done ?? clip.generation.sent))
                    if let lips = clip.lips {
                        Label(lips.text, systemImage: "mouth").font(Theme.mono(10)).foregroundStyle(lips.applied ? Theme.phosphor : Theme.amber)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let inputs = clip.inputs { detail(inputs) }
                    if let process = clip.generation.process { detail("Process \(process.prefix(8))").help("One run and one charge · \(process)") }
                    if let prompt = clip.generation.prompt { Text(prompt).lineLimit(3).textSelection(.enabled).help(prompt) }
                }
                .contextMenu {
                    if let prompt = clip.generation.prompt {
                        Button("Copy Prompt") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(prompt, forType: .string)
                        }
                    }
                }
            }
        }
    }

    private func history(_ scene: MediaShot) -> some View {
        let versions = scene.versions ?? []
        return VStack(alignment: .leading, spacing: 9) {
            if versions.isEmpty { detail("Changing the cut or splitting this scene keeps its previous edit here.") }
            ForEach(versions) { version in
                VStack(alignment: .leading, spacing: 5) {
                    Button { studio.showScene(scene, version: version) } label: {
                        HStack(spacing: 7) {
                            MediaPoster(root: studio.root, path: version.take?.path,
                                        time: version.take?.inPoint ?? .zero, generation: studio.assetGeneration)
                                .frame(width: 50, height: 33)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(version.number) · \(version.duration.length)").foregroundStyle(Theme.cyan)
                                Text(version.take?.name ?? "Placeholder").lineLimit(1).truncationMode(.middle)
                            }
                        }
                    }.buttonStyle(.plain).help("Preview \(version.title) as of \(version.created)")
                    detail("\(version.created) · from \(version.take?.inPoint.clock ?? "—")")
                    if let side = MediaComparison.Side(version: version, in: scene) {
                        Button("COMPARE") { studio.compare(with: side) }
                            .buttonStyle(ConsoleButtonStyle(tint: Theme.cyan, compact: true)).disabled(!studio.canCompare)
                            .help("Put this edit beside what is on screen")
                    }
                    if version.shotID == scene.id {
                        Button("RESTORE EDIT") { studio.restoreVersion(version, in: scene) }
                            .buttonStyle(ConsoleButtonStyle(tint: Theme.dim, compact: true))
                            .help("Restore the selection, in point and duration")
                    } else { detail("Before split · original scene") }
                }
            }
        }
    }

    // MARK: Reviews

    private var proposals: [MediaPresentation] { studio.inbox?.proposals ?? [] }

    private func sceneReviews(_ shot: MediaShot) -> some View {
        let notes = studio.openReviews.filter { shot.owns($0) && $0.id != studio.reviewID }
        return VStack(alignment: .leading, spacing: 9) {
            Divider()
            HStack {
                heading("\(studio.review == nil ? "REVIEWS" : "OTHER REVIEWS") · \(notes.count)")
                Spacer()
                MediaIcon("plus.bubble", "Review the whole scene", tint: Theme.cyan) { studio.reviewScene(shot) }
            }
            if notes.isEmpty {
                detail(shot.hasClip ? "To change this clip, press R on a paused frame or use + for the whole scene. The agent fixes it or proposes another generation." :
                    "Press R on a paused frame, or use + for the whole scene.")
            }
            ForEach(notes) { row($0) }
        }
    }

    @ViewBuilder private var queuePanel: some View {
        let reviews = studio.openReviews
        if studio.queueCount == 0 { detail("Nothing pending. Press R on a paused frame to ask for a change.") }
        ForEach(MediaStudio.Lane.allCases, id: \.self) { lane in
            let notes = reviews.filter { studio.lane(of: $0) == lane }, scenes = studio.scenes(in: lane)
            if !notes.isEmpty || !scenes.isEmpty {
                Text("\(lane.label) · \(notes.count + scenes.count)").font(Theme.mono(9.5, .bold)).foregroundStyle(lane.tint)
                ForEach(notes) { row($0) }
                ForEach(scenes) { row($0, in: lane) }
            }
        }
        closed(studio.acceptedReviews, proposals)
    }

    /// What is over stays out of the way, folded at the bottom.
    @ViewBuilder private func closed(_ accepted: [MediaReview], _ replies: [MediaPresentation]) -> some View {
        if !accepted.isEmpty || !replies.isEmpty {
            section("HISTORY · \(accepted.count + replies.count)", isOn: $showsClosed) {
                ForEach(accepted) { row($0) }
                ForEach(replies) { item in
                    Button { studio.present(item) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(studio.title(of: item)).foregroundStyle(Theme.cyan).lineLimit(1).truncationMode(.middle)
                            Text(item.message).lineLimit(2).multilineTextAlignment(.leading)
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).help(item.path ?? item.message)
                }
            }
        }
    }

    private func day(_ date: String?) -> String {
        guard let date, let value = try? Date(date, strategy: .iso8601) else { return "" }
        return " " + value.formatted(.dateTime.day().month(.abbreviated))
    }

    /// A scene in the queue because of its generation.
    private func row(_ shot: MediaShot, in lane: MediaStudio.Lane) -> some View {
        let state = switch lane {
        case .validate: "Prepared · check and approve"
        case .blocked: "Couldn’t prepare it"
        case .send: "Approved to generate"
        case .agent: studio.isPreparing(shot) ? "Preparing the generation" : "Generating"
        }
        return Button {
            if let span = studio.timeline.spans.first(where: { $0.id == shot.id }) { studio.choose(span) }
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "wand.and.stars").foregroundStyle(lane.tint).frame(width: 14)
                VStack(alignment: .leading, spacing: 4) {
                    Text(shot.preparation?.problem ?? shot.title).lineLimit(3).multilineTextAlignment(.leading)
                    HStack(spacing: 5) {
                        Text(shot.code).foregroundStyle(Theme.cyan)
                        Text(state).foregroundStyle(lane.tint)
                    }.font(Theme.mono(9.5)).lineLimit(1)
                }
                Spacer(minLength: 0)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain).help("Open the scene to see its generation")
        .contextMenu {
            if lane == .validate || lane == .blocked { Button("Remove from Queue") { studio.dismissPreparation(of: shot.id) } }
            if lane == .send { Button("Withdraw Approval") { studio.revoke(shot) } }
        }
    }

    private func row(_ note: MediaReview) -> some View {
        Button { studio.focusReview(note) } label: {
            let proposed = studio.proposal(for: note) != nil
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: studio.isQueued(note) ? "tray.and.arrow.up" : note.isGeneration ? "wand.and.stars" : note.stage.symbol).foregroundStyle(proposed ? Theme.phosphor : note.stage.tint).frame(width: 14)
                VStack(alignment: .leading, spacing: 4) {
                    Text(note.comments?.last?.text ?? note.text).lineLimit(3).multilineTextAlignment(.leading)
                    HStack(spacing: 5) {
                        Text(location(note)).foregroundStyle(Theme.cyan)
                        Text(studio.isQueued(note) ? "Queued" : note.stage == .accepted ? "Accepted\(day(note.resolved))" : proposed ? "New run to approve" : note.stage.label)
                            .foregroundStyle(proposed ? Theme.phosphor : note.stage.tint)
                    }.font(Theme.mono(9.5)).lineLimit(1)
                }
                Spacer(minLength: 0)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            if note.stage == .done || note.stage == .blocked { Button("Accept") { studio.accept(note) } }
            if note.stage == .pending { Button("Edit…") { studio.editReview(note) }.disabled(studio.isQueued(note)) }
            Button("Delete", role: .destructive) { studio.focusReview(note); deleting = true }.disabled(studio.isQueued(note))
        }
    }

    private func location(_ note: MediaReview) -> String {
        let place = studio.place(of: note)
        let code = place?.span?.shot.code ?? note.sceneNumber ?? "Source"
        if note.wholeScene == true { return "\(code) · whole scene" }
        return "\(code) · \((place?.local ?? note.sceneTime ?? note.time).clock)"
    }

    @ViewBuilder private var detailPanel: some View {
        HStack(spacing: 4) {
            Button { studio.listReviews() } label: {
                Label(studio.inspector == .queue ? "Queue" : "Close", systemImage: studio.inspector == .queue ? "chevron.left" : "xmark")
            }.buttonStyle(.plain).foregroundStyle(Theme.cyan)
            Spacer()
            if let (index, list) = studio.reviewPosition {
                MediaIcon("chevron.up", "Previous review", tint: Theme.cyan) { studio.stepReview(-1) }.disabled(index == 0)
                Text("\(index + 1) of \(list.count)").foregroundStyle(Theme.dim).fixedSize()
                MediaIcon("chevron.down", "Next review", tint: Theme.cyan) { studio.stepReview(1) }.disabled(index + 1 == list.count)
            }
        }
        if let item = studio.proposal {
            Text(studio.title(of: item)).font(Theme.mono(11, .semibold)).foregroundStyle(Theme.cyan).fixedSize(horizontal: false, vertical: true)
            Text(item.message).textSelection(.enabled)
            if let note = studio.review, note.id == item.reviewID, !note.replies.contains(item) {
                Button("SAVE REPLY") { studio.linkReply(item) }.buttonStyle(ConsoleButtonStyle())
                detail("Adds the reply and any new take. Keeps the current cut.")
            }
            Divider()
        }
        if let note = studio.review { reviewDetail(note) }
        else if let b = playback.b { alternative(b) }
    }

    @ViewBuilder private func reviewDetail(_ note: MediaReview) -> some View {
        let queued = studio.isQueued(note)
        HStack {
            let proposed = studio.proposal(for: note) != nil
            Label(queued ? "Queued" : proposed ? "New run to approve" : note.stage.label, systemImage: proposed ? "wand.and.stars" : note.stage.symbol)
                .font(Theme.mono(10.5, .bold)).foregroundStyle(proposed ? Theme.phosphor : note.stage.tint)
            Spacer()
            if note.stage == .pending {
                MediaIcon("pencil", "Edit review") { studio.editReview(note) }.disabled(queued)
            }
            MediaIcon("trash", "Delete review") { deleting = true }.disabled(queued)
        }
        .confirmationDialog("Delete this review?", isPresented: $deleting) {
            Button("Delete Review", role: .destructive) { studio.deleteReview(note) }
        } message: { Text(note.stage == .sent ? "The agent may still be working on it." : "Its text and replies go with it.") }
        Text(note.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        ForEach(Array(timeline(of: note).enumerated()), id: \.offset) { _, item in
            VStack(alignment: .leading, spacing: 3) {
                Text(item.agent ? "AGENT" : "YOU").font(Theme.mono(9, .bold)).foregroundStyle(item.agent ? Theme.phosphor : Theme.amber)
                Text(item.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                if let reply = item.reply, reply.candidate != nil {
                    Button("COMPARE FILE") { studio.present(reply) }.buttonStyle(ConsoleButtonStyle(tint: Theme.cyan, compact: true))
                }
            }.padding(.leading, 9).overlay(alignment: .leading) { Rectangle().fill(Theme.line).frame(width: 2) }
        }
        if let shot = studio.proposal(for: note) {
            // Under Scene the same panel is right below.
            if studio.inspector == .queue { MediaGenerationPanel(model: model, studio: studio, shot: shot).id(shot.id) }
        }
        if note.stage == .done || note.stage == .blocked { verdict(note) }
        if note.stage == .accepted {
            Button("REOPEN") { studio.reopen(note) }.buttonStyle(ConsoleButtonStyle(tint: Theme.dim, compact: true))
        }
        if note.stage == .sent && !queued {
            let generating = note.isGeneration && studio.project.shots.contains { $0.generation?.isRunning == true && $0.owns(note) }
            detail(generating ? "The agent is generating it. The clip appears in the cut and waits here for your verdict." :
                "The agent is working on it. The storyboard updates by itself.")
            if !generating { Button("Send again with the next batch") { studio.reopen(note) }.buttonStyle(.plain).foregroundStyle(Theme.cyan) }
        }
        Divider()
        detail(location(note) + (studio.place(of: note).map { $0.exact || note.wholeScene == true } == false ? " · the picture changed since" : ""))
        if let source = note.source {
            HStack {
                Button(studio.surface == .source ? "SHOW RESULT" : "SHOW ORIGINAL") {
                    if studio.surface == .source { studio.focusReview(note) } else { studio.showReview(note) }
                }.buttonStyle(ConsoleButtonStyle(tint: Theme.cyan, compact: true))
                    .help("Switch between the picture you reviewed and the current cut")
                if note.framePath != nil, playback.a?.isEvidence != true {
                    Button("SAVED FRAME") { studio.showEvidence(note) }.buttonStyle(ConsoleButtonStyle(tint: Theme.dim, compact: true))
                }
            }
            detail("\(source.path) · \(note.time.clock)\(note.end.map { " – \($0.clock)" } ?? "")")
        }
        if let region = note.region { detail("Box \(region.x), \(region.y) · \(region.width) × \(region.height) px") }
        if let overlay = note.overlay {
            if let lyric = overlay.lyric { detail("On screen · " + lyric.text) }
            if let card = overlay.card { detail(card.isEmpty ? "Black screen" : "Title card · " + card) }
        }
        if let other = playback.b { alternative(other) }
    }

    @ViewBuilder private func verdict(_ note: MediaReview) -> some View {
        if let comment = studio.rejections[note.id] {
            TextField("What is still missing?", text: Binding(get: { studio.rejections[note.id] ?? "" }, set: { studio.rejections[note.id] = $0 }), axis: .vertical)
                .lineLimit(2...6).textFieldStyle(.plain)
                .padding(8).background(Theme.background, in: RoundedRectangle(cornerRadius: 4))
            HStack {
                Button("RETURN TO AGENT") { studio.reject(note, because: comment) }
                    .buttonStyle(ConsoleButtonStyle(tint: Theme.amber, prominent: true))
                    .disabled(comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Cancel") { studio.rejections[note.id] = nil }.buttonStyle(.plain).foregroundStyle(Theme.dim)
            }
            detail(note.isGeneration ? "Goes out with the next batch, without leave to spend. The agent proposes another run for you to approve." :
                "Goes out with the next batch. Then the next review opens.")
        } else {
            HStack {
                if let shot = studio.proposal(for: note) {
                    Button(shot.hasClip ? "KEEP CURRENT CLIP" : "DROP THIS RUN") { studio.declineProposal(of: shot.id) }
                        .buttonStyle(ConsoleButtonStyle(tint: Theme.dim))
                } else {
                    Button("ACCEPT") { studio.accept(note) }.buttonStyle(ConsoleButtonStyle(prominent: true))
                }
                Button("REJECT…") { studio.rejections[note.id] = "" }.buttonStyle(ConsoleButtonStyle(tint: Theme.amber))
            }.help("The next review to validate opens after your verdict")
        }
    }

    private func timeline(of note: MediaReview) -> [(agent: Bool, text: String, reply: MediaPresentation?)] {
        // Replies carry no date. Rounds alternate: a reply, then the comment that answered it.
        var result: [(Bool, String, MediaPresentation?)] = []
        let comments = note.comments ?? []
        for index in 0..<max(comments.count, note.replies.count) {
            if note.replies.indices.contains(index) { result.append((true, note.replies[index].message, note.replies[index])) }
            if comments.indices.contains(index) { result.append((false, comments[index].text, nil)) }
        }
        return result
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(Theme.mono(10, .semibold)).tracking(1).foregroundStyle(Theme.dim)
    }

    private func detail(_ text: String) -> some View {
        Text(text).font(Theme.mono(10.5)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }
}

struct MediaShotEditor: View {
    let studio: MediaStudio
    let original: MediaShot
    @ViewState private var number = ""
    @ViewState private var title = ""
    @ViewState private var notes = ""
    @ViewState private var duration = ""
    @ViewState private var audio = MediaClipAudio.auto
    @ViewState private var advance = MediaAdvance.manual
    @ViewState private var effects = Set<MediaEffect>()
    @ViewState private var card = ""
    @ViewState private var hasCard = false
    @Environment(\.dismiss) private var dismiss

    private var code: String { number.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var conflict: Bool { studio.project.shots.contains { $0.id != original.id && $0.code.lowercased() == code.lowercased() } }
    private var seconds: Double? { Double(duration.replacingOccurrences(of: ",", with: ".")) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("SCENE").font(Theme.mono(13, .bold)).foregroundStyle(Theme.phosphor)
            HStack {
                TextField("Number", text: $number).frame(width: 88)
                TextField("Title", text: $title)
            }
            if conflict { Text("That scene number is already on the board.").foregroundStyle(Theme.amber) }
            Text("Intent and speaker notes · off screen").foregroundStyle(Theme.dim)
            TextEditor(text: $notes).frame(height: 75).padding(5).scrollContentBackground(.hidden)
                .background(Theme.background, in: RoundedRectangle(cornerRadius: 4))
            HStack {
                Text("Duration")
                TextField("Seconds", text: $duration).frame(width: 96)
                Text("seconds").foregroundStyle(Theme.dim)
                if studio.project.settings.playback == .presentation {
                    Spacer()
                    Picker("Then", selection: $advance) {
                        Text("Wait").tag(MediaAdvance.manual)
                        Text("Auto").tag(MediaAdvance.auto)
                    }.frame(width: 149)
                }
            }
            if original.selected == nil || original.selected.map({ MediaKind.detect($0.path) }) == .audio {
                Toggle("Title card · leave blank for a black screen", isOn: $hasCard)
                if hasCard {
                    TextField("Text shown to the audience", text: $card, axis: .vertical)
                        .lineLimit(1...4).textFieldStyle(.roundedBorder)
                    if card.utf8.count > 2048 { Text("Shorten the card to 2,048 UTF-8 bytes.").foregroundStyle(Theme.amber) }
                }
            }
            HStack(spacing: 16) {
                ForEach(MediaEffect.allCases, id: \.self) { effect in
                    Toggle(effect.label, isOn: Binding(get: { effects.contains(effect) }, set: { enabled in
                        if enabled { effects.insert(effect) } else { effects.remove(effect) }
                    }))
                }
            }
            Picker("Clip sound", selection: $audio) {
                Text("Auto").tag(MediaClipAudio.auto)
                Text("Mute").tag(MediaClipAudio.mute)
                Text("Mix").tag(MediaClipAudio.mix)
            }.pickerStyle(.segmented)
            Text(audio == .auto ? "Keep clip sound unless a soundtrack is selected." :
                 audio == .mix ? "Play clip sound alongside the soundtrack." : "Silence only this clip, keeping any soundtrack.")
                .font(Theme.mono(10)).foregroundStyle(Theme.dim)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    var updated = original
                    updated.number = code
                    updated.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    updated.notes = notes
                    updated.card = hasCard ? card : nil
                    if effects != Set(original.effects ?? []) { updated.effects = MediaEffect.allCases.filter(effects.contains) }
                    if audio != (original.clipAudio ?? .auto) { updated.clipAudio = audio }
                    if advance != (original.advance ?? .manual) { updated.advance = advance }
                    if let seconds, seconds != original.duration.seconds { updated.duration = MediaTime(seconds: seconds) }
                    studio.editShot(updated)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled((hasCard && card.utf8.count > 2048) || conflict || code.isEmpty || code.utf8.count > 256 || code.rangeOfCharacter(from: .controlCharacters) != nil ||
                          title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                          !(0.001...86_400).contains(seconds ?? 0))
            }
        }
        .font(Theme.mono(12)).padding(22).frame(width: 492).background(Theme.panel)
        .onAppear {
            number = original.code
            title = original.title
            notes = original.notes
            duration = String(original.duration.seconds)
            audio = original.clipAudio ?? .auto
            advance = original.advance ?? .manual
            effects = Set(original.effects ?? [])
            card = original.card ?? ""
            hasCard = original.card != nil
        }
    }
}

struct MediaReviewSheet: View {
    let model: AppModel
    @Bindable var studio: MediaStudio
    let draft: MediaNoteDraft
    @ViewState private var bodyText = ""
    @ViewState private var includeFrame = true
    @FocusState private var writing: Bool

    private var text: String { bodyText.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var takesFrame: Bool { (draft.overlay != nil || draft.source?.kind == .video) && draft.frame != nil }
    private var invalid: Bool { studio.busy != nil || studio.isBlocked || text.isEmpty || text.utf8.count > 16_384 }

    var body: some View {
        let same = studio.reviews(matching: draft)
        VStack(alignment: .leading, spacing: 14) {
            Text(draft.existing != nil ? "EDIT REVIEW" : draft.wholeScene ? "REVIEW THE WHOLE SCENE" : "REVIEW").font(Theme.mono(13, .bold))
                .tracking(1.5).foregroundStyle(Theme.phosphor)
            summary
            if !same.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(same.count == 1 ? "You already reviewed this" : "You already have \(same.count) reviews of this").foregroundStyle(Theme.amber)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(same) { note in
                                HStack(alignment: .top) {
                                    Image(systemName: note.stage.symbol).foregroundStyle(note.stage.tint)
                                    Text(note.request).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 4)
                                    Button("ADD TO THIS") { studio.extend(note, with: text) }
                                        .buttonStyle(ConsoleButtonStyle(tint: Theme.cyan, compact: true)).fixedSize()
                                        .disabled(invalid || studio.isQueued(note))
                                        .help(text.isEmpty ? "Write what to add first" : "Add your text to this review instead of creating another")
                                }
                            }
                        }
                    }.frame(maxHeight: 96).fixedSize(horizontal: false, vertical: true)
                }.padding(10).background(Theme.amber.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
            }
            Text("What should change?").foregroundStyle(Theme.dim)
            TextEditor(text: $bodyText).font(Theme.mono(12)).focused($writing).frame(height: 104)
                .padding(6).scrollContentBackground(.hidden)
                .background(Theme.background, in: RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.line))
            if takesFrame { Toggle(draft.overlay == nil ? "Include a clean display frame (PNG)" : "Include the rendered frame with on-screen elements (PNG)", isOn: $includeFrame) }
            if let problem = studio.diskProblem ?? studio.problem { Text(problem).foregroundStyle(Theme.amber).lineLimit(3) }
            HStack {
                Button("Cancel") { studio.noteDraft = nil }.keyboardShortcut(.cancelAction)
                if studio.busy != nil { ProgressView().controlSize(.small) }
                Spacer()
                Button(draft.existing != nil ? "Save" : same.isEmpty ? "Add Review" : "Add as New") {
                    studio.addReview(draft, text: text, includeFrame: takesFrame && includeFrame)
                }
                .keyboardShortcut(.return, modifiers: [.command]).disabled(invalid)
            }
        }
        .disabled(studio.busy != nil)
        .interactiveDismissDisabled()
        .font(Theme.mono(11)).padding(22).frame(width: 505).background(Theme.panel)
        .onAppear {
            bodyText = draft.existing.map { $0.comments?.last?.text ?? $0.text } ?? ""
            writing = true
        }
    }

    private var summary: some View {
        let time = draft.existing?.time ?? draft.at
        let rect = draft.existing?.region ?? draft.region
        return HStack(spacing: 12) {
            if let frame = draft.frame {
                Image(decorative: frame.image, scale: 1).resizable().scaledToFit()
                    .overlay {
                        if let rect {
                            GeometryReader { geo in
                                let box = rect.rect(in: CGRect(origin: .zero, size: geo.size))
                                Rectangle().stroke(Theme.amber, lineWidth: 1.5)
                                    .frame(width: box.width, height: box.height).position(x: box.midX, y: box.midY)
                            }
                        }
                    }.frame(width: 134, height: 84)
            }
            VStack(alignment: .leading, spacing: 5) {
                if let code = draft.existing?.sceneNumber ?? draft.sceneNumber {
                    Text("Scene \(code)  \((draft.existing?.sceneTime ?? draft.sceneTime)?.clock ?? "")").foregroundStyle(Theme.phosphor)
                }
                if let path = draft.existing?.source?.path ?? draft.source?.take.path {
                    Text(path).lineLimit(2).truncationMode(.middle)
                    Text(verbatim: "\(time.clock) · \(time.value)/\(time.timescale)s").foregroundStyle(Theme.cyan)
                } else if (draft.existing?.overlay ?? draft.overlay)?.card != nil {
                    Text("Title card").foregroundStyle(Theme.cyan)
                } else if draft.wholeScene || draft.existing?.wholeScene == true {
                    Text("The agent gets the scene with its pictures and takes").foregroundStyle(Theme.dim)
                } else { Text("Placeholder · no source frame").foregroundStyle(Theme.amber) }
                if let line = (draft.existing?.overlay ?? draft.overlay)?.lyric {
                    Text(line.text).lineLimit(2).foregroundStyle(Theme.lilac)
                }
                if let cut = draft.cutTime ?? draft.existing?.cutTime {
                    Text("From cut · \(cut.clock)").foregroundStyle(Theme.dim)
                }
                if let end = draft.existing?.end ?? draft.end { Text("To \(end.clock) · exclusive") }
                if let rect { Text("Box \(rect.x), \(rect.y) · \(rect.width) × \(rect.height) px").foregroundStyle(Theme.amber) }
            }
        }
    }
}

extension MediaEffect {
    var label: String {
        switch self {
        case .monochrome: "Monochrome"
        case .fadeIn: "Fade in"
        case .fadeOut: "Fade out"
        }
    }
}

/// One explicit action sends everything on this list. Approved scenes show what they may spend.
struct MediaBatchSheet: View {
    let model: AppModel
    let studio: MediaStudio
    @Environment(\.dismiss) private var dismiss
    @ViewState private var target: MediaRecipient?

    var body: some View {
        let reviews = studio.nextReviews, scenes = studio.nextScenes
        VStack(alignment: .leading, spacing: 12) {
            Label("Send to the agent", systemImage: "paperplane").font(.title2.bold())
            if let target, target == model.mediaRecipient(for: studio) {
                Label("\(target.name) · \(target.kind) · \(target.pane)", systemImage: "terminal").foregroundStyle(Theme.cyan)
            } else {
                Text("The session is unavailable or changed. Open this again to check the agent.").foregroundStyle(Theme.amber)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if !scenes.isEmpty {
                        Text("GENERATE · \(scenes.count) \(scenes.count == 1 ? "RUN" : "RUNS")").font(Theme.mono(10, .bold)).foregroundStyle(Theme.lilac)
                        ForEach(scenes) { scene($0) }
                    }
                    if !reviews.isEmpty {
                        Text("REVIEWS · \(reviews.count)").font(Theme.mono(10, .bold)).foregroundStyle(Theme.amber)
                        ForEach(reviews) { item($0) }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            .frame(height: 260).background(Theme.background, in: RoundedRectangle(cornerRadius: 6))
            Text(scenes.contains { $0.generation?.isLocal == false } ?
                 "Sending lets the agent spend on the runs above: one attempt each, with no retries. The agent’s own provider account pays. A busy agent gets the batch when it’s ready." :
                 "The agent works through the list and updates the storyboard. Nothing here lets it spend credits. A busy agent gets the batch when it’s ready.")
                .foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Not Yet") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Send \(studio.batchCount)") {
                    guard let target, target == model.mediaRecipient(for: studio) else { return }
                    studio.dispatchBatch(to: target, through: model.cluster)
                    dismiss()
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(target == nil || target != model.mediaRecipient(for: studio) || studio.batchCount == 0 || studio.diskProblem != nil)
            }
        }
        .onAppear { target = model.mediaRecipient(for: studio) }
        .font(.system(size: 12)).foregroundStyle(Theme.text)
        .padding(20).frame(width: 520).background(Theme.panel)
        .disabled(studio.busy != nil)
    }

    private func scene(_ shot: MediaShot) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(shot.code) · \(shot.title)").lineLimit(1)
                Text([shot.generation?.provider, shot.generation?.model].compactMap { $0 }.joined(separator: " · ")).foregroundStyle(Theme.cyan)
                let details = shot.generationDetails(studio.generationModel(of: shot))
                if !details.isEmpty { Text(details).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true) }
            }.font(Theme.mono(11))
            Spacer()
            Text(shot.generation?.isAgent == true ? "No cost" : shot.generation?.isLocal == true ? "On this Mac" : shot.generation?.estimate ?? "Price unknown")
                .font(Theme.mono(11, .semibold)).foregroundStyle(shot.generation?.isLocal == true ? Theme.dim : Theme.amber)
            MediaIcon("minus.circle", "Withdraw this approval", tint: Theme.amber) { studio.revoke(shot) }
        }
        .padding(9).background(Theme.raised, in: RoundedRectangle(cornerRadius: 5))
    }

    private func item(_ note: MediaReview) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text([studio.place(of: note)?.span?.shot.code ?? note.sceneNumber, note.wholeScene == true ? "whole scene" : (note.sceneTime ?? note.time).clock]
                .compactMap { $0 }.joined(separator: " · ")).foregroundStyle(Theme.cyan).font(Theme.mono(11))
            Text(note.request).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9).background(Theme.raised, in: RoundedRectangle(cornerRadius: 5))
    }
}
