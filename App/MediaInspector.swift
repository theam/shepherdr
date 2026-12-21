import SwiftUI
import ShepherdrCore

struct MediaInspector: View {
    @Bindable var studio: MediaStudio
    var preview = false
    private var playback: MediaPlayback { studio.playback }
    private var currentShot: MediaShot? {
        preview ? nil : studio.shot
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if preview {
                    heading("PREVIEW REVIEWS")
                    Spacer()
                } else if currentShot != nil {
                    Picker("Inspector", selection: $studio.inspector) {
                        ForEach(MediaStudio.Inspector.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
                    }.pickerStyle(.segmented).labelsHidden().controlSize(.small)
                } else {
                    heading(studio.inspector == .notes ? "REVIEW" : "ORIGINAL")
                    Spacer()
                }
                MediaIcon("xmark", "Hide inspector") {
                    if preview { studio.showsPreviewReviews = false }
                    else { studio.showsInspector = false }
                }
            }.padding(.horizontal, 12).padding(.vertical, 7)
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    if !preview && studio.inspector == .edit {
                        if let shot = currentShot { shotInfo(shot) }
                        if let source = playback.a { sourceInfo(source) }
                        if let shot = currentShot {
                            takes(shot)
                            references(shot)
                            history(shot)
                        }
                        if currentShot == nil && playback.a == nil {
                            if studio.hasMusicHere {
                                heading("AUDIO ONLY")
                                detail("The soundtrack continues over black. Review targets the original audio here.")
                            } else { detail("Choose a scene or open a file from Library.") }
                        }
                    } else { reviewPanel }
                }
                .font(Theme.mono(11)).foregroundStyle(Theme.text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 13).padding(.bottom, 14)
            }
        }
        .background(Theme.panel)
        .disabled(studio.busy != nil)
    }

    private func shotInfo(_ shot: MediaShot) -> some View {
        let index = studio.project.shots.firstIndex(where: { $0.id == shot.id }) ?? 0
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                heading("SCENE").lineLimit(1).minimumScaleFactor(0.75)
                Spacer()
                MediaIcon("arrow.up", "Move earlier") { studio.move(shot.id, to: index - 1) }.disabled(index == 0)
                MediaIcon("arrow.down", "Move later") { studio.move(shot.id, to: index + 1) }
                    .disabled(index + 1 == studio.project.shots.count)
                MediaIcon("scissors", "Split scene…") { studio.dividing = shot }
                MediaIcon("pencil", "Edit scene and duration") { studio.editingShot = shot }
                MediaIcon("minus.circle", "Remove from cut, keeping source files") { studio.remove(shot.id) }
            }
            Text(shot.title).font(Theme.mono(12, .semibold)).fixedSize(horizontal: false, vertical: true)
            HStack {
                Text(shot.code).foregroundStyle(Theme.cyan)
                Spacer()
                Text(shot.duration.length).foregroundStyle(Theme.phosphor)
            }
            if let group = shot.group { detail(group) }
            if studio.project.settings.playback == .presentation {
                detail(shot.advance == .auto ? "Continue to next scene" : "Wait for presenter")
            }
            if let card = shot.visibleCard { detail(card.isEmpty ? "Black screen" : "On screen · \(card)") }
            if let fx = shot.effects, !fx.isEmpty { detail(fx.map(\.label).joined(separator: " · ")) }
            if let audio = shot.clipAudio, audio != .auto { detail(audio == .mix ? "Include clip sound" : "Clip sound muted") }
            if !shot.notes.isEmpty { detail(shot.notes) }
            if let take = shot.selected {
                detail("In cut · \(take.name) · from \(take.inPoint.clock)")
                if let warning = take.warning { Text(warning).font(Theme.mono(10)).foregroundStyle(Theme.amber) }
            } else if shot.card == nil { detail("No selection · slate in cut") }
            if let version = studio.previous {
                Text("PREVIOUS EDIT · \(version.number)").font(Theme.mono(10, .semibold)).foregroundStyle(Theme.amber)
                detail("\(version.take?.name ?? "Placeholder") · \(version.duration.length)")
                if version.take?.sha256 == nil && version.take != nil { detail("Unpinned · shows the file currently at this path") }
            }
            if studio.surface != .scene || studio.previous != nil {
                Button("PREVIEW SCENE") { studio.showScene(shot) }.buttonStyle(ConsoleButtonStyle(tint: Theme.cyan, compact: true))
            }
            let feedback = studio.project.reviews.filter { shot.owns($0) && $0.resolved == nil }.count
            if feedback > 0 {
                Button("\(feedback) open \(feedback == 1 ? "review" : "reviews")") { studio.inspector = .notes }
                    .buttonStyle(.plain).foregroundStyle(Theme.amber)
            }
            Divider()
        }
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
            if studio.shot != nil {
                Button("USE B IN CUT") { studio.use(b, as: .select) }
                    .buttonStyle(ConsoleButtonStyle(tint: Theme.cyan)).disabled(b.loading || b.error != nil)
            }
        }
    }

    private func takes(_ shot: MediaShot) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            heading("TAKES · \(shot.takes.count)")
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
                    if let a = playback.a, a.take.id != take.id {
                        Button("B") { playback.compare(take, in: studio.root) }
                            .buttonStyle(ConsoleButtonStyle(tint: Theme.cyan, compact: true)).help("Compare with \(take.name)")
                    }
                }.help(take.path)
            }
        }
    }

    private func references(_ scene: MediaShot) -> some View {
        let refs = scene.assets ?? []
        return VStack(alignment: .leading, spacing: 6) {
            Divider()
            HStack {
                heading("LINKED ASSETS · \(refs.count)")
                Spacer()
                MediaIcon("paperclip", "Link project files", tint: Theme.cyan) { studio.chooseReferences(for: scene) }
            }
            if refs.isEmpty { detail("Link references, scripts or project files here.") }
            ForEach(refs) { ref in
                let writing = WritingFile.Format(ref.path) != nil
                HStack(spacing: 5) {
                    Button { studio.openReference(ref) } label: {
                        Label(ref.name, systemImage: writing ? "doc.text" : (MediaKind.detect(ref.path)?.symbol ?? "doc"))
                            .lineLimit(1).truncationMode(.middle).foregroundStyle(Theme.cyan)
                    }
                    .buttonStyle(.plain).help(writing ? "Open \(ref.path) in the editor" :
                        (ref.playable == nil ? "Show \(ref.path) in Finder" : ref.path))
                    Spacer(minLength: 0)
                    MediaIcon("minus", "Unlink without deleting") { studio.unlink(ref, from: scene) }
                }
            }
        }
    }

    private func history(_ scene: MediaShot) -> some View {
        let versions = scene.versions ?? []
        return VStack(alignment: .leading, spacing: 9) {
            Divider()
            heading("PREVIOUS EDITS · \(versions.count)")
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
                    if version.shotID == scene.id {
                        Button("RESTORE EDIT") { studio.restoreVersion(version, in: scene) }
                            .buttonStyle(ConsoleButtonStyle(tint: Theme.dim, compact: true))
                            .help("Restore the selection, in point and duration. Save to keep the change.")
                    } else { detail("Before split · original scene") }
                }
            }
        }
    }

    @ViewBuilder private var reviewPanel: some View {
        if let item = studio.proposal {
            heading("INCOMING")
            Text(item.message).textSelection(.enabled)
            if let noteID = item.reviewID, let note = studio.review, note.id == noteID, !note.replies.contains(item) {
                Button("SAVE REPLY") { studio.linkReply(item) }.buttonStyle(ConsoleButtonStyle())
                    .disabled(studio.diskChanged)
                detail("Adds the reply and any new take. Keeps the current cut.")
            }
            Divider()
        }
        if let note = studio.review {
            if studio.proposal == nil {
                Button { studio.listReviews() } label: {
                    Label(preview ? "All notes" : "All related reviews", systemImage: "chevron.left")
                }.buttonStyle(.plain).foregroundStyle(Theme.cyan)
            }
            heading(note.resolved == nil ? "OPEN REVIEW" : "RESOLVED")
            Text(note.text).textSelection(.enabled)
            detail("\(note.author) · \(note.created)")
            detail("\(note.source?.path ?? "Placeholder")\n\(note.time.clock)\(note.end.map { " – \($0.clock)" } ?? "")")
            if let region = note.region { detail("Box \(region.x), \(region.y) · \(region.width) × \(region.height) px") }
            if let number = note.sceneNumber { detail("Scene \(number) · \(note.sceneTime?.clock ?? "source")") }
            if let cut = note.cutTime { detail("From cut \(note.cutID?.prefix(7) ?? "") · \(cut.clock)") }
            if let sha = note.source?.sha256 { detail("SHA-256 · \(sha.prefix(14))…") }
            HStack {
                if studio.pendingReviews.contains(where: { $0.id == note.id }) {
                    Text("QUEUED").foregroundStyle(Theme.amber)
                } else if studio.stagedReviews.contains(note) {
                    Button("UNSTAGE") { studio.unstage(note) }
                        .buttonStyle(ConsoleButtonStyle(tint: Theme.amber, compact: true))
                        .help("Remove from the batch and keep the saved review")
                } else if note.resolved == nil {
                    Button("+ BATCH") { studio.stage(note) }.buttonStyle(ConsoleButtonStyle(compact: true))
                        .disabled(studio.diskChanged)
                }
                Button(note.resolved == nil ? "RESOLVE" : "REOPEN") { studio.resolve(note) }
                    .buttonStyle(ConsoleButtonStyle(tint: Theme.dim, compact: true))
                    .disabled(studio.pendingReviews.contains(note))
            }
            if note.resolved == nil && !studio.pendingReviews.contains(note) && !studio.stagedReviews.contains(note) {
                Button("Send this review separately…") { studio.sendExisting(note) }
                    .buttonStyle(.plain).foregroundStyle(Theme.cyan)
            }
            Button("Copy agent context") {
                if let text = try? note.packet(projectID: studio.project.id) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
            }.buttonStyle(.plain).foregroundStyle(Theme.cyan)
            if let overlay = note.overlay {
                if let lyric = overlay.lyric { detail("On screen · " + lyric.text) }
                if let card = overlay.card { detail(card.isEmpty ? "Black screen" : "Title card · " + card) }
                if !overlay.effects.isEmpty { detail(overlay.effects.map(\.label).joined(separator: " · ")) }
            }
            if note.framePath != nil {
                if playback.a?.isEvidence == true {
                    Button("Return to source") {
                        if let item = studio.proposal { studio.present(item) }
                        else { studio.showReview(note) }
                    }.buttonStyle(.plain).foregroundStyle(Theme.cyan)
                } else {
                    Button("View saved frame") { studio.showEvidence(note) }.buttonStyle(.plain).foregroundStyle(Theme.cyan)
                }
            }
            if let other = playback.b { alternative(other) }
            if !note.replies.isEmpty {
                Divider()
                heading("REPLIES")
                ForEach(note.replies) { item in
                    Text(item.message).textSelection(.enabled)
                    if item.candidate != nil {
                        Button("COMPARE FIX") { studio.present(item) }.buttonStyle(ConsoleButtonStyle(tint: Theme.cyan))
                    }
                }
            }
        } else if studio.proposal == nil {
            detail(preview ? "Review the current moment in the assembled cut. Add notes here and send them together from Batch." :
                    "Review this moment. On an original, drag a box or mark a range with I and O.")
            Button("NEW REVIEW") { studio.reviewHere() }.buttonStyle(ConsoleButtonStyle())
                .disabled(!playback.canReview && !studio.canReviewPreview && !playback.playing)
            let notes = studio.project.reviews.filter {
                preview ? $0.view == .finalCut :
                    (currentShot?.owns($0) == true || ($0.source != nil && $0.source?.path == playback.a?.take.path))
            }
            ForEach(notes.reversed()) { note in
                Button { studio.focusReview(note) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(note.sceneNumber ?? "Source") · \(((preview ? note.cutTime : note.sceneTime) ?? note.time).clock)").foregroundStyle(Theme.cyan)
                        Text(note.text).lineLimit(3).multilineTextAlignment(.leading)
                        if note.resolved != nil { detail("Resolved") }
                        else if studio.stagedReviews.contains(note) { detail("In batch") }
                        else if studio.pendingReviews.contains(note) { detail("Queued") }
                    }
                }.buttonStyle(.plain)
            }
        }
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

    private var text: String { draft.existing?.text ?? bodyText.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var takesFrame: Bool { (draft.overlay != nil || draft.source?.kind == .video) && draft.frame != nil }
    private var invalid: Bool { studio.busy != nil || studio.diskChanged || text.isEmpty || text.utf8.count > 16_384 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(draft.existing == nil ? "REVIEW · \(draft.view == .finalCut ? "FINAL CUT" : draft.view == .scene ? "SCENE" : "SOURCE")" : "SEND SAVED REVIEW").font(Theme.mono(13, .bold))
                .tracking(1.5).foregroundStyle(Theme.phosphor)
            summary
            if let note = draft.existing {
                ScrollView {
                    Text((try? note.packet(projectID: studio.project.id)) ?? note.text)
                        .textSelection(.enabled).font(Theme.mono(10))
                }.frame(height: 155)
            } else {
                Text("What should change?").foregroundStyle(Theme.dim)
                TextEditor(text: $bodyText).font(Theme.mono(12)).focused($writing).frame(height: 104)
                    .padding(6).scrollContentBackground(.hidden)
                    .background(Theme.background, in: RoundedRectangle(cornerRadius: 4))
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.line))
                if takesFrame { Toggle(draft.overlay == nil ? "Include a clean display frame (PNG)" : "Include the rendered frame with on-screen elements (PNG)", isOn: $includeFrame) }
            }
            let recipient = model.mediaRecipient(for: studio)
            if let target = recipient {
                Label("\(target.name) · \(target.kind) · \(target.pane)", systemImage: "terminal").foregroundStyle(Theme.cyan)
            } else {
                Text("This session is unavailable. Reconnect it before sending.").foregroundStyle(Theme.amber)
            }
            Text(draft.existing == nil ?
                 "Saves the review and current edits to storyboard.json. Add as many notes as you like, then send them together from Batch." :
                 "Only this review will be sent. If the agent is busy, delivery waits until it is ready.")
                .font(Theme.mono(10.5)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            if studio.diskChanged { Text("The project changed on disk. Reload it first.").foregroundStyle(Theme.amber) }
            if let problem = studio.problem { Text(problem).foregroundStyle(Theme.amber).lineLimit(3) }
            HStack {
                Button("Cancel") { studio.noteDraft = nil }.keyboardShortcut(.cancelAction)
                if studio.busy != nil { ProgressView().controlSize(.small) }
                Spacer()
                Button(draft.existing == nil ? "Add to Batch" : "Send to \(recipient?.name ?? "agent")") {
                    if draft.existing == nil {
                        studio.addToBatch(draft, text: text, includeFrame: takesFrame && includeFrame)
                    } else { submit(recipient) }
                }
                    .keyboardShortcut(.return, modifiers: [.command])
                    .disabled(invalid || (draft.existing != nil && recipient == nil))
            }
        }
        .disabled(studio.busy != nil)
        .interactiveDismissDisabled()
        .font(Theme.mono(11)).padding(22).frame(width: 505).background(Theme.panel)
        .onAppear { writing = true }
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

    private func submit(_ target: MediaRecipient?) {
        studio.submit(draft, text: text, includeFrame: takesFrame && includeFrame, to: target, through: model.cluster)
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

/// A dispatch is an explicit action on a visible set. Removing a note changes
/// this list only. A review and its evidence remain available in the storyboard.
struct MediaBatchSheet: View {
    let model: AppModel
    let studio: MediaStudio
    @Environment(\.dismiss) private var dismiss
    @ViewState private var includeSaved = false
    @ViewState private var target: MediaRecipient?

    private var available: [MediaReview] {
        let used = Set((studio.stagedReviews + studio.pendingReviews).map(\.id))
        return studio.project.reviews.reversed().filter { $0.resolved == nil && !used.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Review batch", systemImage: "tray.full").font(.title2.bold())
                Spacer()
                Text("\(studio.stagedReviews.count) selected").font(Theme.mono(11)).foregroundStyle(Theme.phosphor)
            }
            if let target, target == model.mediaRecipient(for: studio) {
                Label("\(target.name) · \(target.kind) · \(target.pane)", systemImage: "terminal").foregroundStyle(Theme.cyan)
            } else {
                Text("The session is unavailable or changed. Reopen Batch to check the agent.").foregroundStyle(Theme.amber)
            }
            Text("One prompt asks the agent to work through every note, report blockers and leave a reply for each review. A busy agent receives the batch when ready. You keep control of the cut and paid generations.")
                .foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if studio.stagedReviews.isEmpty {
                        Text("Use Review on a scene or the preview, or choose saved reviews below.")
                            .foregroundStyle(Theme.dim).padding(10)
                    }
                    ForEach(studio.stagedReviews) { note in item(note, selected: true) }
                    if !available.isEmpty {
                        Divider()
                        DisclosureGroup("Other open reviews (\(available.count))", isExpanded: $includeSaved) {
                            ForEach(available) { note in item(note, selected: false) }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            .frame(height: 246).background(Theme.background, in: RoundedRectangle(cornerRadius: 6))
            if !studio.pendingReviews.isEmpty {
                Text("\(studio.pendingReviews.count) reviews are already waiting for delivery.").foregroundStyle(Theme.amber)
            }
            if studio.diskChanged { Text("Reload the changed storyboard before sending.").foregroundStyle(Theme.amber) }
            else if studio.isDirty { Text("Sending will save your current storyboard edits.").foregroundStyle(Theme.amber) }
            HStack {
                Button("Keep Reviewing") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Send Batch (\(studio.stagedReviews.count))") {
                    guard let target, target == model.mediaRecipient(for: studio) else { return }
                    studio.dispatchBatch(to: target, through: model.cluster)
                    dismiss()
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(target == nil || target != model.mediaRecipient(for: studio) || studio.stagedReviews.isEmpty || studio.diskChanged)
            }
        }
        .onAppear { target = model.mediaRecipient(for: studio); includeSaved = studio.stagedReviews.isEmpty }
        .font(.system(size: 12)).foregroundStyle(Theme.text)
        .padding(20).frame(width: 520).background(Theme.panel)
        .disabled(studio.busy != nil)
    }

    private func item(_ note: MediaReview, selected: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                let origin = note.view == .finalCut ? "PREVIEW" : note.view == .scene ? "SCENE" : "SOURCE"
                let time = note.view == .finalCut ? note.cutTime : note.sceneTime
                Text("\(origin)  \(note.sceneNumber ?? "")  \((time ?? note.time).clock)").foregroundStyle(Theme.cyan).font(Theme.mono(11))
                Text(note.text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                if let path = note.source?.path {
                    Text(path).font(Theme.mono(10)).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer()
            MediaIcon(selected ? "minus.circle" : "plus.circle",
                      selected ? "Remove from batch and keep review" : "Add saved review to batch",
                      tint: selected ? Theme.amber : Theme.phosphor) {
                if selected { studio.unstage(note) } else { studio.stage(note) }
            }
        }
        .padding(9).background(Theme.raised, in: RoundedRectangle(cornerRadius: 5))
    }
}
