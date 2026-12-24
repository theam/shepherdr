import SwiftUI
import ShepherdrCore

/// How to produce this scene's clip, and the director's approval to run it once. The list of
/// tools comes from the agent, the only one that knows what its session can reach.
struct MediaGenerationPanel: View {
    let model: AppModel
    let studio: MediaStudio
    let shot: MediaShot
    @ViewState private var prompt = ""
    @ViewState private var confirming = false
    @FocusState private var writing: Bool

    private var generation: MediaGeneration? { shot.generation }
    private var providers: [MediaProviders.Provider] { studio.providers?.providers.filter { $0.name != MediaGeneration.blender } ?? [] }
    private var models: [MediaProviders.Model] { providers.first { $0.name == generation?.provider }?.models ?? [] }
    private var terms: String { [generation?.provider, generation?.model].compactMap { $0 }.joined(separator: " · ") }

    var body: some View {
        let preparing = studio.isPreparing(shot), approved = studio.isApproved(shot)
        let running = generation?.isRunning == true
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Menu(terms.isEmpty ? "Choose a method" : terms) {
                    ForEach(providers) { provider in
                        if let models = provider.models, !models.isEmpty {
                            Menu(provider.name) {
                                ForEach(models) { item in
                                    Button((item.name ?? item.id) + (item.estimate.map { " · \($0)" } ?? "")) {
                                        choose(provider.name, model: item.id, estimate: item.estimate)
                                    }
                                }
                            }
                        } else { Button(provider.name) { choose(provider.name) } }
                    }
                    if !providers.isEmpty { Divider() }
                    Button("Blender, on this Mac") { choose(MediaGeneration.blender) }
                    if generation != nil {
                        Divider()
                        Button("None") { studio.setGeneration(nil, for: shot.id) }
                    }
                }.menuStyle(.borderlessButton).fixedSize()
                Spacer(minLength: 0)
                MediaIcon("arrow.clockwise", "Ask the agent which tools, models and prices it has. Spends nothing.", tint: Theme.cyan) {
                    studio.requestProviders(through: model.cluster)
                }.disabled(model.mediaRecipient(for: studio) == nil)
            }.disabled(running || preparing)
            if studio.providers == nil {
                note("Ask the agent for its connected tools with the arrow. Blender works without it.")
            }
            if !running && !approved { preparation(preparing) }
            if let generation {
                TextField("Prompt for this scene", text: $prompt, axis: .vertical).lineLimit(2...6).textFieldStyle(.plain)
                    .padding(8).background(Theme.background, in: RoundedRectangle(cornerRadius: 4)).focused($writing)
                    .onChange(of: writing) { if !writing { savePrompt() } }
                    .onDisappear { savePrompt() }
                    .disabled(running || preparing)
                if generation.isLocal {
                    note(shot.assets(.source).contains { $0.path.lowercased().hasSuffix(".blend") } ? "Renders the linked Blender scene." :
                        "Link a .blend file in Sources, or the agent creates one.")
                } else {
                    Text("One run · \(generation.estimate ?? "price unknown")").foregroundStyle(generation.estimate == nil ? Theme.amber : Theme.text)
                }
                if running {
                    Label("Sent to generate", systemImage: "hourglass").foregroundStyle(Theme.lilac)
                    Button("Stop waiting for this run") {
                        var next = generation
                        next.problem = "Stopped waiting"
                        studio.setGeneration(next, for: shot.id)
                    }.buttonStyle(.plain).foregroundStyle(Theme.dim).help("Doesn’t cancel a run that already started")
                } else if approved {
                    HStack {
                        Label("Ready for the next batch", systemImage: "checkmark.seal.fill").foregroundStyle(Theme.phosphor)
                        Spacer()
                        Button("Withdraw") { studio.revoke(shot) }.buttonStyle(.plain).foregroundStyle(Theme.dim)
                    }
                } else if !preparing {
                    Button(generation.isLocal ? "MARK AS READY" : "APPROVE ONE RUN…") {
                        savePrompt()
                        if generation.isLocal { approve() } else { confirming = true }
                    }
                    .buttonStyle(ConsoleButtonStyle(tint: Theme.lilac, prominent: true))
                    .confirmationDialog("Approve one paid run for \(shot.code)?", isPresented: $confirming) {
                        Button("Approve \(generation.estimate ?? "at an unknown price")") { approve() }
                    } message: {
                        Text("\(terms). It runs when you send the next batch, once, with no retries. Changing the model, prompt, duration or files asks you again.")
                    }
                }
                if let problem = generation.problem { Text(problem).foregroundStyle(Theme.amber).fixedSize(horizontal: false, vertical: true) }
                else if generation.done != nil { note("The last run finished. Approve another to generate again.") }
            }
        }
        .onAppear { prompt = generation?.prompt ?? "" }
        .onChange(of: generation?.prompt) { if !writing { prompt = generation?.prompt ?? "" } }
    }

    /// The agent does the groundwork. The run itself still needs the approval below.
    @ViewBuilder private func preparation(_ preparing: Bool) -> some View {
        if preparing {
            Label(shot.preparation?.isRunning == true ? "The agent is preparing it" : "Waiting for the agent to prepare it", systemImage: "hourglass")
                .foregroundStyle(Theme.lilac)
            Button("Stop waiting") { studio.dismissPreparation(of: shot.id) }.buttonStyle(.plain).foregroundStyle(Theme.dim)
                .help("Doesn’t interrupt an agent that already started")
        } else {
            let target = model.mediaRecipient(for: studio)
            Button("ASK AGENT TO PREPARE") {
                savePrompt()
                studio.prepare(shot.id, with: target, through: model.cluster)
            }
            .buttonStyle(ConsoleButtonStyle(tint: Theme.cyan)).disabled(target == nil)
            .help("It writes the prompt, gathers the reference pictures and proposes a model and price. Spends nothing.")
            if let problem = shot.preparation?.problem {
                Text(problem).foregroundStyle(Theme.amber).fixedSize(horizontal: false, vertical: true)
            } else if let message = shot.preparation?.message { note("Agent · " + message) }
            else if generation == nil { note("It writes the prompt, gathers the pictures and proposes a model and price, without spending.") }
        }
    }

    private func choose(_ provider: String, model: String? = nil, estimate: String? = nil) {
        studio.setGeneration(MediaGeneration(provider: provider, model: model, prompt: prompt.isEmpty ? nil : prompt, estimate: estimate), for: shot.id)
    }

    private func savePrompt() {
        guard var next = studio.project.shots.first(where: { $0.id == shot.id })?.generation, !next.isRunning, (next.prompt ?? "") != prompt else { return }
        next.prompt = prompt.isEmpty ? nil : prompt
        studio.setGeneration(next, for: shot.id)
    }

    /// The prompt may have been saved a moment ago. Approve what the storyboard holds now.
    private func approve() {
        if let current = studio.project.shots.first(where: { $0.id == shot.id }) { studio.approve(current) }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(Theme.mono(10.5)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
    }
}
