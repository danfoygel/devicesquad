import XCTest
@testable import DeviceSquad

/// Shell.run with real, small commands: what devicectl's runs go through.
final class ShellTests: XCTestCase {
    func testExitStatusAndBothOutputs() async {
        let (code, out) = await Shell.run("/bin/sh", ["-c", "echo out; echo err >&2; exit 3"], timeout: 10)
        XCTAssertEqual(code, 3)
        XCTAssertEqual(Set(out.split(separator: "\n")), ["out", "err"])
    }

    func testSuccess() async {
        let (code, out) = await Shell.run("/bin/echo", ["hello"], timeout: 10)
        XCTAssertEqual(code, 0)
        XCTAssertEqual(out, "hello\n")
    }

    /// Nothing reads its input: a command waiting for some gets none rather than hanging.
    func testNoInput() async {
        let (code, out) = await Shell.run("/bin/cat", [], timeout: 10)
        XCTAssertEqual(code, 0)
        XCTAssertEqual(out, "")
    }

    func testKilledAfterTheTimeout() async {
        let started = Date()
        let (code, _) = await Shell.run("/bin/sleep", ["10"], timeout: 0.3)
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
        XCTAssertEqual(code, SIGTERM)
    }

    /// A command that ignores being asked to stop is killed outright a few seconds later.
    func testKilledIfItIgnoresTheTimeout() async {
        let started = Date()
        let (code, _) = await Shell.run("/bin/sh", ["-c", "trap '' TERM; while :; do sleep 0.1; done"], timeout: 0.3)
        XCTAssertLessThan(Date().timeIntervalSince(started), 6)
        XCTAssertEqual(code, SIGKILL)
    }

    /// Something the command left running, holding its output, doesn't keep this waiting once the command is done:
    /// what kept the menu's spinners going.
    func testDoesntWaitForWhatTheCommandLeftBehind() async {
        let started = Date()
        let (code, out) = await Shell.run("/bin/sh", ["-c", "sleep 5 & echo done"], timeout: 10)
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        XCTAssertEqual(code, 0)
        XCTAssertEqual(out, "done\n")
    }

    /// A big output doesn't stall it.
    func testBigOutput() async {
        let (code, out) = await Shell.run("/bin/sh", ["-c", "head -c 300000 /dev/zero | tr '\\0' a"], timeout: 10)
        XCTAssertEqual(code, 0)
        XCTAssertEqual(out.count, 300_000)
    }

    /// What DeviceError reads as "devicectl isn't available".
    func testNoSuchCommand() async {
        let (code, out) = await Shell.run("/no/such/command", [], timeout: 10)
        XCTAssertEqual(code, -1)
        XCTAssertFalse(out.isEmpty)
        XCTAssertEqual(DeviceError(code: code, output: out).reason, "devicectl isn't available: install Xcode")
    }
}
