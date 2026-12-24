import SwiftUI
import ShepherdrCore

/// Every version of the storyboard, whoever wrote it, and what each one would bring back.
struct MediaHistorySheet: View {
    let studio: MediaStudio
    @Environment(\.dismiss) private var dismiss
    @ViewState private var entries: [MediaHistory.Entry] = []
    @ViewState private var selected: MediaHistory.Entry?
    @ViewState private var version: MediaProject?
    @ViewState private var problem: String?
    @ViewState private var loaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Versions", systemImage: "clock.arrow.circlepath").font(.title2.bold())
            HStack(spacing: 0) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        if loaded && entries.isEmpty { Text("No versions yet.").foregroundStyle(Theme.dim).padding(8) }
                        ForEach(entries) { entry in
                            Button { selected = entry } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(entry.date.formatted(date: .abbreviated, time: .standard))
                                    Text((entry.author == .director ? "You" : "Agent or another app") + (entry == entries.first ? " · current" : ""))
                                        .font(Theme.mono(10)).foregroundStyle(entry.author == .director ? Theme.dim : Theme.lilac)
                                }
                                .padding(7).frame(maxWidth: .infinity, alignment: .leading)
                                .background(entry == selected ? Theme.phosphor.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 4))
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }.padding(6)
                }.frame(width: 215)
                Divider()
                ScrollView { comparison.padding(12).frame(maxWidth: .infinity, alignment: .leading) }
            }
            .frame(height: 360).background(Theme.background, in: RoundedRectangle(cornerRadius: 6))
            Text("Restoring brings back the scenes, sound and captions. Reviews stay as they are, and Undo Cut Edit returns to the current version.")
                .foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Restore This Version") {
                    if let selected { studio.restore(selected) }
                    dismiss()
                }.disabled(version == nil || selected == entries.first || studio.busy != nil)
            }
        }
        .font(Theme.mono(11)).foregroundStyle(Theme.text)
        .padding(20).frame(width: 660).background(Theme.panel)
        .task {
            await studio.flush()
            entries = await studio.history?.entries() ?? []
            loaded = true
            selected = entries.dropFirst().first ?? entries.first
        }
        .task(id: selected) {
            version = nil
            problem = nil
            guard let selected, let history = studio.history else { return }
            do { version = try await history.load(selected) } catch { problem = error.localizedDescription }
        }
    }

    @ViewBuilder private var comparison: some View {
        if let problem { Text(problem).foregroundStyle(Theme.amber) }
        else if let version {
            let change = MediaDifference(from: studio.project, to: version)
            VStack(alignment: .leading, spacing: 12) {
                if change.scenes.isEmpty && !change.reordered && change.other.filter({ $0 != "reviews" }).isEmpty {
                    Text("Same cut as now.").foregroundStyle(Theme.dim)
                } else {
                    HStack { Text("NOW").frame(width: 150, alignment: .leading); Text("THIS VERSION") }
                        .font(Theme.mono(9.5, .bold)).foregroundStyle(Theme.dim)
                }
                ForEach(change.scenes) { item in
                    VStack(alignment: .leading, spacing: 5) {
                        Text("\((item.after ?? item.before)?.code ?? "") · \((item.after ?? item.before)?.title ?? "")").lineLimit(1)
                        HStack(spacing: 12) {
                            picture(item.before)
                            picture(item.after)
                        }
                    }
                }
                if change.reordered { Text("Scenes in a different order").foregroundStyle(Theme.cyan) }
                ForEach(change.other.filter { $0 != "reviews" }, id: \.self) { Text("Different \($0)").foregroundStyle(Theme.cyan) }
            }
        } else if selected != nil { ProgressView().controlSize(.small) }
    }

    private func picture(_ shot: MediaShot?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let shot {
                MediaPoster(root: studio.root, path: shot.picture?.path, time: shot.picture?.inPoint ?? .zero)
                    .frame(width: 138, height: 78)
                Text("\(shot.picture?.name ?? "No picture") · \(shot.duration.length)")
                    .font(Theme.mono(9.5)).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.middle)
            } else {
                Text("Not in this version").font(Theme.mono(10)).foregroundStyle(Theme.dim).frame(width: 138, height: 78)
                    .background(Theme.raised, in: RoundedRectangle(cornerRadius: 3))
            }
        }.frame(width: 138, alignment: .leading)
    }
}
