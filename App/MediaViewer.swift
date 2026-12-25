import AVFoundation
import SwiftUI
import ShepherdrCore

private struct MediaPicture: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        let layer = AVPlayerLayer(player: player)
        layer.videoGravity = .resizeAspect
        view.layer = layer
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        if let layer = view.layer as? AVPlayerLayer, layer.player !== player { layer.player = player }
    }

    static func dismantleNSView(_ view: NSView, coordinator: ()) {
        (view.layer as? AVPlayerLayer)?.player = nil
    }
}

private struct RenderPosition: Hashable {
    let plan: ObjectIdentifier
    let time: MediaTime
    let clean: Bool
}

private struct PausedRender: View {
    let preview: MediaPreview
    let position: MediaTime
    let clean: Bool
    @ViewState private var image: CGImage?

    var body: some View {
        Color.clear.overlay {
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFit() }
        }
        .task {
            do {
                try await Task.sleep(for: .milliseconds(90))
                let frame = try await preview.displayFrame(at: position, clean: clean)
                try Task.checkCancellation()
                image = frame
            } catch {
                // Some input formats can only be presented by the underlying player.
            }
        }
    }
}

struct MediaWaveform: View {
    let peaks: [Float]
    let progress: Double
    var tint = Theme.cyan
    var selection: ClosedRange<Double>?

    var body: some View {
        Canvas { context, size in
            let count = max(1, Int(size.width / 2))
            if let selection {
                let area = CGRect(x: CGFloat(selection.lowerBound) * size.width, y: 0,
                                  width: CGFloat(selection.upperBound - selection.lowerBound) * size.width, height: size.height)
                context.fill(Path(area), with: .color(Theme.amber.opacity(0.17)))
                context.stroke(Path(area), with: .color(Theme.amber.opacity(0.8)), lineWidth: 1.5)
            }
            var before = Path(), after = Path()
            for column in 0..<count {
                let fraction = Double(column) / Double(count)
                let index = column * peaks.count / count
                let end = min(peaks.count, max(index + 1, (column + 1) * peaks.count / count))
                let peak = peaks[index..<end].max() ?? 0
                let height = max(1, min(1, CGFloat(peak)) * size.height)
                let bar = CGRect(x: CGFloat(fraction) * size.width, y: (size.height - height) / 2, width: 1.4, height: height)
                if fraction <= progress { before.addRect(bar) } else { after.addRect(bar) }
            }
            context.fill(before, with: .color(tint))
            context.fill(after, with: .color(tint.opacity(0.45)))
            if (0...1).contains(progress) {
                let cursor = CGRect(x: size.width * CGFloat(progress), y: 0, width: 1, height: size.height)
                context.fill(Path(cursor), with: .color(Theme.phosphor))
            }
        }
    }
}

struct MediaViewer: View {
    let studio: MediaStudio
    @Bindable var playback: MediaPlayback
    var inspecting = false
    @FocusState private var focused: Bool
    @ViewState private var dragging: MediaRegion?
    @ViewState private var jumping = false
    @ViewState private var guides = false

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                if playback.isCut {
                    cut
                } else if let source = playback.a {
                    HStack(spacing: 1) {
                        side(source, secondary: false)
                        if let other = playback.b { side(other, secondary: true) }
                    }
                } else {
                    notice(inspecting ? "Choose a file in Library." : "Choose a take in Library or add a placeholder scene.")
                }
                if playback.waitingForPlayback {
                    loading("Waiting for playback…").allowsHitTesting(false)
                }
            }
            .clipped()
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .onTapGesture { focused = true }
            .onWheel { playback.step(frames: $0) }
            .onKeyPress(.space) { playback.toggle(); return .handled }
            .onKeyPress(.leftArrow) {
                if let index = playback.stepIndex { playback.goToStep(index - 1, playImmediately: false) } else { step(-1) }
                return .handled
            }
            .onKeyPress(.rightArrow) {
                if playback.stepIndex != nil { playback.nextStep() } else { step(1) }
                return .handled
            }
            .onKeyPress(.upArrow) { guard !inspecting else { return .ignored }; studio.stepScene(-1); return .handled }
            .onKeyPress(.downArrow) { guard !inspecting else { return .ignored }; studio.stepScene(1); return .handled }
            .onKeyPress(.pageDown) { guard playback.stepIndex != nil else { return .ignored }; playback.nextStep(); return .handled }
            .onKeyPress(.pageUp) {
                guard let index = playback.stepIndex else { return .ignored }
                playback.goToStep(index - 1, playImmediately: false)
                return .handled
            }
            .onKeyPress("i") { if !playback.isCut { playback.markIn() }; return .handled }
            .onKeyPress("o") { if !playback.isCut { playback.markOut() }; return .handled }
            .onKeyPress("r") {
                guard !inspecting else { return .ignored }
                studio.reviewHere()
                return .handled
            }
            .onKeyPress("g") { if playback.player != nil { jumping = true }; return .handled }
            .onChange(of: playback.a?.take.id) { focused = true; dragging = nil }
            .onChange(of: playback.isCut) { focused = true }
            if let index = playback.stepIndex { presentation(index) }
            if !playback.isCut { MediaComparisonBar(studio: studio, playback: playback) }
            if playback.player != nil || playback.a?.frame != nil { controls }
        }
        .background(Theme.panel)
    }

    private func presentation(_ index: Int) -> some View {
        HStack(spacing: 8) {
            Image(systemName: playback.holding ? "pause.fill" : "rectangle.on.rectangle")
            Text("STEP \(index + 1) / \(playback.steps.count)").fixedSize()
            if playback.holding {
                Text(index + 1 == playback.steps.count ? "END" : "WAITING")
                    .foregroundStyle(Theme.amber).lineLimit(1)
            }
            Spacer(minLength: 0)
            MediaIcon("backward.end.fill", "Previous step (←)") { playback.goToStep(index - 1, playImmediately: false) }
                .disabled(index == 0)
            MediaIcon("arrow.counterclockwise", "Replay step") { playback.goToStep(index, playImmediately: true) }
            Button(index + 1 == playback.steps.count ? "RESTART" : "NEXT →") {
                if index + 1 == playback.steps.count { playback.goToStep(0, playImmediately: true) }
                else { playback.nextStep() }
                focused = true
            }.buttonStyle(ConsoleButtonStyle(tint: Theme.cyan, compact: true))
        }
        .font(Theme.mono(10, .semibold)).foregroundStyle(Theme.cyan)
        .padding(.horizontal, 12).frame(height: 32).background(Theme.raised)
        .help("Space plays, pauses or continues after a hold. Arrow keys move between steps.")
    }

    private func step(_ delta: Int) { playback.step(frames: delta) }

    @ViewBuilder private var cut: some View {
        if let player = playback.player { MediaPicture(player: player) }
        if playback.canInspectCut, let preview = playback.preview {
            // AVPlayerLayer can continue to display its previous sample after a seek.
            // Replace it only with a decoded render at this exact presentation time.
            PausedRender(preview: preview, position: playback.current, clean: playback.showsClean)
                .id(RenderPosition(plan: ObjectIdentifier(preview), time: playback.current, clean: playback.showsClean))
                .allowsHitTesting(false)
        }
        if guides { MediaSafeAreas() }
        if playback.showsClean, playback.preview?.clean != nil {
            Text("CLEAN PICTURE").font(Theme.mono(10, .semibold)).foregroundStyle(Theme.amber)
                .padding(7).background(Theme.background.opacity(0.9), in: RoundedRectangle(cornerRadius: 4))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(8).allowsHitTesting(false)
        }
        if let version = studio.previous {
            VStack {
                HStack {
                    Text("PREVIOUS EDIT · \(version.number)").font(Theme.mono(10, .semibold)).foregroundStyle(Theme.amber)
                    if let scene = studio.shot {
                        Button("CURRENT EDIT") { studio.showScene(scene) }
                            .buttonStyle(ConsoleButtonStyle(tint: Theme.cyan, compact: true))
                    }
                }.padding(9).background(Theme.background.opacity(0.9), in: RoundedRectangle(cornerRadius: 4))
                Spacer()
            }.padding(.top, 8)
        }
        if playback.building { loading("Assembling draft…") }
        else if let problem = playback.cutProblem { notice(problem) }
        else if playback.stale { notice("Sources have changed. Refresh the draft before reviewing.") }
        if playback.stale && !playback.building {
            VStack {
                Spacer()
                Button("REBUILD") { studio.rebuildPreview() }
                    .buttonStyle(ConsoleButtonStyle(prominent: true)).padding()
            }
        }
    }

    private func side(_ source: MediaSource, secondary: Bool) -> some View {
        ZStack {
            Color.black
            if let error = source.error {
                notice(error)
            } else if secondary && playback.unmatched {
                notice("No matching time in B")
            } else if source.loading {
                loading("Opening…")
            } else if source.kind == .audio {
                waveform(source, secondary: secondary)
            } else if !playback.playing && source.kind == .video && (playback.seeking || source.decoding || source.frame == nil) {
                loading("Seeking…")
            } else if let frame = source.frame, !playback.playing || source.kind == .image {
                still(frame, secondary: secondary)
            } else if let player = source.player {
                MediaPicture(player: player)
            }
        }
        .overlay(alignment: .topLeading) {
            HStack(spacing: 6) {
                if playback.b != nil {
                    Text(secondary ? "B" : "A").font(Theme.mono(10, .bold)).foregroundStyle(secondary ? Theme.cyan : Theme.phosphor)
                }
                Text((secondary ? studio.comparison?.b : studio.comparison?.a)?.label ?? source.take.name).lineLimit(1).truncationMode(.middle).font(Theme.mono(10))
                if source.decoding { ProgressView().controlSize(.mini) }
            }
            .allowsHitTesting(false)
            .padding(.horizontal, 7).padding(.vertical, 4)
            .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 4)).padding(8)
        }
        .overlay(alignment: .topTrailing) {
            if !secondary && studio.canReturnToEdit {
                Button("BACK TO EDIT") { studio.returnToEdit() }
                    .buttonStyle(ConsoleButtonStyle(tint: Theme.cyan, compact: true)).padding(8)
                    .help("Return to the reviewed moment in the edit")
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if secondary {
                HStack(spacing: 5) {
                    if !playback.playing, let frame = source.frame { Text(frame.time.clock).font(Theme.mono(10)) }
                    if source.player != nil && !playback.pictureOnly {
                        MediaIcon(playback.listenB ? "speaker.wave.2" : "speaker.slash", "Listen to B instead of A", tint: Theme.cyan) {
                            playback.listenB.toggle()
                        }
                    }
                    MediaIcon("xmark", "Close comparison") { playback.compare(nil) }
                }
                .padding(3).background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 4)).padding(7)
            }
        }
    }

    private func waveform(_ source: MediaSource, secondary: Bool) -> some View {
        VStack(spacing: 8) {
            MediaWaveform(peaks: source.peaks, progress: secondary && source.duration.value > 0
                          ? playback.comparisonTime.seconds / source.duration.seconds : ratio,
                          selection: secondary ? nil : audioSelection)
                .frame(maxHeight: 130)
                .contentShape(Rectangle())
                .overlay {
                    if !secondary {
                        GeometryReader { geo in
                            Color.clear.contentShape(Rectangle()).gesture(scrub(width: geo.size.width))
                        }
                    }
                }
            HStack {
                Text(source.sampleRate.map { "\($0) Hz" } ?? "Audio")
                Spacer()
                Text(source.duration.clock)
            }
            .font(Theme.mono(11)).foregroundStyle(Theme.dim)
        }
        .padding(.horizontal, 20).padding(.vertical, 32)
    }

    private var audioSelection: ClosedRange<Double>? {
        guard let start = playback.start, playback.duration.value > 0 else { return nil }
        let end = max((playback.end ?? playback.current).seconds, start.seconds)
        return (start.seconds / playback.duration.seconds)...(end / playback.duration.seconds)
    }

    private func still(_ frame: MediaFrame, secondary: Bool) -> some View {
        GeometryReader { geo in
            let size = CGSize(width: frame.width, height: frame.height)
            let bounds = AVMakeRect(aspectRatio: size, insideRect: CGRect(origin: .zero, size: geo.size))
            ZStack(alignment: .topLeading) {
                Image(decorative: frame.image, scale: 1).resizable()
                    .frame(width: bounds.width, height: bounds.height)
                    .position(x: bounds.midX, y: bounds.midY)
                if let mark = dragging ?? playback.region,
                   !secondary || (frame.width == mark.imageWidth && frame.height == mark.imageHeight) {
                    let rect = mark.rect(in: bounds)
                    Rectangle().fill(secondary ? .clear : Theme.amber.opacity(0.13))
                        .overlay(Rectangle().strokeBorder(secondary ? Theme.cyan : Theme.amber,
                                                         style: StrokeStyle(lineWidth: 2, dash: secondary ? [5, 3] : [])))
                        .frame(width: rect.width, height: rect.height)
                        .position(x: rect.midX, y: rect.midY)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 3)
                .onChanged { drag in
                    guard !secondary, playback.canMark else { return }
                    focused = true
                    dragging = MediaRegion(from: drag.startLocation, to: drag.location, in: bounds,
                                           width: frame.width, height: frame.height)
                }
                .onEnded { _ in
                    defer { dragging = nil }
                    guard !secondary, playback.canMark, let mark = dragging else { return }
                    playback.clearMarks()
                    playback.region = mark
                })
        }
    }

    private var ratio: Double {
        playback.duration.value > 0 ? min(1, max(0, playback.current.seconds / playback.duration.seconds)) : 0
    }

    private func scrub(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0).onChanged { value in
            focused = true
            let fraction = min(1, max(0, value.location.x / max(1, width)))
            playback.seek(MediaTime(seconds: fraction * playback.duration.seconds))
        }
    }

    private var ruler: some View {
        GeometryReader { geo in
            let width = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.line).frame(height: 4)
                Capsule().fill(Theme.phosphor.opacity(0.7)).frame(width: width * ratio, height: 4)
                if !playback.isCut && playback.duration.value > 0 {
                    ForEach(studio.sourceUsages) { use in
                        let left = min(1, use.start.seconds / playback.duration.seconds)
                        let right = min(1, use.end.seconds / playback.duration.seconds)
                        Rectangle().fill(Theme.cyan.opacity(0.65))
                            .frame(width: width * max(0, right - left), height: 3)
                            .offset(x: width * left, y: 5)
                            .help("\(use.span.shot.code) · \(use.start.clock) – \(use.end.clock)")
                    }
                }
                if let start = playback.start, playback.duration.value > 0 {
                    let left = start.seconds / playback.duration.seconds
                    let right = (playback.end ?? playback.current).seconds / playback.duration.seconds
                    Rectangle().fill(Theme.amber.opacity(0.6))
                        .frame(width: max(2, width * (right - left)), height: 9).offset(x: width * left)
                }
                Circle().fill(Theme.phosphor).frame(width: 11, height: 11).offset(x: width * ratio - 5.5)
            }
            .frame(height: 18).contentShape(Rectangle())
            .gesture(scrub(width: width))
            .overlay {
                ForEach(studio.reviewCues) { cue in
                    Button { studio.focusReview(cue.note) } label: {
                        RoundedRectangle(cornerRadius: 1.5).fill(studio.tint(of: cue.note).opacity(cue.exact ? 1 : 0.55))
                            .frame(width: 4, height: 12)
                            .frame(width: 11, height: 18).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .position(x: max(5, min(width - 5, width * cue.time.seconds / playback.duration.seconds)), y: 9)
                    .accessibilityLabel("Open review at \(cue.time.clock)")
                    .help("\(cue.time.clock) · \(cue.note.text)")
                }
            }
        }
        .frame(height: 18)
        .onWheel { playback.step(frames: $0) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Playhead")
        .accessibilityValue(playback.current.clock)
        .accessibilityAdjustableAction { step($0 == .increment ? 1 : -1) }
    }

    private var controls: some View {
        VStack(spacing: 3) {
            if playback.duration.value > 0 { ruler }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 3) {
                    transport
                    if playback.player != nil {
                        Text("/ \(playback.duration.clock)").font(Theme.mono(10)).foregroundStyle(Theme.dim)
                    }
                    Spacer(minLength: 6)
                    reviewActions
                }
                HStack(spacing: 2) {
                    transport
                    Spacer(minLength: 3)
                    reviewActions
                }
                VStack(spacing: 3) {
                    HStack(spacing: 2) { transport }
                    HStack(spacing: 3) { reviewActions }
                }
            }.lineLimit(1)
        }
        .padding(.horizontal, 6).padding(.top, 3).padding(.bottom, 8)
    }

    @ViewBuilder private var transport: some View {
        if playback.player != nil {
            MediaIcon("backward.frame.fill", playback.stepIndex == nil ? "Step back (←)" : "Previous frame") { step(-1) }.disabled(playback.seeking)
            MediaIcon(playback.playing ? "pause.fill" : "play.fill", playback.playing ? "Pause" : "Play (Space)",
                      tint: Theme.phosphor) { playback.toggle() }.disabled(playback.seeking)
            MediaIcon("forward.frame.fill", playback.stepIndex == nil ? "Step forward (→)" : "Next frame") { step(1) }.disabled(playback.seeking)
            MediaIcon(playback.pictureOnly ? "speaker.slash.fill" : "speaker.wave.2",
                      playback.pictureOnly ? "Enable playback sound" : "Play pictures only. Export keeps its sound.",
                      tint: playback.pictureOnly ? Theme.amber : Theme.dim) {
                playback.toggleSound()
            }
            Button(playback.current.clock) { jumping = true }
                .buttonStyle(.plain).font(Theme.mono(11, .semibold)).foregroundStyle(Theme.text)
                .help("Go to time (G) · \(playback.current.value)/\(playback.current.timescale)")
                .popover(isPresented: $jumping) {
                    MediaTimeEntry(playback: playback).onAppear { playback.pause() }
                }
        } else if playback.a?.isEvidence == true {
            Label("Saved frame · reference only", systemImage: "lock").font(Theme.mono(10)).foregroundStyle(Theme.amber)
        } else { Text("Drag to mark a region").font(Theme.mono(10)).foregroundStyle(Theme.dim) }
    }

    @ViewBuilder private var reviewActions: some View {
        if !inspecting { MediaCompareMenu(studio: studio).disabled(!studio.canCompare) }
        if playback.isCut && !inspecting {
            MediaLayersMenu(studio: studio, playback: playback, guides: $guides)
            Button("ORIGINAL") { studio.showSource() }
                .buttonStyle(ConsoleButtonStyle()).fixedSize().disabled(!studio.canShowOriginal)
                .help("Open the full file at this edit position. Cyan marks show the parts used in the cut.")
            if studio.activeSpan != nil && studio.hasMusicHere {
                MediaIcon("waveform", "Review the soundtrack at the playhead", tint: Theme.cyan) {
                    studio.showSource(soundtrack: true, review: true)
                }
            }
            Button("REVIEW") { studio.reviewHere() }
                .buttonStyle(ConsoleButtonStyle(prominent: true)).fixedSize().disabled(!studio.canReviewPreview && !playback.playing)
                .help("Add a review of this moment (R)")
        } else if playback.a?.isEvidence != true {
            if playback.player != nil {
                Button("IN") { playback.markIn() }
                    .buttonStyle(ConsoleButtonStyle(tint: playback.start == nil ? Theme.dim : Theme.amber, compact: true))
                    .disabled(!playback.canMark).help("Mark in on a paused source (I)")
                Button("OUT") { playback.markOut() }
                    .buttonStyle(ConsoleButtonStyle(tint: playback.end == nil ? Theme.dim : Theme.amber, compact: true))
                    .disabled(!playback.canMark || playback.start == nil || playback.current.cmTime <= (playback.start ?? .zero).cmTime)
                    .help("Mark out, exclusive (O)")
                MediaIcon("repeat", "Loop the marked range", tint: playback.loop ? Theme.phosphor : Theme.dim) {
                    playback.loop.toggle()
                }.disabled(playback.end == nil)
            }
            if playback.start != nil || playback.region != nil {
                MediaIcon("xmark.circle", "Clear marks") { playback.clearMarks() }
            }
            if !inspecting {
                Button("REVIEW") { studio.reviewHere() }
                    .buttonStyle(ConsoleButtonStyle(prominent: true)).fixedSize().disabled(!playback.canReview && !playback.playing)
                    .help("Pause and drag a box or mark an interval, then add a review (R)")
            }
        }
    }

    private func notice(_ text: String) -> some View {
        Text(text).font(Theme.mono(11)).foregroundStyle(Theme.dim)
            .multilineTextAlignment(.center).padding(14).background(.black.opacity(0.85)).padding()
    }

    private func loading(_ text: String) -> some View {
        HStack(spacing: 9) { ProgressView().controlSize(.small); Text(text).font(Theme.mono(11)) }
            .padding(12).background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 6))
    }
}

private struct MediaTimeEntry: View {
    let playback: MediaPlayback
    @ViewState private var text = ""
    @FocusState private var editing: Bool
    @Environment(\.dismiss) private var dismiss

    private var position: MediaTime? {
        guard let time = MediaTime(position: text, sampleRate: playback.a?.sampleRate),
              time.cmTime <= playback.duration.cmTime else { return nil }
        return time
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("GO TO TIME").font(Theme.mono(11, .bold)).foregroundStyle(Theme.phosphor)
            TextField("00:00.000", text: $text).focused($editing)
                .font(Theme.mono(12)).onSubmit { go() }
            Text(playback.a?.sampleRate != nil
                ? "Seconds, mm:ss, ticks/scale or #sample"
                : "Seconds, mm:ss or ticks/scale")
                .font(Theme.mono(10)).foregroundStyle(Theme.dim)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Go") { go() }.disabled(position == nil)
            }
        }
        .padding(14).frame(width: 290).background(Theme.panel)
        .onAppear { editing = true }
    }

    private func go() {
        guard let position else { return }
        playback.seek(position)
        dismiss()
    }
}

/// One wheel notch moves one frame. A trackpad needs a short drag per frame. Horizontal
/// scrolling stays with whatever scrolls under the pointer.
private struct WheelReader: NSViewRepresentable {
    let moved: (Int) -> Void

    final class Coordinator {
        var moved: (Int) -> Void = { _ in }
        var monitor: Any?
        var pending: CGFloat = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(), coordinator = context.coordinator
        coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak view, weak coordinator] event in
            guard let view, let coordinator, let window = view.window, event.window === window, window.attachedSheet == nil,
                  view.visibleRect.contains(view.convert(event.locationInWindow, from: nil)),
                  abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) else { return event }
            // The playhead stops with the fingers.
            guard event.momentumPhase.isEmpty else { return nil }
            let steps = WheelSteps.count(delta: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas, pending: &coordinator.pending)
            if event.phase == .ended || event.phase == .cancelled { coordinator.pending = 0 }
            if steps != 0 { coordinator.moved(steps) }
            return nil
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { context.coordinator.moved = moved }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
        coordinator.monitor = nil
    }
}

enum WheelSteps {
    static let pointsPerFrame: CGFloat = 8

    /// Scrolling down goes forward, like reading.
    static func count(delta: CGFloat, precise: Bool, pending: inout CGFloat) -> Int {
        guard precise else { return delta == 0 ? 0 : (delta < 0 ? 1 : -1) * max(1, Int(abs(delta).rounded())) }
        if pending * delta < 0 { pending = 0 }
        pending += delta
        let steps = Int(pending / pointsPerFrame)
        pending -= CGFloat(steps) * pointsPerFrame
        return -steps
    }
}

extension View {
    func onWheel(_ moved: @escaping (Int) -> Void) -> some View { background(WheelReader(moved: moved)) }
}
