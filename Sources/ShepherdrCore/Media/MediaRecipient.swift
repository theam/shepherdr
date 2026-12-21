import Foundation

/// A deliberate, short-lived selection in the UI, never restored from project data. Match
/// the actual directory, not a project name that might group remote and linked worktrees.
public struct MediaRecipient: Hashable, Identifiable, Sendable {
    public static let maximumPromptBytes = 64 * 1024
    public let id: Agent.ID
    public let pane: String
    public let name: String
    public let workspace: String
    public let kind: String
    public let conversation: String?
    public let root: URL

    public init?(_ row: AgentRow, root: URL) {
        let agent = row.agent
        guard row.id.machineID == Machine.local.id, !row.isStale, !agent.isLaunchPending,
              let directory = agent.directory, directory.hasPrefix("/"), !agent.paneID.isEmpty else { return nil }
        let folder = MediaFiles.canonicalRoot(URL(fileURLWithPath: directory, isDirectory: true))
        guard folder.path == MediaFiles.canonicalRoot(root).path else { return nil }
        id = row.id
        pane = agent.paneID
        name = row.name
        workspace = agent.workspaceID
        kind = agent.kind
        conversation = agent.conversation
        self.root = folder
    }

    /// Re-read immediately before a single explicit prompt. Herdr accepts a pane ID, not a
    /// compare-and-send token. Never retry an uncertain result or claim it was read.
    @MainActor public func send(_ text: String, through cluster: ClusterStore) async throws {
        guard try await offer(text, through: cluster) else {
            throw MediaProblem("The agent isn’t ready. Send again when it’s idle.")
        }
    }

    /// False means the exact session is busy and no prompt was attempted.
    /// After willPrompt fires, even an error can mean Herdr accepted the prompt.
    @MainActor public func offer(_ text: String, through cluster: ClusterStore,
                                 willPrompt: @MainActor () -> Void = {},
                                 stillValid: @MainActor () -> Bool = { true }) async throws -> Bool {
        guard !text.isEmpty, text.utf8.count <= Self.maximumPromptBytes, !text.utf8.contains(0) else {
            throw MediaProblem("The review packet must be valid text up to 64 KiB.")
        }
        let start = Date()
        await cluster.refresh(machine: id.machineID)
        try Task.checkCancellation()
        guard stillValid(), (cluster.lastSuccess[id.machineID] ?? .distantPast) >= start,
              let row = cluster.agentsByID[id], MediaRecipient(row, root: root) == self else {
            throw MediaProblem("The session is unavailable or changed. Select the recipient again.")
        }
        if row.agent.state == .working || row.agent.state == .blocked { return false }
        guard row.agent.state == .idle || row.agent.state == .done else {
            throw MediaProblem("Unknown agent state. Check the session before sending.")
        }
        willPrompt()
        try await cluster.prompt(paneID: pane, text: text, onMachine: id.machineID)
        return true
    }
}
