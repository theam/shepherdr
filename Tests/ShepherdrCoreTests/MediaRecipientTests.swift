import Foundation
import Testing
@testable import ShepherdrCore

private actor ReviewClient: HerdrClient {
    var response: MachineSnapshot
    var prompts = [String]()
    init(_ snapshot: MachineSnapshot) { response = snapshot }
    func machines() async throws -> [Machine] { [] }
    func snapshot(for machine: Machine) async throws -> MachineSnapshot { response }
    func prompt(paneID: String, text: String, on machine: Machine) async throws {
        prompts.append("\(machine.id)/\(paneID) \(text)")
    }
}

@MainActor
struct MediaRecipientTests {
    private let folder = URL(fileURLWithPath: "/srv/docs", isDirectory: true)

    private func recipient() throws -> MediaRecipient {
        let agent = try #require(try Fixture.snapshot().agents.first { $0.id.terminalID == "term-d" })
        return try #require(MediaRecipient(AgentRow(agent: agent, machineName: "Local", isStale: false), root: folder))
    }

    @Test func oneExplicitSendTargetsTheChosenLocalAgent() async throws {
        let client = ReviewClient(try Fixture.snapshot())
        let cluster = ClusterStore(client: client)
        try await recipient().send("Review 7", through: cluster)
        #expect(await client.prompts == ["local/w2:p1 Review 7"])
    }

    @Test func noFallbackToAShellRemoteOrSimilarProject() throws {
        let local = try #require(try Fixture.snapshot().agents.first { $0.id.terminalID == "term-d" })
        let remote = try #require(try Fixture.snapshot(machine: Fixture.remote).agents.first { $0.id.terminalID == "term-d" })
        #expect(MediaRecipient(AgentRow(agent: local, machineName: "Mac", isStale: true), root: folder) == nil)
        #expect(MediaRecipient(AgentRow(agent: local, machineName: "Mac", isStale: false),
                               root: URL(fileURLWithPath: "/another/docs")) == nil)
        #expect(MediaRecipient(AgentRow(agent: remote, machineName: "Remote", isStale: false), root: folder) == nil)
    }

    @Test func rechecksStateIdentityAndDirectoryBeforePrompting() async throws {
        for (original, changed) in [("done", "blocked"), ("done", "working"), ("term-d", "new-term"),
                                    ("w2:p1", "w2:p9"), ("Docs writer", "New agent"), ("/srv/docs", "/new/docs")] {
            let text = try String(decoding: Fixture.data(), as: UTF8.self).replacingOccurrences(of: original, with: changed)
            let client = ReviewClient(try HerdrJSON.snapshot(Data(text.utf8), machine: .local))
            let cluster = ClusterStore(client: client)
            let target = try recipient()
            await #expect(throws: MediaProblem.self) { try await target.send("Review 7", through: cluster) }
            #expect(await client.prompts.isEmpty)
        }
    }
}

extension MediaRecipientTests {
    @Test func aGenerationBriefOnlySendsAPlanAndExplicitContextToTheSelectedAgent() async throws {
        let take = MediaTake(path: "work/inside.mp4", sha256: String(repeating: "a", count: 64))
        let scene = MediaShot(number: "01B", title: "Test", notes: "PRIVATE NOTES", takes: [take], selectedID: take.id)
        let project = MediaProject(shots: [scene])
        let client = ReviewClient(try Fixture.snapshot())
        let cluster = ClusterStore(client: client)
        let brief = try MediaGenerationBrief(project: project, scene: scene, provider: .runway, output: "Video",
                                            brief: "One shot", includeReference: false)
        try await recipient().send(brief.message(), through: cluster)
        let messages = await client.prompts
        let sent = try #require(messages.first)
        #expect(messages.count == 1 && sent.hasPrefix("local/w2:p1"))
        #expect(sent.contains("proposalOnly") && sent.contains("01B") && sent.contains(project.id))
        #expect(!sent.contains("PRIVATE NOTES") && !sent.contains("inside.mp4"))
        let linked = try MediaGenerationBrief(project: project, scene: scene, provider: .higgsfield, output: "Video",
                                             brief: "One shot", includeReference: true)
        #expect(try linked.message().contains("work/inside.mp4"))
        #expect(throws: MediaProblem.self) {
            try MediaGenerationBrief(project: project, scene: scene, provider: .runway, output: "Music", brief: "test", includeReference: true)
        }
    }
}
