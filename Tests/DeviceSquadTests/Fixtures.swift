import Foundation
import XCTest
@testable import DeviceSquad

enum Fixtures {
    /// `devicectl list devices --json-output` trimmed to what DeviceSquad reads: a phone on the Wi-Fi, an iPad on a
    /// cable, a phone that's away, and a watch and a Simulator, which the menu leaves out.
    static let listing = """
    {"result": {"devices": [
      {"identifier": "AAAA-1", "deviceProperties": {"name": "Blue Phone"},
       "hardwareProperties": {"udid": "00008150-A", "reality": "physical", "deviceType": "iPhone", "marketingName": "iPhone 17"},
       "connectionProperties": {"tunnelState": "disconnected", "transportType": "localNetwork",
                                "lastConnectionDate": "2026-12-01T20:42:00.000Z"}},
      {"identifier": "CCCC-3", "deviceProperties": {"name": "iPad"},
       "hardwareProperties": {"udid": "00008110-C", "reality": "physical", "deviceType": "iPad"},
       "connectionProperties": {"tunnelState": "connected", "transportType": "wired"}},
      {"identifier": "BBBB-2", "deviceProperties": {"name": "Sam’s phone"},
       "hardwareProperties": {"udid": "00008130-B", "reality": "physical", "deviceType": "iPhone"},
       "connectionProperties": {"tunnelState": "unavailable", "lastConnectionDate": "2026-12-01T14:58:00Z"}},
      {"identifier": "DDDD-4", "deviceProperties": {"name": "Lee’s Apple Watch"},
       "hardwareProperties": {"udid": "00008301-D", "reality": "physical", "deviceType": "appleWatch"},
       "connectionProperties": {"tunnelState": "disconnected"}},
      {"identifier": "SIM-5", "deviceProperties": {"name": "iPhone 17 Pro"},
       "hardwareProperties": {"udid": "SIM", "reality": "simulated", "deviceType": "iPhone"},
       "connectionProperties": {"tunnelState": "connected"}}
    ]}}
    """

    static func json(_ text: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
    }

    static var listingJSON: [String: Any] { json(listing) }

    /// Blue Phone (here, on the Wi-Fi), iPad (here, on a cable), Sam’s phone (away).
    static func devices() -> [Device] { DeviceCtl.parseList(listingJSON) }
}

/// A stand-in for devicectl: answers each command from `answer` and keeps every command it was given. `answer` gets the
/// command and how many times that same command was asked before (0 the first time).
final class FakeDeviceCtl: @unchecked Sendable {
    typealias Answer = (_ args: [String], _ asked: Int) async -> (Int32, String, [String: Any]?)

    private let lock = NSLock()
    private var commands: [[String]] = []
    private var answer: Answer

    init(_ answer: @escaping Answer) {
        self.answer = answer
    }

    /// Puts this fake in devicectl's place until the test's tearDown puts the real one back.
    func install() {
        DeviceCtl.runner = { args, _ in await self.run(args) }
    }

    private func run(_ args: [String]) async -> (Int32, String, [String: Any]?) {
        let (asked, answer) = lock.withLock { () -> (Int, Answer) in
            defer { commands.append(args) }
            return (commands.filter { $0 == args }.count, self.answer)
        }
        return await answer(args, asked)
    }

    var calls: [[String]] { lock.withLock { commands } }

    /// The commands that started with these words ("list", "devices"; "device", "info", "lockState").
    func calls(_ words: String...) -> [[String]] { calls.filter { $0.starts(with: words) } }

    /// The value that followed a flag in a command: `--device`'s udid.
    static func value(of flag: String, in args: [String]) -> String? {
        args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
    }
}

/// Lets a fake devicectl command wait until the test lets it answer.
final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var open = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let now = lock.withLock { () -> Bool in
                if !open { waiting.append(done) }
                return open
            }
            if now { done.resume() }
        }
    }

    func release() {
        let waiters = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            open = true
            defer { waiting = [] }
            return waiting
        }
        waiters.forEach { $0.resume() }
    }
}
