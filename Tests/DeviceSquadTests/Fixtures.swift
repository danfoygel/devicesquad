import Foundation
import XCTest
@testable import DeviceSquad

enum Fixtures {
    /// `devicectl list devices --json-output` trimmed to what DeviceSquad reads: a phone on the Wi-Fi, an iPad on a
    /// cable, a phone that's away, and a TV and a Simulator, which the menu leaves out.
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
       "connectionProperties": {"tunnelState": "unavailable", "lastConnectionDate": "2026-12-01T14:58:00Z",
                                "potentialHostnames": ["Sams-phone.coredevice.local", "BBBB-2.coredevice.local",
                                                       "00008130-B.coredevice.local"]}},
      {"identifier": "DDDD-4", "deviceProperties": {"name": "Living Room"},
       "hardwareProperties": {"udid": "00008301-D", "reality": "physical", "deviceType": "appleTV"},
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

    /// The fixture's listing, but Blue Phone no longer trusts this Mac and is plugged in: devicectl lists it as
    /// unpaired, without its reality or marketing name.
    static var untrustedJSON: [String: Any] {
        json(listing.replacingOccurrences(of: """
            "hardwareProperties": {"udid": "00008150-A", "reality": "physical", "deviceType": "iPhone", "marketingName": "iPhone 17"},
               "connectionProperties": {"tunnelState": "disconnected", "transportType": "localNetwork",
            """, with: """
            "hardwareProperties": {"udid": "00008150-A", "deviceType": "iPhone"},
               "connectionProperties": {"tunnelState": "disconnected", "transportType": "wired", "pairingState": "unpaired",
            """))
    }

    /// The fixture's listing with an Apple Watch on the Wi-Fi in the TV's place, on watchOS 26.6 unless `os` says
    /// otherwise: listed after the iPad.
    static var watchJSON: [String: Any] { watchJSON(os: "26.6") }

    static func watchJSON(os: String) -> [String: Any] {
        json(listing.replacingOccurrences(of: """
            {"identifier": "DDDD-4", "deviceProperties": {"name": "Living Room"},
               "hardwareProperties": {"udid": "00008301-D", "reality": "physical", "deviceType": "appleTV"},
            """, with: """
            {"identifier": "DDDD-4", "deviceProperties": {"name": "Lee’s Apple Watch", "osVersionNumber": "\(os)"},
               "hardwareProperties": {"udid": "00008301-D", "reality": "physical", "deviceType": "appleWatch",
                                      "marketingName": "Apple Watch Series 8"},
            """))
    }

    /// Blue Phone (here, on the Wi-Fi), iPad (here, on a cable), Sam’s phone (away).
    static func devices() -> [Device] { DeviceCtl.parseList(listingJSON) }

    /// The watch in `watchJSON`.
    static func watch(os: String = "26.6") -> Device { DeviceCtl.parseList(watchJSON(os: os)).first { $0.watch }! }
}

/// A stand-in for devicectl: answers each command from `answer` and keeps every command it was given. `answer` gets the
/// command and how many times that same command was asked before (0 the first time).
final class FakeDeviceCtl: @unchecked Sendable {
    typealias Answer = (_ args: [String], _ asked: Int) async -> (Int32, String, [String: Any]?)

    private let lock = NSLock()
    private var commands: [[String]] = []
    private var answer: Answer
    /// The devices announcing themselves on the Wi-Fi (WiFi.hosts): none unless a test says.
    var wifi: Set<String> = []

    init(_ answer: @escaping Answer) {
        self.answer = answer
    }

    /// Puts this fake in devicectl's place, and in the Wi-Fi browse's, until the test's tearDown puts the real ones
    /// back. There's no adb, unless a test installs a FakeAdb after this.
    func install() {
        AndroidCtl.runner = { _, _ in AndroidCtl.missing }
        AndroidCtl.browser = { [] }
        AndroidCtl.resolver = { _ in nil }
        DeviceCtl.runner = { args, _ in await self.run(args) }
        WiFi.browser = { wanted in self.lock.withLock { self.wifi.intersection(wanted) } }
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

extension FakeDeviceCtl {
    /// devicectl as the fixture's devices would answer it: the listing, each udid's lock state from `locks` and what's
    /// on its clipboard from `clipboards` (the others time out), and anything else from `other`. Lock answers wait for
    /// `lockGate`, if given.
    @discardableResult
    static func fixture(listing: [String: Any] = Fixtures.listingJSON,
                        locks: [String: Bool] = ["00008150-A": true], lockGate: Gate? = nil,
                        clipboards: [String: [[String]]] = [:], wifi: Set<String> = [],
                        other: @escaping Answer = { _, _ in (0, "", nil) }) -> FakeDeviceCtl {
        let fake = FakeDeviceCtl { args, asked in
            if args.starts(with: ["list", "devices"]) { return (0, "", listing) }
            if args.starts(with: ["device", "info", "lockState"]) {
                await lockGate?.wait()
                guard let locked = value(of: "--device", in: args).flatMap({ locks[$0] }) else {
                    return (1, "ERROR: Operation timed out", nil)
                }
                return (0, "", ["result": ["passcodeRequired": locked]])
            }
            if args.starts(with: ["device", "pasteboard", "info"]) {
                guard let items = value(of: "--device", in: args).flatMap({ clipboards[$0] }) else {
                    return (1, "ERROR: Operation timed out", nil)
                }
                return (0, "", ["result": ["items": items.map { ["flavors": $0.map { ["type": $0] }] }]])
            }
            return await other(args, asked)
        }
        fake.wifi = wifi
        fake.install()
        return fake
    }
}

/// Stands in for macOS and Device Hub: keeps what was opened, and records the mirror with FakeRecorder.
final class FakeServices: @unchecked Sendable {
    private let lock = NSLock()
    private var _opened: [URL] = []
    /// The Android devices recorded, and mirrored (with the title), and why a mirror doesn't open, if it shouldn't.
    private(set) var androidRecorded: [Device] = []
    private(set) var androidMirrored: [String] = []
    var androidMirrorError: String?
    private var _recorded: [(name: String, before: [CGWindowID])] = []
    /// Whether Device Hub is installed.
    var hubInstalled = true
    /// Device Hub's windows before the mirror opens.
    var windows: [CGWindowID] = [7, 8]
    /// Why starting a recording fails, if it should.
    var startError: Error?
    /// Starting a recording waits for this, if given.
    var startGate: Gate?
    /// The recorders started, newest last.
    private(set) var recorders: [FakeRecorder] = []
    /// Whether DeviceSquad has the Accessibility permission, to touch a device through its mirror.
    var touchAllowed = true
    /// The mirror's window, once it opens: nil when it doesn't.
    var mirrorWindow: CGWindowID? = 42
    private var _swipes = 0
    private var _scrolled = 0
    /// How far the fake page scrolls for a swipe up (half as far back for a swipe down), as far as `farthest`; a
    /// swipe whose number is in `jumps` goes that far instead.
    var step = 150
    var farthest = Int.max
    var jumps: [Int: Int] = [:]
    /// After this swipe the page goes back to the top (it reloads), and from then on scrolls only as far as
    /// `farthestAfterReload`.
    var reloadAfter: Int?
    var farthestAfterReload = Int.max
    private var _taps: [CGPoint] = []
    /// Called with how many swipes there have been, after each one.
    var swiped: ((Int) async -> Void)?
    /// Why swiping or tapping fails, if it should.
    var swipeRefusal: String?
    var tapRefusal: String?
    /// Whether DeviceSquad's menu is open, asked before each swipe.
    var menuIsOpen: () -> Bool = { false }
    private var _menuClosings = 0
    var menuClosings: Int { lock.withLock { _menuClosings } }

    var opened: [URL] { lock.withLock { _opened } }
    var swipes: Int { lock.withLock { _swipes } }
    /// How far the fake page has been scrolled, in rows.
    var scrolled: Int { lock.withLock { _scrolled } }
    /// Whether it was ever swiped down (scrolled back up).
    var swipedBack: Bool { lock.withLock { _swipedBack } }
    private var _swipedBack = false
    var taps: [CGPoint] { lock.withLock { _taps } }
    var recorded: [(name: String, before: [CGWindowID])] { lock.withLock { _recorded } }

    var services: Store.Services {
        Store.Services(
            canOpen: { _ in self.hubInstalled },
            open: { url in self.lock.withLock { self._opened.append(url) }; return true },
            deviceHubWindows: { self.windows },
            record: { name, before, url in
                self.lock.withLock { self._recorded.append((name, before)) }
                await self.startGate?.wait()
                if let error = self.startError { throw error }
                let recorder = FakeRecorder(url: url)
                self.lock.withLock { self.recorders.append(recorder) }
                return recorder
            },
            recordAndroid: { device, url in
                if let error = self.startError { throw error }
                let recorder = FakeRecorder(url: url)
                self.lock.withLock { self.androidRecorded.append(device); self.recorders.append(recorder) }
                return recorder
            },
            mirrorAndroid: { _, title in
                self.lock.withLock { self.androidMirrored.append(title); return self.androidMirrorError }
            },
            canTouch: { _ in self.touchAllowed },
            mirrorWindow: { _, _ in self.mirrorWindow },
            swipe: { window, from, to in
                let count = self.lock.withLock { () -> Int in
                    self._swipes += 1
                    let up = from.y > to.y
                    if !up { self._swipedBack = true }
                    let by = up ? (self.jumps[self._swipes] ?? self.step) : -self.step / 2
                    self._scrolled = max(0, min(self.farthest, self._scrolled + by))
                    if self._swipes == self.reloadAfter {
                        self._scrolled = 0
                        self.farthest = self.farthestAfterReload
                    }
                    return self._swipes
                }
                await self.swiped?(count)
                return window == self.mirrorWindow ? self.swipeRefusal : "its mirror closed"
            },
            tap: { _, at in self.lock.withLock { self._taps.append(at) }; return self.tapRefusal },
            menuOpen: { self.menuIsOpen() },
            closeMenu: { self.lock.withLock { self._menuClosings += 1 } },
            pause: { _ in await Task.yield() })
    }
}

/// A recording that writes an empty video at its url when stopped, or fails to with `stopError`.
final class FakeRecorder: MirrorRecording, @unchecked Sendable {
    let url: URL
    var stoppedByItself: ((Error?) -> Void)?
    var stopError: Error?
    var note: String?
    /// Whether stopping writes the video (it stopped, but nothing was written, when not).
    var writesVideo = true
    private(set) var stops = 0

    init(url: URL) {
        self.url = url
    }

    func stop() async throws {
        stops += 1
        if let stopError { throw stopError }
        if writesVideo { FileManager.default.createFile(atPath: url.path, contents: Data("video".utf8)) }
    }
}

struct TestError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}
