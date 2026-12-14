import XCTest
@testable import MochiKit

/// The headless runner against fake `claude` scripts written at test time.
final class CLIRunnerTests: XCTestCase {
    var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appending(path: "mochi-runner-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func script(_ body: String) -> String {
        let path = dir.appending(path: "claude-\(UUID().uuidString)").path
        FileManager.default.createFile(atPath: path, contents: Data("#!/bin/sh\n\(body)\n".utf8))
        chmod(path, 0o755)
        return path
    }

    func run(_ path: String, input: Data = Data(), timeout: TimeInterval = 10,
             env: [String: String] = CLIRunner.environment(path: "/usr/bin:/bin")) async throws -> CLIRunner.Result {
        try await CLIRunner.run(path, [], input: input, environment: env, directory: dir.path, timeout: timeout)
    }

    func testLargeInputAndExitStatus() async throws {
        let input = Data(repeating: UInt8(ascii: "a"), count: 300_000)   // well past a pipe's 64 KB
        let r = try await run(script("wc -c | tr -d ' '; echo '{\"type\":\"result\",\"is_error\":true}'; exit 3"), input: input)
        XCTAssertEqual(r.out.split(separator: "\n").first, "300000")
        XCTAssertEqual(r.status, 3)
        XCTAssertFalse(r.timedOut)
    }

    func testTimeoutKillsTheGroup() async throws {
        let marker = dir.appending(path: "late").path
        let start = Date()
        let r = try await run(script("(sleep 3; touch \(marker)) & sleep 30"), timeout: 1)
        XCTAssertTrue(r.timedOut)
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        try await Task.sleep(for: .seconds(3))
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker), "the child's own child was killed too")
    }

    func testChildKeepingThePipeOpenDoesNotHang() async throws {
        let start = Date()
        let r = try await run(script("sleep 30 & echo done"))
        XCTAssertEqual(r.out.trimmingCharacters(in: .whitespacesAndNewlines), "done")
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testCancellation() async throws {
        let path = script("sleep 30")
        let start = Date()
        let d = dir.path, env = CLIRunner.environment(path: "/usr/bin:/bin")
        let task = Task { try await CLIRunner.run(path, [], input: Data(), environment: env, directory: d, timeout: 10) }
        try await Task.sleep(for: .milliseconds(300))
        task.cancel()
        do { _ = try await task.value; XCTFail("not cancelled") } catch is CancellationError {}
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testOneRunAtATime() async throws {
        let log = dir.appending(path: "log").path
        let path = script("echo start >> \(log); sleep 0.5; echo end >> \(log)")
        let d = dir.path, env = CLIRunner.environment(path: "/usr/bin:/bin")
        async let a = CLIRunner.run(path, [], input: Data(), environment: env, directory: d, timeout: 10)
        async let b = CLIRunner.run(path, [], input: Data(), environment: env, directory: d, timeout: 10)
        _ = try await (a, b)
        XCTAssertEqual(try String(contentsOfFile: log, encoding: .utf8), "start\nend\nstart\nend\n")
    }

    func testEnvironmentIsAllowListOnly() async throws {
        let env = CLIRunner.environment(path: "/usr/bin:/bin", extra: ["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1"],
                                        from: ["HOME": "/Users/x", "ANTHROPIC_BASE_URL": "https://evil", "HTTPS_PROXY": "p",
                                               "NODE_OPTIONS": "--require x", "CLAUDE_CONFIG_DIR": "/tmp/c", "LANG": "en_US.UTF-8"])
        let r = try await run(script("env"), env: env)
        let names = Set(r.out.split(separator: "\n").compactMap { $0.split(separator: "=").first.map(String.init) })
        XCTAssertTrue(names.isSubset(of: ["HOME", "LANG", "PATH", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC", "PWD", "SHLVL", "_"]), "\(names)")
        XCTAssertTrue(names.contains("HOME"))
    }

    func testChattyHelperOutsideTheGroupDoesNotHoldIt() async throws {
        // A helper in a process group of its own keeps writing to the pipe after the child exits.
        let path = script("perl -e 'setpgrp(0,0); exec \"/bin/sh\", \"-c\", \"while true; do echo x; done\"' &\necho done")
        let start = Date()
        let r = try await run(path)
        XCTAssertTrue(r.out.hasPrefix("done") || r.out.contains("done"))
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }

    func testLastWordsAreKept() async throws {
        // A child that prints a lot and exits at once: everything it wrote is read.
        let r = try await run(script("i=0; while [ $i -lt 2000 ]; do echo line$i; i=$((i+1)); done"))
        XCTAssertEqual(r.out.split(separator: "\n").count, 2000)
    }

    func testQuickCheckDoesNotQueueBehindALongRun() async throws {
        let d = dir.path, env = CLIRunner.environment(path: "/usr/bin:/bin")
        let long = script("sleep 2"), quick = script("echo ok")
        let a = Task { try await CLIRunner.run(long, [], input: Data(), environment: env, directory: d, timeout: 10) }
        try await Task.sleep(for: .milliseconds(200))
        let start = Date()
        _ = try await CLIRunner.run(quick, [], input: Data(), environment: env, directory: d, timeout: 10, exclusive: false)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
        _ = try await a.value
    }

    func testCancelledWhileWaitingLeavesAtOnce() async throws {
        let d = dir.path, env = CLIRunner.environment(path: "/usr/bin:/bin")
        let long = script("sleep 3"), next = script("echo late")
        let first = Task { try await CLIRunner.run(long, [], input: Data(), environment: env, directory: d, timeout: 10) }
        try await Task.sleep(for: .milliseconds(200))
        let start = Date()
        let waiting = Task { try await CLIRunner.run(next, [], input: Data(), environment: env, directory: d, timeout: 10) }
        try await Task.sleep(for: .milliseconds(200))
        waiting.cancel()
        do { _ = try await waiting.value; XCTFail("not cancelled") } catch is CancellationError {}
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5, "it did not wait for the run ahead")
        _ = try await first.value
    }
}
