import XCTest
@testable import MochiKit

/// Notes on a Claude subscription: finding `claude`, reading `claude -p --output-format json`, and
/// telling sign-in and plan-limit failures apart.
final class ClaudeCLITests: XCTestCase {
    func testLookupOrder() {
        XCTAssertEqual(ClaudeCLI.candidates(home: "/Users/a"), [
            "/Users/a/.local/bin/claude", "/Users/a/.claude/local/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude",
        ])
        // The first one that exists wins, whatever else is installed.
        XCTAssertEqual(ClaudeCLI.find(home: "/Users/a") { $0 == "/usr/local/bin/claude" || $0 == "/opt/homebrew/bin/claude" },
                       "/opt/homebrew/bin/claude")
        XCTAssertEqual(ClaudeCLI.find(home: "/Users/a") { _ in true }, "/Users/a/.local/bin/claude")
        XCTAssertNil(ClaudeCLI.find(home: "/Users/a") { _ in false })
    }

    func testArgumentsKeepItToOneAnswer() {
        let args = ClaudeCLI.arguments(systemFile: "/tmp/s.txt", schema: "{}", model: "m", effort: "high")
        XCTAssertEqual(args[args.firstIndex(of: "--system-prompt-file")! + 1], "/tmp/s.txt")
        XCTAssertFalse(args.contains("--system-prompt"), "the system prompt never goes in argv")
        for flag in ["-p", "--safe-mode", "--no-session-persistence", "--strict-mcp-config", "--disable-slash-commands"] {
            XCTAssertTrue(args.contains(flag), flag)
        }
        XCTAssertEqual(args[args.firstIndex(of: "--tools")! + 1], "")
        XCTAssertEqual(args[args.firstIndex(of: "--json-schema")! + 1], "{}")
        XCTAssertFalse(ClaudeCLI.arguments(systemFile: "/tmp/s.txt", schema: nil, model: "m", effort: "low").contains("--json-schema"))
    }

    func testStructuredOutput() throws {
        let out = #"{"type":"result","subtype":"success","is_error":false,"result":"{\"a\":1}","structured_output":{"a":2}}"#
        guard case .answer(let data) = ClaudeCLI.parse(stdout: out) else { return XCTFail() }
        XCTAssertEqual((try JSONSerialization.jsonObject(with: data) as? [String: Int])?["a"], 2)
    }

    func testTextAnswerInFences() throws {
        let text = "Here you go:\n```json\n{\"a\": 3}\n```"
        let line = String(decoding: try JSONSerialization.data(withJSONObject: [
            "type": "result", "subtype": "success", "is_error": false, "result": text]), as: UTF8.self)
        // Anything printed before the result line is skipped.
        guard case .answer(let data) = ClaudeCLI.parse(stdout: "warming up\n" + line + "\n") else { return XCTFail() }
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "{\"a\": 3}")
    }

    func testNotSignedIn() {
        let out = #"{"type":"result","subtype":"success","is_error":true,"result":"Not logged in · Please run /login"}"#
        XCTAssertEqual(ClaudeCLI.parse(stdout: out), .notSignedIn)
        XCTAssertEqual(ClaudeCLI.parse(stdout: "", stderr: "Invalid API key · Please run /login"), .notSignedIn)
    }

    func testPlanLimit() {
        let out = #"{"type":"result","subtype":"success","is_error":true,"result":"You've hit your limit · resets 3pm (Asia/Singapore)"}"#
        XCTAssertEqual(ClaudeCLI.parse(stdout: out), .limit(resets: "3pm (Asia/Singapore)"))
        XCTAssertEqual(ClaudeCLI.classify("Claude AI usage limit reached"), .limit(resets: nil))
        XCTAssertEqual(ClaudeCLI.classify("You've hit your weekly limit · resets Dec 14 at 9am."), .limit(resets: "Dec 14 at 9am"))
        XCTAssertEqual(ClaudeCLI.classify("Request timed out"), .serverBusy)
        XCTAssertNil(ClaudeCLI.classify("Something else entirely"))
    }

    func testOtherFailures() {
        XCTAssertEqual(ClaudeCLI.parse(stdout: "", status: 1), .failed(log: "exit 1, no result; stderr: "))
        let refusal = #"{"type":"result","subtype":"success","is_error":false,"stop_reason":"refusal","result":""}"#
        XCTAssertEqual(ClaudeCLI.parse(stdout: refusal), .refused)
        let error = #"{"type":"result","subtype":"error_during_execution","is_error":true,"result":"","errors":["API Error: 500"]}"#
        XCTAssertEqual(ClaudeCLI.parse(stdout: error), .serverBusy)
        // An error the log may see: kinds and codes, never the answer text.
        let turns = #"{"type":"result","subtype":"error_max_turns","is_error":true,"result":"Kettle quote for Varnholm","api_error_status":null}"#
        guard case .failed(let log) = ClaudeCLI.parse(stdout: turns, status: 1) else { return XCTFail() }
        XCTAssertTrue(log.contains("error_max_turns"))
        XCTAssertFalse(log.contains("Varnholm"))
        // A clean-looking answer from a run that exited non-zero is not trusted.
        let ok = #"{"type":"result","subtype":"success","is_error":false,"result":"{}","structured_output":{"a":1}}"#
        if case .answer = ClaudeCLI.parse(stdout: ok, status: 2) { XCTFail("answer from a failed run") }
    }

    func testOutdatedAndBusy() {
        XCTAssertEqual(ClaudeCLI.parse(stdout: "", stderr: "error: unknown option '--safe-mode'", status: 1), .outdated)
        XCTAssertEqual(ClaudeCLI.classify("API Error: 529 Overloaded"), .serverBusy)
        // The plan limit is not server trouble.
        XCTAssertEqual(ClaudeCLI.classify("You've hit your limit · resets 5pm"), .limit(resets: "5pm"))
    }

    func testNonObjectStructuredOutputAndManyLines() {
        // A bare string as structured_output must not crash re-serialising it: the text answer is used.
        let odd = #"{"type":"result","subtype":"success","is_error":false,"result":"{\"b\":2}","structured_output":"nope"}"#
        guard case .answer(let data) = ClaudeCLI.parse(stdout: "{\"type\":\"system\"}\n" + odd + "\n{\"type\":\"other\"}") else { return XCTFail() }
        XCTAssertEqual(String(decoding: data, as: UTF8.self), #"{"b":2}"#)
    }

    func testTrustworthyPath() {
        XCTAssertTrue(ClaudeCLI.trustworthy("/bin/sh"))
        XCTAssertFalse(ClaudeCLI.trustworthy("relative/claude"))
        XCTAssertFalse(ClaudeCLI.trustworthy("/etc/hosts"), "not executable")
        let dir = FileManager.default.temporaryDirectory.appending(path: "mochi-trust-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "claude").path
        FileManager.default.createFile(atPath: file, contents: Data("#!/bin/sh\n".utf8))
        chmod(file, 0o755)
        XCTAssertTrue(ClaudeCLI.trustworthy(file))
        chmod(file, 0o757)
        XCTAssertFalse(ClaudeCLI.trustworthy(file), "anyone may write to it")
    }

    func testResetTextIsCappedAndPlain() {
        XCTAssertEqual(ClaudeCLI.classify("You've hit your limit · resets 3pm (Asia/Singapore)"), .limit(resets: "3pm (Asia/Singapore)"))
        let long = "You've hit your limit · resets " + String(repeating: "x", count: 60)
        XCTAssertEqual(ClaudeCLI.classify(long), .limit(resets: nil))
        XCTAssertEqual(ClaudeCLI.classify("You've hit your limit · resets <script>alert</script>"), .limit(resets: nil))
    }

    func testPathInAnOpenFolderOrGroupWritableIsNotTrusted() {
        let dir = FileManager.default.temporaryDirectory.appending(path: "mochi-open-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "claude").path
        FileManager.default.createFile(atPath: file, contents: Data("#!/bin/sh\n".utf8))
        chmod(file, 0o775)
        XCTAssertFalse(ClaudeCLI.trustworthy(file), "group may write to it")
        chmod(file, 0o755)
        XCTAssertTrue(ClaudeCLI.trustworthy(file))
        chmod(dir.path, 0o777)
        XCTAssertFalse(ClaudeCLI.trustworthy(file), "anyone may swap it in its folder")
        chmod(dir.path, 0o755)
    }
}
