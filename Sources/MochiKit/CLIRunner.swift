#if os(macOS)
import Darwin
import Foundation

/// Runs a command-line program headless (the Claude Code CLI) and keeps it on a short leash:
/// its own process group, an environment built from an allow-list, the input on stdin from its own
/// thread, both outputs read on their own threads, a timeout that kills the whole group, Task
/// cancellation that does the same, and one run at a time. Nothing here blocks Swift's
/// concurrency threads: a backlog of calls each waiting on a CLI must not starve the app.
public enum CLIRunner {
    public struct Result: Sendable {
        public var status: Int32
        public var out: String
        public var err: String
        public var timedOut: Bool
    }

    /// Variables a child gets from Mochi's environment; nothing else passes through (no proxy,
    /// base URL, NODE_OPTIONS or Claude config overrides).
    public static let inherited = ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL", "SHELL"]

    public static func environment(path: String, extra: [String: String] = [:],
                                   from env: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var out = env.filter { inherited.contains($0.key) }
        out["PATH"] = path
        for (k, v) in extra { out[k] = v }
        return out
    }

    private static let gate = Gate()

    /// Runs `path` with `args` in `directory`. `exclusive`: waits its turn behind any other
    /// exclusive run (the notes); a quick check (`claude auth status`) passes `false` and never
    /// queues behind a five-minute summary.
    public static func run(_ path: String, _ args: [String], input: Data, environment: [String: String],
                           directory: String, timeout: TimeInterval, exclusive: Bool = true) async throws -> Result {
        if exclusive { try await gate.acquire() }
        defer { if exclusive { Task { await gate.release() } } }
        try Task.checkCancellation()
        let child = try Child(path: path, args: args, environment: environment, directory: directory)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Result, Error>) in
                child.start(input: input, timeout: timeout) { done.resume(with: $0) }
            }
        } onCancel: {
            child.cancel()
        }
    }

    /// One at a time, in arrival order.
    /// One at a time, in arrival order. A run cancelled while it waits leaves the line at once.
    private actor Gate {
        private var busy = false
        private var waiting: [(id: UUID, go: CheckedContinuation<Void, Error>)] = []
        func acquire() async throws {
            guard busy else { busy = true; return }
            let id = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { waiting.append((id, $0)) }
            } onCancel: {
                Task { await self.leave(id) }
            }
        }
        private func leave(_ id: UUID) {
            guard let i = waiting.firstIndex(where: { $0.id == id }) else { return }
            waiting.remove(at: i).go.resume(throwing: CancellationError())
        }
        func release() {
            if waiting.isEmpty { busy = false } else { waiting.removeFirst().go.resume() }
        }
    }

    private final class Child: @unchecked Sendable {
        let pid: pid_t
        private let stdin: Int32, stdout: Int32, stderr: Int32
        private let lock = NSLock()
        private var timedOut = false, cancelled = false, exited = false, stopReading = false

        init(path: String, args: [String], environment: [String: String], directory: String) throws {
            var inP: [Int32] = [-1, -1], outP: [Int32] = [-1, -1], errP: [Int32] = [-1, -1]
            guard pipe(&inP) == 0, pipe(&outP) == 0, pipe(&errP) == 0 else {
                for fd in inP + outP + errP where fd >= 0 { close(fd) }
                throw POSIXError(.EMFILE)
            }
            // Mochi's own ends never leak into another child (Compressor, Updater) started meanwhile.
            // No other child Mochi starts meanwhile (Compressor, Updater) may inherit any end:
            // posix_spawn's dup2 onto 0, 1 and 2 clears the flag for the child's own copies.
            for fd in inP + outP + errP { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
            var actions: posix_spawn_file_actions_t?
            posix_spawn_file_actions_init(&actions)
            defer { posix_spawn_file_actions_destroy(&actions) }
            posix_spawn_file_actions_adddup2(&actions, inP[0], 0)
            posix_spawn_file_actions_adddup2(&actions, outP[1], 1)
            posix_spawn_file_actions_adddup2(&actions, errP[1], 2)
            posix_spawn_file_actions_addchdir(&actions, directory)
            var attributes: posix_spawnattr_t?
            posix_spawnattr_init(&attributes)
            defer { posix_spawnattr_destroy(&attributes) }
            // Its own process group (killed as one), and no file of Mochi's open in it.
            posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
            posix_spawnattr_setpgroup(&attributes, 0)
            let argv = ([path] + args).map { strdup($0) } + [nil]
            let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
            defer { for p in argv + envp { free(p) } }
            var pid: pid_t = 0
            let rc = posix_spawn(&pid, path, &actions, &attributes, argv, envp)
            for fd in [inP[0], outP[1], errP[1]] { close(fd) }
            guard rc == 0 else {
                for fd in [inP[1], outP[0], errP[0]] { close(fd) }
                throw POSIXError(POSIXErrorCode(rawValue: rc) ?? .ENOENT)
            }
            self.pid = pid
            stdin = inP[1]
            stdout = outP[0]
            stderr = errP[0]
            _ = fcntl(stdin, F_SETNOSIGPIPE, 1)   // a child that exits early must not take Mochi down
        }

        /// Kills the group while the child is not yet reaped (the lock is held across both, and
        /// the waiter reaps under the same lock), so the id can never be someone else's.
        func cancel() {
            lock.lock(); defer { lock.unlock() }
            cancelled = true
            if !exited { killpg(pid, SIGKILL) }
        }

        private var out = Data(), err = Data()

        func start(input: Data, timeout: TimeInterval, completion: @escaping (Swift.Result<Result, Error>) -> Void) {
            let readers = DispatchGroup()
            for (fd, isOut) in [(stdout, true), (stderr, false)] {
                readers.enter()
                Thread.detachNewThread { [self] in
                    drain(fd, isOut: isOut)
                    readers.leave()
                }
            }
            Thread.detachNewThread { [self] in
                input.withUnsafeBytes { raw in
                    var offset = 0
                    while offset < raw.count {
                        let n = write(stdin, raw.baseAddress! + offset, raw.count - offset)
                        if n > 0 { offset += n } else if n < 0 && errno == EINTR { continue } else { break }
                    }
                }
                close(stdin)
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [self] in
                lock.lock(); defer { lock.unlock() }
                if !exited { timedOut = true; killpg(pid, SIGKILL) }
            }
            Thread.detachNewThread { [self] in
                // Wait for the exit without reaping, so the group id cannot be reused yet: then
                // whatever it started and left behind goes too, and only then reap it.
                var info = siginfo_t()
                while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) < 0 && errno == EINTR {}
                var status: Int32 = 0
                lock.lock()
                exited = true
                killpg(pid, SIGKILL)
                while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
                lock.unlock()
                // Stop reading, even if something outside the group still holds the pipe open.
                lock.lock(); stopReading = true; lock.unlock()
                _ = readers.wait(timeout: .now() + 2)
                lock.lock()
                let result = Result(status: Self.exitCode(status), out: String(decoding: out, as: UTF8.self),
                                    err: String(decoding: err, as: UTF8.self), timedOut: timedOut)
                let wasCancelled = cancelled
                lock.unlock()
                completion(wasCancelled ? .failure(CancellationError()) : .success(result))
            }
        }

        /// Reads until end of file or until told to stop, keeping what came as it comes: a chatty
        /// helper that outlives the child cannot keep this thread, and nothing read is lost.
        private func drain(_ fd: Int32, isOut: Bool) {
            var buffer = [UInt8](repeating: 0, count: 65_536)
            var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            var deadline: Date?
            while true {
                lock.lock(); let stop = stopReading; lock.unlock()
                // Told to stop: take what is already waiting in the pipe (the child's last
                // words), for 0.2 s at most, then go.
                if stop && deadline == nil { deadline = Date().addingTimeInterval(0.2) }
                if let deadline, Date() > deadline { break }
                guard poll(&poller, 1, deadline == nil ? 100 : 0) > 0 else {
                    if deadline != nil { break }
                    continue
                }
                let n = read(fd, &buffer, buffer.count)
                if n > 0 {
                    lock.lock()
                    if isOut { out.append(buffer, count: n) } else { err.append(buffer, count: n) }
                    lock.unlock()
                } else if !(n < 0 && errno == EINTR) {
                    break   // end of file
                }
            }
            close(fd)
        }

        static func exitCode(_ status: Int32) -> Int32 {
            status & 0x7f == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
        }
    }
}
#endif
