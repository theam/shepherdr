import SwiftUI
import ShepherdrCore

extension MediaShot {
    /// The choices that change what a run gives and costs, in a line.
    func generationDetails(_ model: MediaProviders.Model?) -> String {
        let options = (generation?.options ?? [:]).sorted { $0.key < $1.key }.map { key, value in
            "\(model?.options?.first { $0.id == key }?.name ?? key) \(value)"
        }
        return ((lipSync == true ? ["Lip sync"] : []) + options).joined(separator: " · ")
    }
}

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
    private var providers: [MediaProviders.Provider] { studio.providers?.providers.filter { ![MediaGeneration.blender, MediaGeneration.agent].contains($0.name) } ?? [] }
    private var models: [MediaProviders.Model] { providers.first { $0.name == generation?.provider }?.models ?? [] }
    private var terms: String { [generation?.provider, generation?.model].compactMap { $0 }.joined(separator: " · ") }

    var body: some View {
        let preparing = studio.isPreparing(shot)
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Menu(terms.isEmpty ? "Choose a method" : terms) {
                    ForEach(providers) { provider in
                        if let models = provider.models, !models.isEmpty {
                            Menu(provider.name) {
                                ForEach(models) { item in
                                    Button(label(item)) { choose(provider.name, model: item) }
                                }
                            }
                        } else { Button(provider.name) { choose(provider.name) } }
                    }
                    if !providers.isEmpty { Divider() }
                    Button("Agent · free-form edit") { choose(MediaGeneration.agent) }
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
            }.disabled(preparing)
            if generation?.isAgent != true { choices.disabled(preparing) }
            if studio.providers == nil, generation?.isAgent != true {
                note("Ask the agent for its connected tools with the arrow. Agent and Blender work without it.")
            }
            preparation(preparing)
            if let generation {
                MediaPromptEditor(text: $prompt, placeholder: generation.isAgent ? "Describe the edit" : "Prompt for this scene", editable: !preparing).focused($writing)
                    .onChange(of: writing) { if !writing { savePrompt() } }
                    .onDisappear { savePrompt() }
                if generation.isAgent {
                    note("Say which clips to use and how, such as “Put the singer over the skyline with a chroma key”. The agent makes it with its own tools and spends nothing. Link the clips under References.")
                } else if generation.isLocal {
                    note(shot.assets(.source).contains { $0.path.lowercased().hasSuffix(".blend") } ? "Renders the linked Blender scene." :
                        "Link a .blend file in Sources, or the agent creates one.")
                } else {
                    let price = generation.estimate ?? studio.quote(shot)
                    Text("One run · \(price ?? "price unknown")").foregroundStyle(price == nil ? Theme.amber : Theme.text)
                    if price == nil, !preparing, !studio.lacksLipSync(shot) {
                        note("No price for these choices yet. Ask the agent to prepare the scene, or use the arrow to update its prices.")
                    }
                }
                if !preparing {
                    Button(generation.isLocal ? "MARK AS READY" : "APPROVE ONE RUN…") {
                        savePrompt()
                        studio.settleTerms(for: shot.id)
                        if generation.isLocal { approve() } else { confirming = true }
                    }
                    .buttonStyle(ConsoleButtonStyle(tint: Theme.lilac, prominent: true)).disabled(studio.lacksLipSync(shot) || (generation.isAgent && prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                    .confirmationDialog("Approve one paid run for \(shot.code)?", isPresented: $confirming) {
                        Button("Approve \(generation.estimate ?? "at an unknown price")") { approve() }
                    } message: {
                        Text("\([terms, shot.generationDetails(studio.generationModel(of: shot))].filter { !$0.isEmpty }.joined(separator: " · ")). It runs when you send the next batch, once, with no retries. Changing the model, its options, lip sync, the prompt, duration or files asks you again.")
                    }
                }
                if let problem = generation.problem { Text(problem).foregroundStyle(Theme.amber).fixedSize(horizontal: false, vertical: true) }
                else if generation.done != nil {
                    note(studio.generationTasks(of: shot).contains { $0.stage == .done } ? "The last run finished. Accept or reject its clip under Reviews." :
                        "The last run finished. Approve another to generate again.")
                }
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

    private func label(_ item: MediaProviders.Model) -> String {
        let price = item.estimate(item.keeping(generation?.options), lipSync: shot.lipSync == true)
        let lips = item.lipSync == true ? "lip sync" : item.lipSync == false && shot.lipSync == true ? "no lip sync" : nil
        return [item.name ?? item.id, price, lips].compactMap { $0 }.joined(separator: " · ")
    }

    private func choose(_ provider: String, model: MediaProviders.Model? = nil) {
        studio.chooseModel(provider, model: model, prompt: prompt.isEmpty ? nil : prompt, for: shot.id)
    }

    /// Lip sync belongs to the scene. The rest is what the chosen model offers, plus whatever
    /// the agent proposed outside that list.
    @ViewBuilder private var choices: some View {
        let item = studio.generationModel(of: shot)
        Toggle(isOn: Binding(get: { shot.lipSync == true }, set: { studio.setLipSync($0, for: shot.id) })) {
            Label(shot.lipSync == true ? "Lip sync proposed" : "Lip sync", systemImage: "mouth").foregroundStyle(shot.lipSync == true ? Theme.phosphor : Theme.text).frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch).controlSize(.mini).tint(Theme.phosphor)
        .help("Someone speaks on camera and their lips must follow the voice. It can change the price.")
        if shot.lipSync == true {
            if studio.lacksLipSync(shot) {
                Text("\(item?.name ?? item?.id ?? "This model") has no lip sync. Choose another model or turn it off.")
                    .foregroundStyle(Theme.amber).fixedSize(horizontal: false, vertical: true)
            } else if let generation, !generation.isLocal, item?.lipSync == nil {
                note("The agent hasn’t said whether this model does lip sync.")
            }
            if generation?.voice == nil, !(shot.assets ?? []).contains(where: { MediaKind.detect($0.path) == .audio }) {
                note("Link the voice under References, so the model can follow it.")
            }
        }
        if let base = generation?.base { note("Starts from \(base.name)\(base.at)") }
        if let voice = generation?.voice { note("Voice · \(voice.name)\(voice.at)") }
        if let generation {
            let options = item?.options ?? []
            ForEach(options) { option in
                row(option.name ?? option.id) {
                    let value = generation.options?[option.id]
                    Menu(value ?? option.default ?? "Automatic") {
                        ForEach(option.values, id: \.self) { choice in
                            Button(choice == option.default ? "\(choice) · default" : choice) {
                                studio.setOption(option.id, to: choice, for: shot.id)
                            }
                        }
                        if option.default == nil {
                            Divider()
                            Button("Automatic") { studio.setOption(option.id, to: nil, for: shot.id) }
                        }
                    }.menuStyle(.borderlessButton).fixedSize()
                }
            }
            ForEach((generation.options ?? [:]).keys.filter { key in !options.contains { $0.id == key } }.sorted(), id: \.self) { key in
                row(key) {
                    MediaOptionField(value: generation.options?[key] ?? "") { studio.setOption(key, to: $0, for: shot.id) }
                }
            }
            if item != nil, options.isEmpty, !generation.isLocal {
                note("Use the arrow to ask the agent for this model’s resolution and other options.")
            }
        }
    }

    private func row(_ title: String, @ViewBuilder control: () -> some View) -> some View {
        HStack {
            Text(title).foregroundStyle(Theme.dim).lineLimit(1)
            Spacer(minLength: 6)
            control()
        }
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

/// Stands in for Generate from the approval until the run ends: what will run, where it is and
/// the way back.
struct MediaScheduledRun: View {
    let studio: MediaStudio
    let shot: MediaShot
    let state: MediaStudio.Scheduled

    var body: some View {
        let run = shot.generation
        let terms = [run?.provider, run?.model, shot.generationDetails(studio.generationModel(of: shot)),
                     run?.isLocal == true ? nil : run?.estimate ?? "price unknown"].compactMap { $0 }.filter { !$0.isEmpty }
        VStack(alignment: .leading, spacing: 7) {
            switch state {
            case .toSend: Label("Queued to generate", systemImage: "checkmark.seal.fill").foregroundStyle(Theme.phosphor)
            case .waiting: Label("Queued to generate", systemImage: "tray.and.arrow.up").foregroundStyle(Theme.lilac)
            case .running: Label(run?.isAgent == true ? "The agent is editing it" : "The agent is generating it", systemImage: "hourglass").foregroundStyle(Theme.lilac)
            }
            Text(terms.joined(separator: " · ")).fixedSize(horizontal: false, vertical: true).textSelection(.enabled).help(run?.prompt ?? "")
            if run?.isAgent == true, let prompt = run?.prompt { Text(prompt).lineLimit(4).foregroundStyle(Theme.dim).help(prompt) }
            Group {
                switch state {
                case .toSend: Text("It starts when you press Send.")
                case .waiting: Text("It goes out when the agent is free.")
                case .running: Text("The clip appears in the cut and waits in Queue for your verdict.")
                }
            }.font(Theme.mono(10.5)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            if state == .toSend {
                Button("Withdraw to change it") { studio.revoke(shot) }.buttonStyle(.plain).foregroundStyle(Theme.cyan)
            } else if state == .running {
                Button("Stop waiting for this run") { studio.stopRun(of: shot.id) }.buttonStyle(.plain).foregroundStyle(Theme.dim)
                    .help("Doesn’t cancel a run that already started")
            }
        }
    }
}

/// Grows with the prompt up to a point, then scrolls on its own inside the panel. A prompt
/// that is already with the agent can still be read and copied.
struct MediaPromptEditor: View {
    @Binding var text: String
    var placeholder = "Prompt for this scene"
    var editable = true
    static let tallest: CGFloat = 220

    var body: some View {
        // The hidden copy gives the height. A text editor has none of its own.
        Text(text.isEmpty ? " " : text + "\n").fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 5).frame(maxWidth: .infinity, minHeight: 34, alignment: .topLeading)
            .hidden().accessibilityHidden(true)
            .frame(maxHeight: Self.tallest, alignment: .top).clipped()
            .fixedSize(horizontal: false, vertical: true)
            .overlay {
                if editable {
                    TextEditor(text: $text).scrollContentBackground(.hidden)
                        .overlay(alignment: .topLeading) {
                            if text.isEmpty {
                                Text(placeholder).foregroundStyle(Theme.dim).padding(.leading, 5).allowsHitTesting(false)
                            }
                        }
                        .accessibilityLabel(placeholder)
                } else {
                    ScrollView {
                        Text(text).foregroundStyle(Theme.dim).textSelection(.enabled)
                            .padding(.horizontal, 5).frame(maxWidth: .infinity, alignment: .topLeading)
                    }
                }
            }
            .padding(.vertical, 8).padding(.horizontal, 3)
            .background(Theme.background, in: RoundedRectangle(cornerRadius: 4))
    }
}

/// An option the agent proposed without a list of values. Clearing it removes it.
private struct MediaOptionField: View {
    let value: String
    let save: (String?) -> Void
    @ViewState private var text = ""
    @FocusState private var editing: Bool

    var body: some View {
        TextField("Automatic", text: $text).textFieldStyle(.plain).multilineTextAlignment(.trailing).frame(maxWidth: 110)
            .focused($editing).onSubmit { commit() }
            .onAppear { text = value }
            .onChange(of: value) { if !editing { text = value } }
            .onChange(of: editing) { if !editing { commit() } }
    }

    private func commit() {
        let next = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if next != value { save(next.isEmpty ? nil : next) }
    }
}
