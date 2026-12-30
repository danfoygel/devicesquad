import AppKit
import XCTest
@testable import DeviceSquad

/// Stands in for adb: answers each command from `answer` and keeps every one it was given.
final class FakeAdb: @unchecked Sendable {
    private let lock = NSLock()
    private var commands: [[String]] = []
    private let answer: ([String]) -> (Int32, Data)?
    var calls: [String] { lock.withLock { commands.map { $0.joined(separator: " ") } } }

    /// The devices `adb devices -l` lists; what each serial says about itself; whether they're locked. `answer` comes
    /// first, for anything else.
    init(devices: String, about: [String: String] = [:], locked: Bool = false,
         answer: @escaping ([String]) -> (Int32, Data)? = { _ in nil }) {
        self.answer = { args in
            if let special = answer(args) { return special }
            if args.first == "devices" { return (0, Data(("List of devices attached\n" + devices).utf8)) }
            if args.last == AndroidCtl.describing, let s = args.firstIndex(of: "-s") {
                return about[args[s + 1]].map { (0, Data($0.utf8)) } ?? (SIGTERM, Data())
            }
            if args.last?.hasPrefix("dumpsys trust") == true { return (0, Data(AndroidTests.trust(locked: locked).utf8)) }
            return (0, Data())
        }
    }

    func install() {
        AndroidCtl.runner = { args, _ in
            self.lock.withLock { self.commands.append(args) }
            return self.answer(args) ?? (0, Data())
        }
    }
}

@MainActor
final class AndroidTests: XCTestCase {
    /// As a moto g (2025) on Android 16 answers them.
    nonisolated static let onCable = "ZT42 device usb:17825792X product:kansas_g_sys model:moto_g___2025 device:kansas transport_id:3\n"
    nonisolated static let onWiFi = "192.168.1.20:5555 device product:kansas_g_sys model:moto_g___2025 device:kansas transport_id:4\n"
    nonisolated static let about = "serial=ZT42\nmaker=motorola\nmarket=\nmodel=moto g - 2025\nos=16\nqemu=\nname=Test Moto\n"
    nonisolated static func trust(locked: Bool) -> String {
        "Trust manager state:\n User \"Owner\" (id=0, flags=0x4c13) (current): trustState=UNTRUSTED, trustManaged=0, deviceLocked=\(locked ? 1 : 0), strongAuthRequired=0x0\n    isKeyguardShowing=\(locked)\n"
    }

    private var suite: String!
    private var defaults: UserDefaults!
    private var pasteboard: NSPasteboard!
    private var folder: URL!
    private var hub: FakeServices!

    override func setUpWithError() throws {
        suite = "devicesquad-test-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        pasteboard = NSPasteboard(name: .init(suite))
        pasteboard.clearContents()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        hub = FakeServices()
        FakeDeviceCtl.fixture()
    }

    override func tearDownWithError() throws {
        DeviceCtl.runner = DeviceCtl.devicectl
        AndroidCtl.runner = AndroidCtl.adb
        AndroidCtl.browser = AndroidCtl.browse
        AndroidCtl.resolver = AndroidCtl.resolve
        WiFi.browser = WiFi.browse
        defaults.removePersistentDomain(forName: suite)
        pasteboard.releaseGlobally()
        try? FileManager.default.removeItem(at: folder)
        for recorder in hub.recorders { try? FileManager.default.removeItem(at: recorder.url) }
    }

    private func makeStore() -> Store {
        Store(defaults: defaults, pasteboard: pasteboard, folder: folder.path, services: hub.services)
    }

    /// A store that has listed the fixture's iPhones and the moto.
    private func listed(locked: Bool = false, answer: @escaping ([String]) -> (Int32, Data)? = { _ in nil })
        async throws -> (Store, Device, FakeAdb) {
        let adb = FakeAdb(devices: Self.onCable, about: ["ZT42": Self.about], locked: locked, answer: answer)
        adb.install()
        let store = makeStore()
        await store.refresh()
        return (store, try XCTUnwrap(store.devices.first(where: \.android)), adb)
    }

    // MARK: Reading adb

    func testParseDevices() {
        let text = "* daemon not running; starting now at tcp:5037\n* daemon started successfully\nList of devices attached\n"
            + Self.onCable + "ABC unauthorized usb:1 transport_id:1\n" + Self.onWiFi + "\n"
        XCTAssertEqual(AndroidCtl.parseDevices(text), [
            .init(serial: "ZT42", state: "device", cable: true, model: "moto g   2025"),
            .init(serial: "ABC", state: "unauthorized", cable: true, model: nil),
            .init(serial: "192.168.1.20:5555", state: "device", cable: false, model: "moto g   2025"),
        ])
    }

    func testParseDescription() throws {
        let line = AndroidCtl.Line(serial: "10.0.0.2:5555", state: "device", cable: false, model: nil)
        let moto = try XCTUnwrap(AndroidCtl.parseDescription(Self.about, line: line)).device
        XCTAssertEqual(moto, Device(id: "android:ZT42", udid: "10.0.0.2:5555", name: "Test Moto",
                                    model: "Motorola moto g - 2025", here: true, cable: false, lastConnection: nil,
                                    kind: "android", osVersion: "16"))
        // The marketing name when it has one, the maker said once, and no name of its own.
        let other = "serial=X\nmaker=OnePlus\nmarket=OnePlus 13\nmodel=CPH2655\nname=null\nqemu=1\n"
        let parsed = try XCTUnwrap(AndroidCtl.parseDescription(other, line: line))
        XCTAssertEqual([parsed.device.name, parsed.device.model], ["OnePlus 13", "OnePlus 13"])
        XCTAssertTrue(parsed.emulator)
        XCTAssertNil(AndroidCtl.parseDescription("", line: line))
    }

    func testParseLocked() {
        XCTAssertEqual(AndroidCtl.parseLocked(Self.trust(locked: true)), true)
        XCTAssertEqual(AndroidCtl.parseLocked(Self.trust(locked: false)), false)
        // Only the user using it now counts, and without that, the lock screen showing.
        XCTAssertEqual(AndroidCtl.parseLocked("User \"Work\" (id=10): deviceLocked=1\nUser \"Me\" (id=0) (current): deviceLocked=0"), false)
        XCTAssertEqual(AndroidCtl.parseLocked("    isKeyguardShowing=true"), true)
        XCTAssertNil(AndroidCtl.parseLocked(""))
    }

    func testReasons() {
        XCTAssertEqual(AndroidCtl.reason(1, "adb: device 'nope' not found"), "it's not answering: check its cable or Wi-Fi")
        XCTAssertEqual(AndroidCtl.reason(SIGTERM, ""), "it's not answering: check its cable or Wi-Fi")
        XCTAssertEqual(AndroidCtl.reason(1, "adb: device unauthorized."), "it hasn't allowed this Mac: unlock it and tap Allow")
        XCTAssertEqual(AndroidCtl.reason(1, "Starting: Intent\nError: Activity not started, unable to resolve Intent { }"),
                       "no app on it opens that kind of link")
        XCTAssertTrue(AndroidCtl.reason(127, "adb isn't installed").contains("brew install"))
        XCTAssertEqual(AndroidCtl.reason(3, ""), "exit 3")
    }

    func testRecordingLimit() {
        XCTAssertEqual(AndroidRecorder.limit(help: "Default is 180. Set to 0\n    to remove the time limit."), 10800)
        XCTAssertEqual(AndroidRecorder.limit(help: "Default / maximum is 180."), 180)
    }

    // MARK: The list

    func testListedWithTheIPhones() async throws {
        let (store, moto, _) = try await listed(locked: true)
        XCTAssertEqual(store.devices.count, 4)
        XCTAssertTrue(moto.here && moto.cable)
        XCTAssertEqual(store.locked[moto.id], true)
        XCTAssertNil(store.deviceClipboards[moto.id])
        let row = DeviceRowState(store: store, device: moto)
        for control in [row.screenshot, row.longShot, row.record, row.mirror] { XCTAssertTrue(control.enabled) }
        XCTAssertFalse(row.showsClipboard)
        for direction in [DeviceCtl.Clipboard.fromDevice, .toDevice] { XCTAssertFalse(row.clipboard(direction).enabled) }
        XCTAssertTrue(row.mirror.help.contains("clipboard"), row.mirror.help)
        XCTAssertEqual(row.caption, "Motorola moto g - 2025")
    }

    /// adb forgets a phone that's gone: it stays in the menu, away, and is the same row when it's back on the Wi-Fi.
    func testAwayThenOnTheWiFi() async throws {
        let (store, moto, _) = try await listed()
        FakeAdb(devices: "").install()
        await store.refresh(force: true)
        let away = try XCTUnwrap(store.devices.first(where: \.android))
        XCTAssertEqual(away, moto.gone)
        XCTAssertNotNil(store.seen(away))
        XCTAssertTrue(DeviceRowState(store: store, device: away).screenshot.help.contains("isn't connected"))

        FakeAdb(devices: Self.onWiFi, about: ["192.168.1.20:5555": Self.about]).install()
        await store.refresh(force: true)
        let back = store.devices.filter(\.android)
        XCTAssertEqual(back.map(\.id), [moto.id])
        XCTAssertEqual(back.map(\.udid), ["192.168.1.20:5555"])
        XCTAssertEqual(back.map(\.cable), [false])
    }

    func testParseAnnouncements() {
        let text = """
        _adb-tls-connect._tcp                           PTR     adb-ZT42-Ab3dEf._adb-tls-connect._tcp
        adb-ZT42-Ab3dEf._adb-tls-connect._tcp           SRV     0 0 37123 Android-2.local. ; Replace with unicast FQDN of target host
        adb-ZT42-Ab3dEf._adb-tls-connect._tcp           TXT     "v=ADB_SECURE_SERVICE_VERSION"
        """
        XCTAssertEqual(AndroidCtl.parseAnnouncements(text), [.init(name: "adb-ZT42-Ab3dEf", address: "Android-2.local:37123")])
    }

    /// Off the cable, adb lists nothing until it's told to connect to where the phone announces itself.
    func testConnectsOnTheWiFi() async throws {
        let (store, moto, _) = try await listed()
        AndroidCtl.browser = { [.init(name: "adb-ZT42-Ab3dEf", address: "moto.local:37123"),
                                .init(name: "adb-OTHER-Ab3dEf", address: "other.local:1")] }
        let lock = NSLock()
        var tries = 0
        let adb = FakeAdb(devices: "", about: ["moto.local:37123": Self.about], locked: true) { args in
            lock.withLock {
                if args.contains("connect") {
                    tries += 1  // the first time, adb still has the dead connection from before
                    return (0, Data((tries == 1 ? "already connected to moto.local:37123" : "connected to moto.local:37123").utf8))
                }
                return args.starts(with: ["-P", "5039", "devices"]) && tries == 2 ? (0, Data("moto.local:37123 device model:moto\n".utf8)) : nil
            }
        }
        adb.install()
        await store.refresh(force: true)
        let now = try XCTUnwrap(store.devices.first(where: \.android))
        XCTAssertEqual([now.id, now.udid], [moto.id, "own:moto.local:37123"])
        XCTAssertTrue(now.here && !now.cable)
        XCTAssertEqual(store.locked[moto.id], true)
        XCTAssertFalse(store.checkingLocks)
        XCTAssertEqual(store.devices.count, 4)
        XCTAssertEqual(adb.calls.filter { $0.contains("connect ") },
                       ["connect", "disconnect", "connect"].map { "-P 5039 \($0) moto.local:37123" })
        // It's on DeviceSquad's own server, so that's where its commands go.
        XCTAssertTrue(adb.calls.contains { $0.hasPrefix("-P 5039 -s moto.local:37123 shell dumpsys trust") })
    }

    func testStaysAwayWhenItWontConnect() async throws {
        let (store, _, _) = try await listed()
        AndroidCtl.browser = { [.init(name: "adb-ZT42-Ab3dEf", address: "moto.local:37123")] }
        FakeAdb(devices: "") { $0.contains("connect") ? (0, Data("failed to connect to moto.local:37123".utf8)) : nil }.install()
        await store.refresh(force: true)
        XCTAssertEqual(store.devices.first(where: \.android)?.here, false)
        await store.reconnecting?.value  // it gives up after a few more tries
        XCTAssertNil(store.reconnecting)
        XCTAssertEqual(store.devices.first(where: \.android)?.here, false)
    }

    /// The moto off its cable, announcing itself, and answering `adb connect` from the given try on.
    private func slowMoto(connectsOnTry: Int) -> FakeAdb {
        AndroidCtl.browser = { [.init(name: "adb-ZT42-Ab3dEf", address: "moto.local:37123")] }
        let lock = NSLock()
        var tries = 0
        let adb = FakeAdb(devices: "", about: ["moto.local:37123": Self.about], locked: true) { args in
            lock.withLock {
                if args.contains("connect") {
                    tries += 1
                    return tries < connectsOnTry ? (SIGTERM, Data()) : (0, Data("connected to moto.local:37123".utf8))
                }
                return args.starts(with: ["-P", "5039", "devices"]) && tries >= connectsOnTry
                    ? (0, Data("moto.local:37123 device model:moto\n".utf8)) : nil
            }
        }
        adb.install()
        return adb
    }

    private func connects(_ adb: FakeAdb) -> Int { adb.calls.filter { $0.contains(" connect ") }.count }

    /// It's there, but too slow for the menu's own try: it's tried again without the menu asking.
    func testTriesAgainWhenSlowToAnswer() async throws {
        let (store, moto, _) = try await listed()
        let adb = slowMoto(connectsOnTry: 3)
        await store.refresh(force: true)
        await store.reconnecting?.value
        XCTAssertEqual(store.devices.first(where: \.android)?.here, true)
        XCTAssertEqual(store.locked[moto.id], true)
        XCTAssertEqual(connects(adb), 3)  // and not again once it's here
        XCTAssertEqual(store.devices.count, 4)
    }

    /// By its IPv4 address, not its name: adb would wait for the IPv6 ones first. The shared server may have the same
    /// address, so what goes to which server doesn't depend on it.
    func testConnectsByIPv4() async throws {
        let (store, moto, _) = try await listed()
        AndroidCtl.browser = { [.init(name: "adb-ZT42-Ab3dEf", address: "moto.local:37123")] }
        AndroidCtl.resolver = { $0 == "moto.local" ? "192.168.1.20" : nil }
        let lock = NSLock()
        var connected = false
        let adb = FakeAdb(devices: "", about: ["192.168.1.20:37123": Self.about]) { args in
            lock.withLock {
                if args.contains("connect") { connected = true; return (0, Data("connected to 192.168.1.20:37123".utf8)) }
                return connected && args.starts(with: ["-P", "5039", "devices"])
                    ? (0, Data("192.168.1.20:37123 device model:moto\n".utf8)) : nil
            }
        }
        adb.install()
        await store.refresh(force: true)
        let now = try XCTUnwrap(store.devices.first(where: \.android))
        XCTAssertEqual([now.id, now.udid], [moto.id, "own:192.168.1.20:37123"])
        XCTAssertTrue(now.here)
        XCTAssertEqual(adb.calls.filter { $0.contains(" connect ") }, ["-P 5039 connect 192.168.1.20:37123"])
        XCTAssertEqual(AndroidCtl.target(now.udid), ["-P", "5039", "-s", "192.168.1.20:37123"])
        XCTAssertEqual(AndroidCtl.target("192.168.1.20:37123"), ["-s", "192.168.1.20:37123"])
    }

    func testResolve() async {
        let address = await AndroidCtl.resolve("localhost")
        XCTAssertEqual(address, "127.0.0.1")
    }

    /// macOS keeps a server off the network once the app that started it has quit: a new one gets through.
    /// One that's connected to another phone is left alone.
    func testRestartsItsServerWhenMacOSBlocksIt() async throws {
        let (_, moto, _) = try await listed()
        AndroidCtl.browser = { [.init(name: "adb-ZT42-Ab3dEf", address: "moto.local:37123")] }
        for busy in [false, true] {
            let lock = NSLock()
            var restarted = false
            let adb = FakeAdb(devices: "") { args in
                lock.withLock {
                    if args.last == "kill-server" { restarted = true }
                    if args.contains("connect") {
                        return (0, Data((restarted ? "connected to moto.local:37123"
                                         : "failed to connect to 'moto.local:37123': No route to host").utf8))
                    }
                    return busy && args.contains("devices") ? (0, Data("other.local:1 device model:other\n".utf8)) : nil
                }
            }
            adb.install()
            let (connected, failed) = await AndroidCtl.connect([moto.gone])
            XCTAssertEqual([connected, failed], [!busy, busy])
            XCTAssertEqual(adb.calls.filter { $0.contains("kill-server") }, busy ? [] : ["-P 5039 kill-server"])
        }
    }

    /// At launch, from the devices saved last time, without the menu being opened; and again when the Mac wakes.
    func testReconnectsAtLaunchAndOnWaking() async throws {
        _ = try await listed()
        let launch = slowMoto(connectsOnTry: 2)
        let store = makeStore()
        let wakes = NotificationCenter()
        store.startPolling(wakes: wakes)
        await store.reconnecting?.value
        XCTAssertEqual(store.devices.first(where: \.android)?.udid, "own:moto.local:37123")
        XCTAssertEqual(store.devices.first(where: \.android)?.here, true)
        XCTAssertEqual(connects(launch), 2)

        let woken = slowMoto(connectsOnTry: 1)
        wakes.post(name: NSWorkspace.didWakeNotification, object: nil)
        XCTAssertNotNil(store.reconnecting)
        await store.reconnecting?.value
        XCTAssertEqual(store.devices.first(where: \.android)?.here, true)
        XCTAssertEqual(connects(woken), 1)
    }

    /// Wireless debugging is turned on once on each network while it's plugged in, and never over the Wi-Fi.
    func testTurnsOnWirelessDebugging() async throws {
        func asked(_ adb: FakeAdb) -> Int { adb.calls.filter { $0.contains("settings put global adb_wifi_enabled 1") }.count }
        func on(_ address: String) -> ([String]) -> (Int32, Data)? {
            { $0.last?.hasPrefix("ip -4") == true ? (0, Data("36: wlan0    inet \(address) brd 1.2.3.4 scope global wlan0".utf8)) : nil }
        }
        let (store, _, adb) = try await listed(answer: on("192.168.2.30/24"))
        await store.refresh(force: true)
        XCTAssertEqual(asked(adb), 1)
        // Between networks: not yet. Then on another one, where Android has turned it off.
        for (address, times) in [(nil, 0), ("192.168.1.20/24", 1)] as [(String?, Int)] {
            let moved = FakeAdb(devices: Self.onCable, about: ["ZT42": Self.about], answer: address.map(on) ?? { _ in nil })
            moved.install()
            await store.refresh(force: true)
            await store.refresh(force: true)
            XCTAssertEqual(asked(moved), times)
        }
        let wifi = FakeAdb(devices: Self.onWiFi, about: ["192.168.1.20:5555": Self.about])
        wifi.install()
        await store.refresh(force: true)
        XCTAssertEqual(asked(wifi), 0)
        let again = FakeAdb(devices: Self.onCable, about: ["ZT42": Self.about], answer: on("192.168.1.20/24"))
        again.install()
        await store.refresh(force: true)
        XCTAssertEqual(asked(again), 1)
    }

    func testCableBeforeWiFi() async {
        for text in [Self.onCable + Self.onWiFi, Self.onWiFi + Self.onCable] {
            FakeAdb(devices: text, about: ["ZT42": Self.about, "192.168.1.20:5555": Self.about]).install()
            let found = await AndroidCtl.list(saved: [])
            XCTAssertEqual(found.map(\.udid), ["ZT42"])
        }
    }

    /// It hasn't allowed this Mac yet: listed (under the name it had, if it had one), with what to do about it.
    func testUnauthorized() async throws {
        let (store, moto, _) = try await listed()
        FakeAdb(devices: "ZT42 unauthorized usb:1 transport_id:1\n").install()
        await store.refresh(force: true)
        let now = try XCTUnwrap(store.devices.first(where: \.android))
        XCTAssertEqual([now.id, now.name], [moto.id, "Test Moto"])
        XCTAssertFalse(now.here || now.trusted)
        let row = DeviceRowState(store: store, device: now)
        XCTAssertEqual(row.warning, "Tap Allow on it")
        XCTAssertFalse(row.screenshot.enabled)
        XCTAssertTrue(row.screenshot.help.contains("tap Allow"))
    }

    /// Connected, but too slow to describe itself: still here. Emulators and phones gone offline aren't listed.
    func testSlowOfflineAndEmulators() async {
        FakeAdb(devices: Self.onCable + "emulator-5554 device model:sdk\nOFF offline usb:2\n").install()
        let found = await AndroidCtl.list(saved: [])
        XCTAssertEqual(found.map(\.id), ["android:ZT42"])
        XCTAssertEqual(found.map(\.here), [true])
    }

    func testWorksWithoutDevicectl() async {
        FakeDeviceCtl { _, _ in (72, "xcrun: error: unable to find utility \"devicectl\"", nil) }.install()
        FakeAdb(devices: Self.onCable, about: ["ZT42": Self.about]).install()
        let store = makeStore()
        await store.refresh()
        XCTAssertEqual(store.devices.map(\.name), ["Test Moto"])
        XCTAssertTrue(store.listed)
        XCTAssertNotNil(store.problem)
    }

    // MARK: The buttons

    func testScreenshot() async throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0xFF, 0x00])
        let (store, moto, adb) = try await listed { $0.contains("exec-out") ? (0, png) : nil }
        await store.screenshot(moto)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: XCTUnwrap(store.outcome?.path))), png)
        let call = try XCTUnwrap(adb.calls.first { $0.contains("exec-out") })
        XCTAssertTrue(call.hasPrefix("-s ZT42 exec-out ") && call.hasSuffix("; screencap -p 2>/dev/null"))
        XCTAssertTrue(call.contains("KEYCODE_WAKEUP"))  // a screen that's off would come out black
    }

    func testScreenshotFails() async throws {
        let (store, moto, _) = try await listed { $0.contains("exec-out") ? (1, Data("adb: device 'ZT42' not found".utf8)) : nil }
        await store.screenshot(moto)
        XCTAssertEqual(store.outcome?.error, "Test Moto's screenshot: it's not answering: check its cable or Wi-Fi")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
    }

    /// The link is one word of the phone's command line, whatever's in it.
    func testOpenURL() async throws {
        pasteboard.setString("https://example.com/?a=1&b='2'", forType: .string)
        let (store, moto, adb) = try await listed(locked: true)
        await store.openLink(moto)
        XCTAssertTrue(adb.calls.contains("-s ZT42 shell am start -a android.intent.action.VIEW -d 'https://example.com/?a=1&b='\\''2'\\'''"))
        XCTAssertEqual(store.outcome?.note, "Opened example.com/?a=1&b='2' on Test Moto: unlock it to see it")
        XCTAssertEqual(store.locked[moto.id], true)
    }

    func testRecord() async throws {
        let (store, moto, _) = try await listed()
        await store.startRecording(moto)
        XCTAssertEqual(hub.androidRecorded, [moto])
        XCTAssertTrue(hub.opened.isEmpty && hub.recorded.isEmpty)  // no mirror
        hub.recorders[0].note = "It stopped after 3 minutes"
        await store.stopRecording(moto)
        XCTAssertNotNil(store.outcome?.path)
        XCTAssertEqual(store.outcome?.warning, "It stopped after 3 minutes")

        hub.startError = TestError("it wouldn't record")
        await store.startRecording(moto)
        XCTAssertNil(store.recording[moto.id])
        XCTAssertEqual(store.outcome?.error, "Couldn't record Test Moto: it wouldn't record")
    }

    func testMirror() async throws {
        let (store, moto, _) = try await listed()
        store.rename(moto, to: "QA Moto")
        await store.mirrorAndroid(moto)
        XCTAssertEqual(hub.androidMirrored, ["QA Moto"])
        XCTAssertNil(store.outcome)
        hub.androidMirrorError = "mirroring an Android phone needs scrcpy"
        await store.mirrorAndroid(moto)
        XCTAssertEqual(store.outcome?.error, "Couldn't mirror QA Moto: mirroring an Android phone needs scrcpy")
    }

    /// Swiped with adb, by the screenshot's size, with no mirror and no Accessibility permission.
    func testLongShotSwipesWithAdb() async throws {
        let png = try XCTUnwrap(blankPNG(width: 200, height: 100))
        hub.touchAllowed = false
        let (store, moto, adb) = try await listed { $0.contains("exec-out") ? (0, png) : nil }
        await store.longShot(moto)
        XCTAssertTrue(adb.calls.contains("-s ZT42 shell input swipe 100 62 100 46 1000"))
        XCTAssertTrue(hub.opened.isEmpty && hub.taps.isEmpty && hub.swipes == 0)
        XCTAssertEqual(hub.menuClosings, 0)
        XCTAssertNotNil(store.outcome?.path)
        XCTAssertTrue(store.outcome?.warning?.contains("didn't scroll") == true)  // the same screenshot each time
    }

    private func blankPNG(width: Int, height: Int) -> Data? {
        NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                         bytesPerRow: 0, bitsPerPixel: 0)?.representation(using: .png, properties: [:])
    }

    // MARK: A command left running

    func testRunning() async throws {
        let running = try Shell.Running("/bin/sh", ["-c", "echo $GREETING; exit 3"], environment: ["GREETING": "hello"])
        let (code, out) = await running.exit()
        XCTAssertEqual(code, 3)
        XCTAssertEqual(out, "hello\n")
        XCTAssertEqual(running.finished?.0, 3)
        let long = try Shell.Running("/bin/sleep", ["20"])
        XCTAssertNil(long.finished)
        long.stop()
        let stopped = await long.exit()
        XCTAssertEqual(stopped.0, SIGTERM)
        XCTAssertThrowsError(try Shell.Running("/no/such/command", []))
    }
}
