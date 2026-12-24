import CoreMedia
import SwiftUI
import ShepherdrCore

/// What two sides of the viewer show. A scene also knows the part of its file that is in
/// the cut, so two scenes can meet where one ends and the other begins.
struct MediaComparison: Equatable {
    struct Side: Equatable {
        var take: MediaTake
        var label: String
        var sceneID: String?
        /// First and last moments in the cut, on the file's own clock. None for a loose file.
        var first: MediaTime?
        var last: MediaTime?

        init(file: MediaTake) {
            take = file
            label = file.name
        }

        /// None when there is no picture to look at, such as a card or a sound.
        init?(_ take: MediaTake?, of code: String, in scene: String, duration: MediaTime) {
            guard let take, let kind = MediaKind.detect(take.path), kind != .audio else { return nil }
            self.take = take
            label = "\(code) · \(take.name)"
            sceneID = scene
            let start = kind == .image ? CMTime.zero : take.inPoint.cmTime
            first = MediaTime(start)
            // The range in the cut excludes its end.
            last = kind == .image ? first : MediaTime(max(start, start + duration.cmTime - CMTime(value: 1, timescale: 600)))
        }

        init?(scene: MediaShot) { self.init(scene.picture, of: scene.code, in: scene.id, duration: scene.duration) }
        init?(take: MediaTake, in scene: MediaShot) { self.init(take, of: scene.code, in: scene.id, duration: scene.duration) }
        init?(version: MediaSceneVersion, in scene: MediaShot) {
            self.init(version.take, of: "\(version.number) before", in: scene.id, duration: version.duration)
        }
    }

    enum Layout { case cut, starts }

    var a: Side
    var b: Side

    var isScenePair: Bool { a.sceneID != nil && b.sceneID != nil && a.sceneID != b.sceneID }
    @MainActor func shows(_ playback: MediaPlayback) -> Bool { playback.a?.take == a.take && playback.b?.take == b.take }
}

/// Moves B without moving A. Linked, both keep the distance set here.
struct MediaComparisonBar: View {
    let studio: MediaStudio
    let playback: MediaPlayback

    var body: some View {
        if let b = playback.b {
            HStack(spacing: 4) {
                Text("B").font(Theme.mono(10, .bold)).foregroundStyle(Theme.cyan).frame(width: 14)
                if b.duration.value > 0 {
                    MediaIcon("backward.frame", "Step B back") { playback.stepB(-1) }.disabled(b.loading)
                    MediaIcon("forward.frame", "Step B forward") { playback.stepB(1) }.disabled(b.loading)
                    ruler(b)
                } else { Spacer(minLength: 0) }
                if let comparison = studio.comparison, comparison.a.first != nil, comparison.b.first != nil {
                    if comparison.isScenePair {
                        Button("CUT") { studio.arrange(.cut) }
                            .help("The last frame of A beside the first frame of B")
                    }
                    Button("STARTS") { studio.arrange(.starts) }
                        .help("Both from their first frame in the cut")
                }
                if b.duration.value > 0, playback.duration.value > 0 {
                    MediaIcon(playback.linked ? "link" : "personalhotspot.slash",
                          playback.linked ? "A and B move together. Click to move A alone." : "A moves alone. Click to move both together.",
                          tint: playback.linked ? Theme.phosphor : Theme.dim) { playback.linked.toggle() }
                }
                MediaIcon("arrow.left.arrow.right", "Swap A and B") { studio.swapSides() }.disabled(!studio.canSwapSides)
            }
            .buttonStyle(ConsoleButtonStyle(tint: Theme.cyan, compact: true))
            .padding(.horizontal, 6).padding(.top, 4)
        }
    }

    private func ruler(_ b: MediaSource) -> some View {
        GeometryReader { geo in
            let width = geo.size.width, seconds = b.duration.seconds
            let ratio = min(1, max(0, playback.comparisonTime.seconds / seconds))
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.line).frame(height: 4)
                if let side = studio.comparison?.b, let first = side.first, let last = side.last {
                    Rectangle().fill(Theme.cyan.opacity(0.4))
                        .frame(width: width * max(0, min(1, last.seconds / seconds) - min(1, first.seconds / seconds)), height: 4)
                        .offset(x: width * min(1, first.seconds / seconds))
                        .help("The part in the cut")
                }
                Circle().fill(Theme.cyan).frame(width: 11, height: 11).offset(x: width * ratio - 5.5)
            }
            .frame(height: 18).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged {
                playback.moveB(to: MediaTime(seconds: seconds * min(1, max(0, $0.location.x / max(1, width)))))
            })
        }
        .frame(height: 18)
        .onWheel { playback.stepB($0) }
        .accessibilityElement()
        .accessibilityLabel("Playhead of B")
        .accessibilityValue(playback.comparisonTime.clock)
        .accessibilityAdjustableAction { playback.stepB($0 == .increment ? 1 : -1) }
    }
}

/// Everything that can go beside what is on screen.
struct MediaCompareMenu: View {
    let studio: MediaStudio

    var body: some View {
        Menu {
            if let scene = studio.comparisonScene {
                SceneComparisons(studio: studio, scene: scene)
                let takes = scene.takes.filter { $0.id != scene.selectedID }
                if !takes.isEmpty {
                    Menu("Takes of \(scene.code)") {
                        ForEach(takes) { take in
                            Button(take.name) { studio.compare(with: .init(take: take, in: scene)) }
                        }
                    }
                }
                let versions = (scene.versions ?? []).filter { $0.take != nil }
                if !versions.isEmpty {
                    Menu("Previous Edits of \(scene.code)") {
                        ForEach(versions) { version in
                            Button("\(version.number) · \(version.take?.name ?? "") · \(version.created.prefix(10))") {
                                studio.compare(with: .init(version: version, in: scene))
                            }
                        }
                    }
                }
                Divider()
            }
            Button("A File in Library…") { studio.showsLibrary = true }
        } label: { Image(systemName: "square.split.2x1") }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .frame(width: 26, height: 24).foregroundStyle(Theme.cyan)
        .help("Compare side by side with another scene, take, edit or file")
        .accessibilityLabel("Compare")
    }
}

/// The neighbours first: continuity is checked there.
struct SceneComparisons: View {
    let studio: MediaStudio
    let scene: MediaShot

    var body: some View {
        let shots = studio.project.shots
        let index = shots.firstIndex { $0.id == scene.id } ?? 0
        if index > 0 { button("Previous Scene", shots[index - 1]) }
        if index + 1 < shots.count { button("Next Scene", shots[index + 1]) }
        if shots.count > 2 {
            Menu("Another Scene") {
                ForEach(shots.filter { $0.id != scene.id }) { button(nil, $0) }
            }
        }
    }

    private func button(_ title: String?, _ other: MediaShot) -> some View {
        Button("\(title.map { "\($0) · " } ?? "")\(other.code) \(other.title)") { studio.compare(scene, with: other) }
            .disabled(MediaComparison.Side(scene: other) == nil || MediaComparison.Side(scene: scene) == nil)
    }
}
