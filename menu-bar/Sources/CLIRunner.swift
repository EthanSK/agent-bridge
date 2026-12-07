//
//  CLIRunner.swift
//  Agent Bridge menu-bar app
//
//  Finds the installed `agent-bridge` CLI and runs one read-only command on it
//  as a bounded, asynchronous child process.
//
//  Why a child process instead of reading ~/.agent-bridge directly: the CLI
//  owns the config/inbox layout and the probing policy, and its `--json` modes
//  are the stable contract. The app never reads bridge config, keys, logs or
//  message files itself.
//
//  Guarantees this file provides to the rest of the app:
//    * No shell. The CLI is started by absolute path with an argument array,
//      so nothing is ever pasted into a command string.
//    * Bounded time. Every run has a deadline. On timeout the child gets
//      SIGTERM, then SIGKILL, and the completion still fires. The UI never
//      waits forever, even if a grandchild process keeps the output pipe open.
//    * Bounded memory. stdout is capped. stderr goes straight to /dev/null, so
//      a chatty or failing CLI can't fill a pipe buffer and stall, and its
//      possibly-private diagnostics (hosts, paths) are never read or shown.
//    * Exactly one completion per run, always delivered (on a private queue;
//      callers hop to the main actor themselves).
//

import Darwin
import Foundation

/// Why a CLI call produced no usable snapshot.
///
/// Every case maps to plain, privacy-safe copy in `Copy.failureReason`. We
/// deliberately never keep stderr or raw stdout around to explain a failure.
enum CLIFailure: Error, Equatable, Sendable {
    /// No executable `agent-bridge` in any known location.
    case notFound
    /// `Process.run()` threw (bad permissions, broken interpreter line, …).
    case launchFailed
    /// The run exceeded its deadline and was stopped by us.
    case timedOut
    /// The CLI ran but exited non-zero. For `status --json` this also covers a
    /// CLI too old to know `--json` (it exits 1 with "Unknown option").
    case exitStatus(Int32)
    /// The child died from a signal we did not send.
    case signaled(Int32)
    /// stdout grew past the cap; the run was stopped and the data dropped.
    case outputTooLarge
    /// Exit 0, but stdout was not the JSON shape we expect.
    case invalidOutput
    /// We stopped the run ourselves (app quitting).
    case cancelled
}

// MARK: - Locating the CLI

/// Finds the `agent-bridge` executable without a login shell.
///
/// Apps started from Finder/launchd get a minimal PATH
/// (`/usr/bin:/bin:/usr/sbin:/sbin`) that usually lacks Homebrew and per-user
/// bin folders, so `command -v agent-bridge` semantics would fail. We search
/// the usual install locations explicitly instead of spawning `zsh -l`.
enum CLILocator {
    /// Optional `defaults write com.ethansk.agent-bridge AgentBridgeCLIPath /abs/path`
    /// override. Useful for testing against a dev checkout or a stub CLI.
    /// Only honoured when it names an absolute path to an executable file.
    static let overrideDefaultsKey = "AgentBridgeCLIPath"

    static let executableName = "agent-bridge"

    /// Ordered folders to look in, also used as the child's PATH.
    ///
    /// Order: per-user bins (~/bin, ~/.local/bin), Homebrew (Apple silicon
    /// then Intel / install.sh's default /usr/local/bin), whatever PATH we
    /// inherited, then the system folders. Only absolute entries are kept: an
    /// empty or relative PATH entry means "current folder", which would let
    /// whichever folder we run from shadow the real CLI.
    static func searchDirectories(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [String] {
        var candidates: [String] = [
            home.appendingPathComponent("bin", isDirectory: true).path,
            home.appendingPathComponent(".local/bin", isDirectory: true).path,
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin",
        ]
        if let inherited = environment["PATH"] {
            candidates += inherited.split(separator: ":").map(String.init)
        }
        candidates += ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]

        var seen = Set<String>()
        var result: [String] = []
        for raw in candidates where raw.hasPrefix("/") {
            let normalized = (raw as NSString).standardizingPath
            if seen.insert(normalized).inserted {
                result.append(normalized)
            }
        }
        return result
    }

    /// Returns the first runnable `agent-bridge`, or nil when none is installed.
    /// Cheap (a handful of stat calls), so callers re-resolve on every refresh
    /// and pick up an install/uninstall without restarting the app.
    static func locate(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL? {
        if let override = UserDefaults.standard.string(forKey: overrideDefaultsKey),
           override.hasPrefix("/") {
            let url = URL(fileURLWithPath: override)
            if isRunnableFile(url) { return url }
        }
        if let resources = Bundle.main.resourceURL {
            let packaged = resources.appendingPathComponent("bin/agent-bridge")
            if isRunnableFile(packaged) { return packaged }
        }
        for directory in searchDirectories(environment: environment, home: home) {
            let candidate = URL(fileURLWithPath: directory, isDirectory: true)
                .appendingPathComponent(executableName)
            if isRunnableFile(candidate) { return candidate }
        }
        return nil
    }

    /// Name of the CLI copy that scripts/build-menu-bar.sh places in the
    /// app's Resources folder.
    static let bundledStatusProbeName = "agent-bridge-status"

    /// The CLI copy bundled inside the app, used only for `status --json`.
    ///
    /// The build script ships the checkout's own `agent-bridge` with the app
    /// so the device view keeps working even when the installed CLI is older
    /// (no `--json`) or newer than the app. `status` only needs the bridge
    /// config, `ssh` and `perl`, so a copy outside the checkout works. The
    /// Codex inbox probe uses the packaged CLI in release apps, otherwise the
    /// installed CLI, so `codex status` can find its matching runtime. — GPT-6.1 Sol
    /// Returns nil for a bare `swiftc` build with no bundle.
    static func bundledStatusProbe() -> URL? {
        guard let url = Bundle.main.url(forResource: bundledStatusProbeName, withExtension: nil),
              isRunnableFile(url) else { return nil }
        return url
    }

    /// True for an executable regular file (following symlinks, since
    /// install.sh links /usr/local/bin/agent-bridge to the checkout).
    static func isRunnableFile(_ url: URL) -> Bool {
        let resolvedPath = url.resolvingSymlinksInPath().path
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolvedPath, isDirectory: &isDirectory),
              !isDirectory.boolValue else { return false }
        return FileManager.default.isExecutableFile(atPath: resolvedPath)
    }

    /// Environment for the child process.
    ///
    /// * PATH is widened to the same search folders, because the bash CLI
    ///   itself looks up `node` (for `codex status`), `ssh` and `perl` by name.
    /// * NO_COLOR / TERM=dumb keep any stray human output free of ANSI codes.
    /// * BASH_ENV / ENV are removed: a non-interactive bash sources $BASH_ENV
    ///   on start-up, and we never want an arbitrary startup file to run
    ///   inside a status probe.
    static func childEnvironment(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> [String: String] {
        var env = environment
        env["PATH"] = searchDirectories(environment: environment, home: home).joined(separator: ":")
        env["NO_COLOR"] = "1"
        env["TERM"] = "dumb"
        env["BASH_ENV"] = nil
        env["ENV"] = nil
        return env
    }
}

// MARK: - Running one command

/// One bounded run of the CLI.
///
/// Lifecycle (all state transitions happen on `queue`, a private serial
/// queue, so there are no data races between the pipe reader, the exit
/// handler and the timers):
///
///   start() → launched ──(stdout chunks)──▶ buffered
///                │
///                ├─ child exits ─▶ wait for stdout EOF (or `drainGrace`) ─▶ finish
///                ├─ deadline hits ─▶ SIGTERM ─(killGrace)─▶ SIGKILL ─(abandonGrace)─▶ finish
///                └─ stdout over cap ─▶ same stop sequence ─▶ finish(.outputTooLarge)
///
/// `finish` runs once, clears every handler (which also breaks the retain
/// cycles that keep this object alive while the child runs) and calls the
/// completion.
final class CLIProcessRun: @unchecked Sendable {
    typealias Completion = @Sendable (Result<Data, CLIFailure>) -> Void

    /// After the child exits, how long to keep reading for buffered output
    /// before finishing anyway. Covers grandchildren that inherited stdout.
    private static let drainGrace: TimeInterval = 0.5
    /// SIGTERM → SIGKILL delay when we stop a run.
    private static let killGrace: TimeInterval = 2.0
    /// After SIGKILL, how long to wait for the exit notification before
    /// finishing regardless. A backstop: it should never be needed.
    private static let abandonGrace: TimeInterval = 3.0

    private let queue = DispatchQueue(label: "com.ethansk.agent-bridge.cli-run", qos: .utility)
    private let process = Process()
    private let stdoutPipe = Pipe()

    private let executable: URL
    private let arguments: [String]
    private let environment: [String: String]
    private let workingDirectory: URL
    private let timeout: TimeInterval
    private let maxOutputBytes: Int
    private var completion: Completion?

    // --- State below is only touched on `queue`. ---
    private var output = Data()
    private var launched = false
    private var exited = false
    private var sawEndOfFile = false
    private var finished = false
    /// Set when *we* decided to stop the child (timeout, oversize, cancel).
    /// Takes precedence over the exit status when reporting the result.
    private var stopReason: CLIFailure?
    private var exitStatus: Int32 = 0
    private var exitReason: Process.TerminationReason = .exit

    init(
        executable: URL,
        arguments: [String],
        environment: [String: String],
        workingDirectory: URL,
        timeout: TimeInterval,
        maxOutputBytes: Int,
        completion: @escaping Completion
    ) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.workingDirectory = workingDirectory
        self.timeout = timeout
        self.maxOutputBytes = maxOutputBytes
        self.completion = completion
    }

    /// Launches the child asynchronously. Safe to call from the main thread.
    func start() {
        queue.async { self.launch() }
    }

    /// Asks a running child to stop; the completion reports `.cancelled`.
    func cancel() {
        queue.async { self.stop(because: .cancelled) }
    }

    /// Synchronous SIGTERM for app termination, where async work may never run.
    /// Never blocks for long: `queue` only ever does short, non-waiting work.
    func terminateNow() {
        queue.sync {
            guard launched, !finished, !exited else { return }
            stopReason = stopReason ?? .cancelled
            if process.isRunning { process.terminate() }
        }
    }

    // MARK: Private (always on `queue`)

    private func launch() {
        guard !finished else { return }

        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = workingDirectory
        process.qualityOfService = .utility
        // stdin from /dev/null so nothing in the CLI (bash `read`, ssh) can
        // ever wait for keyboard input that will never come.
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdoutPipe
        // stderr is discarded unread: see the file header.
        process.standardError = FileHandle.nullDevice

        // Foundation calls this on its own background queue whenever the pipe
        // has data; an empty chunk means end-of-file. We hop onto `queue` so
        // chunks are appended in order with no shared-state races.
        //
        // We never close the read handle ourselves: a handler invocation that
        // is already in flight would then hit a closed handle and raise an
        // Objective-C exception. Dropping the handler and letting the Pipe
        // deallocate (which closes the descriptor) is the safe teardown.
        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            self.queue.async { self.consume(chunk) }
        }
        process.terminationHandler = { proc in
            let status = proc.terminationStatus
            let reason = proc.terminationReason
            self.queue.async { self.childExited(status: status, reason: reason) }
        }

        do {
            try process.run()
        } catch {
            finish(.failure(.launchFailed))
            return
        }
        launched = true

        queue.asyncAfter(deadline: .now() + timeout) {
            guard !self.exited, !self.finished else { return }
            self.stop(because: .timedOut)
        }
    }

    private func consume(_ chunk: Data) {
        guard !finished else { return }
        if chunk.isEmpty {
            // End of file: the child (and anything that inherited stdout)
            // closed the pipe. Stop the handler so it isn't re-invoked.
            sawEndOfFile = true
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            if exited { finishAfterExit() }
            return
        }
        // Once we've decided to stop, ignore anything else the child prints.
        guard stopReason == nil else { return }
        if output.count + chunk.count > maxOutputBytes {
            output.removeAll(keepingCapacity: false)
            stop(because: .outputTooLarge)
            return
        }
        output.append(chunk)
    }

    private func childExited(status: Int32, reason: Process.TerminationReason) {
        guard !exited else { return }
        exited = true
        exitStatus = status
        exitReason = reason
        if sawEndOfFile {
            finishAfterExit()
        } else {
            // The last chunk may still be travelling through the readability
            // handler; give it a moment. If a grandchild holds the pipe open,
            // EOF never comes, so this grace period is also what keeps us from
            // hanging in that case.
            queue.asyncAfter(deadline: .now() + Self.drainGrace) { self.finishAfterExit() }
        }
    }

    private func finishAfterExit() {
        guard !finished else { return }
        if let stopReason {
            finish(.failure(stopReason))
            return
        }
        switch exitReason {
        case .uncaughtSignal:
            finish(.failure(.signaled(exitStatus)))
        case .exit:
            finish(exitStatus == 0 ? .success(output) : .failure(.exitStatus(exitStatus)))
        @unknown default:
            finish(.failure(.exitStatus(exitStatus)))
        }
    }

    /// Stop sequence: SIGTERM now, SIGKILL after `killGrace`, and as a last
    /// resort finish without an exit notification after `abandonGrace`.
    private func stop(because reason: CLIFailure) {
        guard launched, !finished, stopReason == nil else { return }
        stopReason = reason
        guard !exited else { return } // already gone; the exit path will finish
        if process.isRunning { process.terminate() }

        let pid = process.processIdentifier
        queue.asyncAfter(deadline: .now() + Self.killGrace) {
            guard !self.exited, !self.finished else { return }
            // Checked again right before signalling to keep the window in
            // which the PID could have been reaped and reused negligible.
            if pid > 0, self.process.isRunning { kill(pid, SIGKILL) }
            self.queue.asyncAfter(deadline: .now() + Self.abandonGrace) {
                guard !self.finished else { return }
                self.finish(.failure(reason))
            }
        }
    }

    private func finish(_ result: Result<Data, CLIFailure>) {
        guard !finished else { return }
        finished = true
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        process.terminationHandler = nil
        output = Data()
        let completion = self.completion
        self.completion = nil
        completion?(result)
    }
}
