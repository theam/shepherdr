import Foundation

/// What each session's work area looked like when you left it, so a restart brings it back: its
/// browser tabs, the selected one, whether the browser and the prompt editor were open, the
/// browser profile chosen for it, and the links collected from it. Only URLs and session
/// identifiers are saved, never prompts or terminal text.
@MainActor
public final class SessionStateStore {
    public struct State: Codable, Equatable, Sendable {
        public var tabs: [URL] = []
        public var selectedTab: Int?
        /// The browser's resource list is independent of the selected web page.
        public var showsResources: Bool?
        public var showsBrowser = false
        /// Local editor tabs are independent of web history. Optional for pre-split sessions.
        public var files: [URL]?
        public var selectedFile: Int?
        public var showsFiles: Bool?
        public var showsEditor = false
        public var resources: [SessionResource] = []
        /// The browser profile chosen for this session instead of its machine's. Absent from
        /// states saved before there were profiles.
        public var browserProfile: String?

        public init() {}

        var isEmpty: Bool {
            tabs.isEmpty && files?.isEmpty != false && showsFiles != true && !showsBrowser &&
                !showsEditor && resources.isEmpty && showsResources != false && browserProfile == nil
        }
    }

    private struct Record: Codable {
        let session: Agent.ID
        let state: State
    }

    static let storageKey = "sessionState.v1"
    static let selectionKey = "lastSession.v1"
    private let defaults: UserDefaults
    private var states: [Agent.ID: State]

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let records = defaults.data(forKey: Self.storageKey)
            .flatMap { try? JSONDecoder().decode([Record].self, from: $0) } ?? []
        states = Dictionary(records.map { ($0.session, $0.state) }, uniquingKeysWith: { first, _ in first })
    }

    public func state(for id: Agent.ID) -> State { states[id] ?? State() }

    public func set(_ state: State, for id: Agent.ID) {
        guard states[id] != state, !(state.isEmpty && states[id] == nil) else { return }
        states[id] = state.isEmpty ? nil : state
        save()
    }

    /// Drops a session that was closed.
    public func forget(_ id: Agent.ID) {
        guard states.removeValue(forKey: id) != nil else { return }
        save()
    }

    /// Sessions that chose a profile that was removed follow their machine's again.
    public func forgetBrowserProfile(_ profile: String) {
        var changed = false
        for (id, state) in states where state.browserProfile == profile {
            var updated = state
            updated.browserProfile = nil
            states[id] = updated.isEmpty ? nil : updated
            changed = true
        }
        if changed { save() }
    }

    /// Moves what was kept for sessions that came back in new terminals, as after their machine's
    /// Herdr restarted, unless a new terminal has its own already.
    public func rebind(_ moves: [Agent.ID: Agent.ID]) {
        var changed = false
        for (old, new) in moves {
            guard let state = states.removeValue(forKey: old) else { continue }
            changed = true
            if states[new] == nil { states[new] = state }
        }
        if let last = lastSelection, let new = moves[last] { lastSelection = new }
        if changed { save() }
    }

    /// The session that was open when Shepherdr quit.
    public var lastSelection: Agent.ID? {
        get { defaults.data(forKey: Self.selectionKey).flatMap { try? JSONDecoder().decode(Agent.ID.self, from: $0) } }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) { defaults.set(data, forKey: Self.selectionKey) }
            else { defaults.removeObject(forKey: Self.selectionKey) }
        }
    }

    private func save() {
        let records = states.keys.sorted { ($0.machineID, $0.terminalID) < ($1.machineID, $1.terminalID) }
            .map { Record(session: $0, state: states[$0]!) }
        if let data = try? JSONEncoder().encode(records) { defaults.set(data, forKey: Self.storageKey) }
    }
}
