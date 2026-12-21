import ShepherdrCore
import SwiftUI

/// Passive discovery is opt-in. The only outbound action is an explicit proposal request
/// to the agent already attached to this session, with the same identity checks as a review.
struct MediaToolsSheet: View {
    let model: AppModel
    let studio: MediaStudio
    let target: MediaRecipient
    @Environment(\.dismiss) private var dismiss
    @ViewState private var found: [MediaTool]?
    @ViewState private var provider = MediaProvider.higgsfield
    @ViewState private var output = "Video"
    @ViewState private var projectWide = false
    @ViewState private var reference = false
    @ViewState private var brief = ""
    @ViewState private var sending = false
    @ViewState private var problem: String?
    @ViewState private var generation = 0

    private var selected: MediaShot? {
        studio.surface == .finalCut ? studio.activeSpan?.shot : studio.shot
    }
    private var scene: MediaShot? { projectWide ? nil : selected }
    private var connected: Bool { model.mediaRecipient(for: studio) == target }
    private var unavailable: Bool {
        guard let found else { return true }
        let matches = found.filter { $0.provider == provider }
        return !matches.isEmpty && matches.allSatisfy { $0.status == .disabled }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Label("GENERATION TOOLS", systemImage: "waveform.badge.plus")
                    .font(Theme.mono(13, .bold)).foregroundStyle(Theme.phosphor)
                Spacer()
                if found == nil { ProgressView().controlSize(.small) }
                MediaIcon("arrow.clockwise", "Rescan local MCP settings") { generation += 1 }
                    .disabled(found == nil)
            }
            Label("\(target.name) · \(target.kind) · \(target.pane)", systemImage: "terminal").foregroundStyle(Theme.cyan)
            VStack(spacing: 5) {
                ForEach(MediaProvider.allCases) { service in option(service) }
            }
            Text("Local MCP settings only. The session may have other tools or access restrictions. Opening this panel never launches a server or checks credentials.")
                .fixedSize(horizontal: false, vertical: true).foregroundStyle(Theme.dim)
            Divider()
            HStack {
                Picker("Plan", selection: $output) {
                    ForEach(provider.outputs, id: \.self) { Text($0) }
                }
                if let selected {
                    Picker("For", selection: $projectWide) {
                        Text("Scene \(selected.code)").tag(false)
                        Text("Project").tag(true)
                    }
                }
            }
            if let take = scene?.selected {
                Toggle("Include path of selected take · \(take.name)", isOn: $reference)
                    .help("Send its local path and pinned revision to the agent. No media upload.")
            }
            TextField("Describe a single output for the agent to propose…", text: $brief, axis: .vertical)
                .textFieldStyle(.plain).lineLimit(3...5).padding(10).background(Theme.raised, in: RoundedRectangle(cornerRadius: 5))
            Text("The agent will be asked for the prompt, inputs, settings and cost of one generation. Review the proposal in the terminal. This request grants no credits, retries or upload permission.")
                .fixedSize(horizontal: false, vertical: true)
            if let problem { Text(problem).foregroundStyle(Theme.amber) }
            else if !connected { Text("Reconnect the original local agent to request a proposal.").foregroundStyle(Theme.amber) }
            else if unavailable && found != nil { Text("This provider is disabled in local settings.").foregroundStyle(Theme.amber) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Ask for proposal") { propose() }
                    .disabled(!connected || unavailable || brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .font(Theme.mono(11)).padding(22).frame(width: 554).background(Theme.panel)
        .disabled(sending).interactiveDismissDisabled(sending)
        .task(id: generation) {
            studio.playback.pause()
            found = nil
            let matches = await MediaTool.discover(kind: target.kind, root: target.root)
            guard !Task.isCancelled else { return }
            found = matches
            if generation == 0, let first = matches.first(where: { $0.status == .configured }) {
                choose(first.provider)
            }
        }
    }

    private func option(_ service: MediaProvider) -> some View {
        let matches = (found ?? []).filter { $0.provider == service }
        let statuses = matches.map { match in
            let status = switch match.status {
            case .configured: "Configured"
            case .unverified: "Name only"
            case .disabled: "Disabled"
            }
            return status + " · " + match.scope.rawValue
        }.joined(separator: ", ")
        return Button { choose(service) } label: {
            HStack(spacing: 10) {
                Image(systemName: provider == service ? "largecircle.fill.circle" : "circle")
                Text(service.rawValue).fontWeight(.semibold)
                Spacer()
                Text(statuses.isEmpty ? (found == nil ? "Checking…" : "Not detected") : statuses)
                    .foregroundStyle(matches.contains { $0.status == .configured } ? Theme.cyan : Theme.dim)
                    .lineLimit(2)
            }
            .padding(.horizontal, 12).frame(height: 34)
            .foregroundStyle(provider == service ? Theme.phosphor : Theme.text)
            .background(provider == service ? Theme.phosphor.opacity(0.08) : Theme.raised, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).help("Published MCP address · \(service.endpoint)")
    }

    private func choose(_ service: MediaProvider) {
        if provider != service { output = service.outputs.first ?? "" }
        provider = service
        problem = nil
    }

    private func propose() {
        guard !sending, connected, !unavailable else { return }
        sending = true
        Task { @MainActor in
            defer { sending = false }
            do {
                guard connected, target == studio.recipient else { throw MediaProblem("The active session changed.") }
                let request = try MediaGenerationBrief(project: studio.project, scene: scene, provider: provider,
                                                       output: output, brief: brief, includeReference: reference)
                try await target.send(request.message(), through: model.cluster)
                studio.message = "Proposal requested from \(target.name) · no generation approved"
                dismiss()
            } catch { problem = error.localizedDescription }
        }
    }
}
