import ShepherdrCore
import SwiftUI

/// Prepare a new storyboard or create its first scene. Once it has a scene,
/// the thumbnail column in MediaSidebar is the storyboard.
struct MediaBoard: View {
    let model: AppModel
    @Bindable var studio: MediaStudio
    var browseAssets: (() -> Void)?

    var body: some View {
        let count = studio.catalog?.assets.count ?? 0
        let hasFiles = studio.catalog?.hasFiles == true
        let target = model.mediaRecipient(for: studio)
        let canRequest = target != nil && !studio.diskChanged
        let canCreate = studio.revision == nil && !studio.isDirty && !studio.diskChanged
        return ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                Text(studio.hasStoryboard ? "Add your first scene" : "Start a storyboard")
                    .font(Theme.mono(20, .semibold)).foregroundStyle(Theme.text)
                if let author = studio.storyboardAuthor {
                    Text("Waiting for \(author) to publish the storyboard. It will open here.")
                        .foregroundStyle(Theme.cyan).fixedSize(horizontal: false, vertical: true)
                    Button("Stop waiting") { studio.stopWaitingForStoryboard() }
                        .buttonStyle(.plain).foregroundStyle(Theme.dim)
                        .help("Stops automatic opening. It doesn’t cancel work already sent.")
                } else if canCreate {
                    Picker("Playback", selection: $studio.creationMode) {
                        Text("Video").tag(MediaSettings.Playback.video)
                        Text("Presentation").tag(MediaSettings.Playback.presentation)
                    }.pickerStyle(.segmented)
                    Group {
                        if count > 0 {
                            Text("\(count) media \(count == 1 ? "file" : "files") found. Build a scene list from this folder or start with your own brief.")
                        } else if hasFiles {
                            Text("Your agent can use scripts and project files to plan scenes before the first render.")
                        } else {
                            Text("Start with a scene or give your agent a brief.")
                        }
                    }
                    .foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                    Group {
                        if let target {
                            Label("Ask \(target.name) · \(target.kind)", systemImage: "terminal").foregroundStyle(Theme.cyan)
                        } else {
                            Text("Choose a local session to request a storyboard.").foregroundStyle(Theme.amber)
                        }
                        if hasFiles {
                            Button("BUILD FROM FOLDER") { studio.requestBoard(importing: true, through: model.cluster) }
                                .buttonStyle(ConsoleButtonStyle(prominent: true)).disabled(!canRequest)
                        }
                        TextField("Brief or scene list…", text: $studio.storyboardBrief, axis: .vertical)
                            .lineLimit(2...5).textFieldStyle(.plain).padding(10)
                            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 4))
                        Button("CREATE FROM BRIEF") {
                            studio.requestBoard(importing: false, brief: studio.storyboardBrief, through: model.cluster)
                        }
                        .buttonStyle(ConsoleButtonStyle(tint: Theme.cyan))
                        .disabled(!canRequest || studio.storyboardBrief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Text("Sends a request to create storyboard.json. Source files stay in place.")
                            .font(Theme.mono(10)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                    }
                    Divider()
                } else if !studio.diskChanged {
                    Text("Add the first scene or open a file from Library to start the cut.")
                        .foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 12) {
                    if studio.hasStoryboard {
                        Button("+ FIRST SCENE") { studio.addPlaceholder() }.buttonStyle(ConsoleButtonStyle())
                    } else if canCreate && !studio.requestedStoryboard {
                        Button("CREATE EMPTY STORYBOARD") { studio.createEmptyBoard() }
                            .buttonStyle(ConsoleButtonStyle()).disabled(!canRequest)
                            .help("Create storyboard.json without asking the agent")
                    }
                    if count > 0 && studio.hasStoryboard, let browseAssets {
                        Button("Open library", action: browseAssets)
                            .buttonStyle(.plain).foregroundStyle(Theme.cyan)
                    }
                }
            }
            .font(Theme.mono(12)).frame(maxWidth: 450, alignment: .leading)
            .padding(28).frame(maxWidth: .infinity, alignment: .center)
        }
    }
}

struct MediaSplitSheet: View {
    let studio: MediaStudio
    let scene: MediaShot
    @ViewState private var parts = "3"
    private var count: Int { Int(parts) ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("SPLIT \(scene.code)").font(Theme.mono(14, .bold)).foregroundStyle(Theme.phosphor)
            Text(scene.title).lineLimit(2)
            HStack {
                Text("Equal scenes")
                TextField("Parts", text: $parts).frame(width: 56)
                Stepper("", value: Binding(get: { min(999, max(2, count)) }, set: { parts = String($0) }), in: 2...999)
                    .labelsHidden()
                Spacer()
                if (2...999).contains(count) { Text(String(format: "%.3fs each", scene.duration.seconds / Double(count))) }
            }
            let labels = studio.project.splitNumbers(for: scene.id, into: count)
            if let last = labels.last {
                Text(labels.count <= 6 ? labels.joined(separator: "  ·  ") : labels.prefix(3).joined(separator: "  ·  ") + "  …  " + last)
                    .foregroundStyle(Theme.cyan).lineLimit(2)
            } else { Text("Enter a number between 2 and 999.").foregroundStyle(Theme.amber) }
            Text("Each part keeps this scene’s assets. Find the original in Previous edits. Splitting a part updates the letters of its siblings.")
                .foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            if let error = studio.problem { Text(error).foregroundStyle(Theme.amber) }
            HStack {
                Spacer()
                Button("Cancel") { studio.dividing = nil }.keyboardShortcut(.cancelAction)
                Button("Split") { studio.split(scene, into: count) }
                    .keyboardShortcut(.defaultAction).disabled(!(2...999).contains(count))
            }
        }.font(Theme.mono(12)).padding(22).frame(width: 420).background(Theme.panel)
    }
}
