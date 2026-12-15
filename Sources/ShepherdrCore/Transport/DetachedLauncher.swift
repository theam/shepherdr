import Foundation
import Darwin

/// A program started to outlive Shepherdr, and how it ended if it already did.
final class DetachedProcess: @unchecked Sendable {
    let pid: pid_t
    private let lock = NSLock()
    private var status: Int32?

    init(pid: pid_t) { self.pid = pid }

    /// Its exit status, once it has ended.
    var exitStatus: Int32? { lock.withLock { status } }

    func ended(with status: Int32) { lock.withLock { self.status = status } }
}

protocol DetachedLaunching: Sendable {
    func launch(executable: URL, arguments: [String], environment: [String: String], directory: URL) throws -> DetachedProcess
}

/// Starts a program that goes on after Shepherdr quits: in a session of its own, away from
/// Shepherdr's process group and signals, with its standard streams on /dev/null and none of
/// Shepherdr's other files open.
struct DetachedLauncher: DetachedLaunching {
    func launch(executable: URL, arguments: [String], environment: [String: String], directory: URL) throws -> DetachedProcess {
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT
                                                    | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))
        var none = sigset_t()
        sigemptyset(&none)
        posix_spawnattr_setsigmask(&attributes, &none)
        var all = sigset_t()
        sigfillset(&all)
        posix_spawnattr_setsigdefault(&attributes, &all)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addchdir_np(&actions, directory.path)

        var pid = pid_t()
        let result = Self.withCStrings([executable.path] + arguments) { argv in
            Self.withCStrings(environment.map { "\($0.key)=\($0.value)" }.sorted()) { envp in
                posix_spawn(&pid, executable.path, &actions, &attributes, argv, envp)
            }
        }
        guard result == 0 else { throw CommandError.launch(String(cString: strerror(result))) }

        let process = DetachedProcess(pid: pid)
        // Reap it when it ends, so it never lingers as a zombie while Shepherdr is open.
        Thread.detachNewThread {
            var status: Int32 = 0
            while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
            // As a shell reports it: the exit code, or 128 plus the signal that ended it.
            let signal = status & 0x7F
            process.ended(with: signal == 0 ? (status >> 8) & 0xFF : 128 + signal)
        }
        return process
    }

    private static func withCStrings<R>(_ strings: [String], _ body: ([UnsafeMutablePointer<CChar>?]) -> R) -> R {
        let pointers = strings.map { strdup($0) } + [nil]
        defer { pointers.forEach { free($0) } }
        return body(pointers)
    }
}
