import Foundation
import Darwin

/// Starts mpv with `posix_spawn`, because Foundation's `Process` cannot give a
/// child any descriptor beyond standard input, output, and error, and mpv's
/// control connection needs one more. The setup matches `Process`: only the
/// mapped descriptors are inherited, signal dispositions and the signal mask
/// are reset, and the child leads a new process group. Arguments go straight to
/// the executable; no shell is involved.
@MainActor
final class MPVChildProcess {
    enum TerminationReason: Equatable, Sendable {
        case exit
        case uncaughtSignal
    }

    let executableURL: URL
    let arguments: [String]
    private(set) var processIdentifier: pid_t = 0
    private(set) var isRunning = false
    private var exitWasReported = false
    var terminationHandler: (@MainActor (Int32, TerminationReason) -> Void)?

    init(executableURL: URL, arguments: [String]) {
        self.executableURL = executableURL
        self.arguments = arguments
    }

    /// Starts the child. `descriptors` maps each child descriptor number to the
    /// parent descriptor it receives; every other parent descriptor is closed
    /// in the child.
    func run(
        environment: [String: String],
        currentDirectoryURL: URL?,
        descriptors: [Int32: Int32]
    ) throws {
        precondition(processIdentifier == 0, "A child process can only run once.")
        // Move sources above every target first, so one mapping can never
        // overwrite another mapping's source before it is copied.
        var sources: [Int32: Int32] = [:]
        defer { sources.values.forEach { Darwin.close($0) } }
        for (target, source) in descriptors {
            let copy = fcntl(source, F_DUPFD_CLOEXEC, 10)
            guard copy >= 0 else { throw Self.error(errno) }
            sources[target] = copy
        }

        var fileActions: posix_spawn_file_actions_t?
        let actionsResult = posix_spawn_file_actions_init(&fileActions)
        guard actionsResult == 0 else { throw Self.error(actionsResult) }
        defer { posix_spawn_file_actions_destroy(&fileActions) }
        for (target, source) in sources.sorted(by: { $0.key < $1.key }) {
            let result = posix_spawn_file_actions_adddup2(&fileActions, source, target)
            guard result == 0 else { throw Self.error(result) }
        }
        if let currentDirectoryURL {
            let result = posix_spawn_file_actions_addchdir_np(&fileActions, currentDirectoryURL.path)
            guard result == 0 else { throw Self.error(result) }
        }

        var attributes: posix_spawnattr_t?
        let attributesResult = posix_spawnattr_init(&attributes)
        guard attributesResult == 0 else { throw Self.error(attributesResult) }
        defer { posix_spawnattr_destroy(&attributes) }
        var defaultSignals = sigset_t()
        sigfillset(&defaultSignals)
        var noBlockedSignals = sigset_t()
        sigemptyset(&noBlockedSignals)
        let flags = POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF
            | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETPGROUP
        for result in [
            posix_spawnattr_setflags(&attributes, Int16(flags)),
            posix_spawnattr_setsigdefault(&attributes, &defaultSignals),
            posix_spawnattr_setsigmask(&attributes, &noBlockedSignals),
            posix_spawnattr_setpgroup(&attributes, 0)
        ] where result != 0 {
            throw Self.error(result)
        }

        let path = executableURL.path
        let argumentStrings = ([path] + arguments).map { strdup($0) }
        let environmentStrings = environment.map { strdup("\($0.key)=\($0.value)") }
        defer { (argumentStrings + environmentStrings).forEach { free($0) } }
        var argv = argumentStrings + [nil]
        var envp = environmentStrings + [nil]
        var pid: pid_t = 0
        let result = posix_spawn(&pid, path, &fileActions, &attributes, &argv, &envp)
        guard result == 0 else { throw Self.error(result) }

        processIdentifier = pid
        isRunning = true
        waitForExit(of: pid)
    }

    /// Sends SIGTERM. The exit watcher does not reap the child until the main
    /// actor handles the exit, so this PID cannot belong to another process.
    func terminate() {
        guard isRunning else { return }
        Darwin.kill(processIdentifier, SIGTERM)
    }

    private func waitForExit(of pid: pid_t) {
        // Wait without reaping. The main actor reaps in childDidExit, so a PID
        // used by terminate() always still names this child.
        let thread = Thread { [self] in
            var info = siginfo_t()
            while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) != 0, errno == EINTR {}
            Task { @MainActor in self.childDidExit() }
        }
        thread.name = "mpv Launcher child exit"
        thread.start()
    }

    private func childDidExit() {
        guard !exitWasReported else { return }
        exitWasReported = true
        var status: Int32 = 0
        while waitpid(processIdentifier, &status, 0) < 0, errno == EINTR {}
        isRunning = false
        let signal = status & 0x7F
        if signal == 0 {
            terminationHandler?((status >> 8) & 0xFF, .exit)
        } else {
            terminationHandler?(signal, .uncaughtSignal)
        }
        terminationHandler = nil
    }

    private static func error(_ code: Int32) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code))
    }
}
