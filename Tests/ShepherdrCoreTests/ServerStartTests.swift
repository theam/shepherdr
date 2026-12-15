import Testing
import Foundation
import Darwin
@testable import ShepherdrCore

/// START HERDR: starting this Mac's server from Shepherdr.
@Suite struct ServerStartTests {
    private let executable = URL(fileURLWithPath: "/test/herdr")
    private let stopped = #"{"running":false,"compatible":null}"#
    private let running = #"{"running":true,"compatible":true}"#

    @Test func testStartsADetachedServerAndWaitsUntilItAnswers() async throws {
        let runner = RecordingRunner([output(stopped), output(stopped), output(running)])
        let launcher = RecordingLauncher()
        try await CLIHerdrClient(runner: runner, launcher: launcher, executable: executable).startLocalServer()
        #expect(launcher.launches.map(\.arguments) == [["server"]])
        #expect(launcher.launches.first?.executable == executable)
        #expect(launcher.launches.first?.environment["HERDR_SESSION"] == nil)
        let asked = await runner.recordedArguments()
        #expect(asked == Array(repeating: ["status", "server", "--json"], count: 3))
    }

    @Test func testLeavesARunningServerAlone() async throws {
        let runner = RecordingRunner([output(running)])
        let launcher = RecordingLauncher()
        try await CLIHerdrClient(runner: runner, launcher: launcher, executable: executable).startLocalServer()
        #expect(launcher.launches.isEmpty)
    }

    @Test func testSaysWhenTheServerStopsAsItStarts() async {
        let runner = RecordingRunner([output(stopped), output(stopped)])
        let launcher = RecordingLauncher(exitStatus: 1)
        do {
            try await CLIHerdrClient(runner: runner, launcher: launcher, executable: executable).startLocalServer()
            Issue.record("Expected a failure")
        } catch {
            let failure = error as? HerdrFailure
            #expect(failure?.state == .notRunning)
            #expect(failure?.detail?.contains("status 1") == true)
        }
    }

    @Test func testGivesUpWhenTheServerNeverAnswers() async {
        let runner = RecordingRunner(Array(repeating: output("", stderr: "no socket", code: 1), count: 40))
        do {
            try await CLIHerdrClient(runner: runner, launcher: RecordingLauncher(), executable: executable,
                                     serverStartTimeout: 0.6).startLocalServer()
            Issue.record("Expected a failure")
        } catch {
            #expect((error as? HerdrFailure)?.message.contains("did not answer") == true)
        }
    }

    @Test func testServerEnvironmentServesTheDefaultSessionWithToolsAndUTF8() {
        let base = ["PATH": "/usr/bin:/bin:/Users/me/.local/bin", "HOME": "/Users/me", "SSH_AUTH_SOCK": "/tmp/agent",
                    "HERDR_SESSION": "agents", "HERDR_PANE_ID": "w1:p1", "HERDR_ENV": "1",
                    "__CFBundleIdentifier": "com.theagilemonkeys.Shepherdr"]
        let environment = CLIHerdrClient.serverEnvironment(herdr: URL(fileURLWithPath: "/opt/tools/herdr"),
                                                           base: base, home: "/Users/me")
        #expect(environment.keys.filter { $0.hasPrefix("HERDR_") }.isEmpty)
        #expect(environment["__CFBundleIdentifier"] == nil)
        #expect(environment["SSH_AUTH_SOCK"] == "/tmp/agent")
        #expect(environment["LANG"] == "C.UTF-8")
        #expect(environment["PATH"] == "/opt/tools:/Users/me/.local/bin:/Users/me/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin")
        let english = CLIHerdrClient.serverEnvironment(herdr: URL(fileURLWithPath: "/opt/tools/herdr"),
                                                       base: ["LANG": "en_US.UTF-8"], home: "/Users/me")
        #expect(english["LANG"] == "en_US.UTF-8")
    }

    @Test func testLauncherStartsAProgramInASessionOfItsOwnAndReapsIt() async throws {
        let sleeper = try DetachedLauncher().launch(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"],
                                                    environment: [:], directory: URL(fileURLWithPath: "/"))
        defer { kill(sleeper.pid, SIGKILL) }
        #expect(getsid(sleeper.pid) == sleeper.pid)
        #expect(getsid(sleeper.pid) != getsid(0))
        kill(sleeper.pid, SIGTERM)
        for _ in 0..<60 where sleeper.exitStatus == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(sleeper.exitStatus == 128 + SIGTERM)

        let quitter = try DetachedLauncher().launch(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "exit 3"],
                                                    environment: [:], directory: URL(fileURLWithPath: "/"))
        for _ in 0..<60 where quitter.exitStatus == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(quitter.exitStatus == 3)
    }
}

/// Records what it would start instead of starting it.
final class RecordingLauncher: DetachedLaunching, @unchecked Sendable {
    struct Launch { let executable: URL; let arguments: [String]; let environment: [String: String] }
    private let lock = NSLock()
    private var recorded: [Launch] = []
    private let exitStatus: Int32?

    init(exitStatus: Int32? = nil) { self.exitStatus = exitStatus }

    var launches: [Launch] { lock.withLock { recorded } }

    func launch(executable: URL, arguments: [String], environment: [String: String], directory: URL) throws -> DetachedProcess {
        lock.withLock { recorded.append(Launch(executable: executable, arguments: arguments, environment: environment)) }
        let process = DetachedProcess(pid: 0)
        if let exitStatus { process.ended(with: exitStatus) }
        return process
    }
}
