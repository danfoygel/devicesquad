import AppKit
import XCTest
@testable import DeviceSquad

/// What the menu shows as devicectl answers, and what each button says it did, with a fake devicectl, a clipboard of
/// the test's own and a folder of its own in place of the real ones.
@MainActor
final class StoreTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!
    private var pasteboard: NSPasteboard!
    private var folder: URL!
    private let (phone, pad, away) = { let d = Fixtures.devices(); return (d[0], d[1], d[2]) }()

    override func setUpWithError() throws {
        suite = "devicesquad-test-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        pasteboard = NSPasteboard(name: NSPasteboard.Name("devicesquad-test-\(UUID().uuidString)"))
        pasteboard.clearContents()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        DeviceCtl.runner = DeviceCtl.devicectl
        defaults.removePersistentDomain(forName: suite)
        pasteboard.releaseGlobally()
        try? FileManager.default.removeItem(at: folder)
    }

    private func makeStore() -> Store { Store(defaults: defaults, pasteboard: pasteboard, folder: folder.path) }

    /// devicectl as the fixture's devices would answer it: Blue Phone is locked, the iPad never says, and anything
    /// else is answered by `other`.
    @discardableResult
    private func devicectl(other: @escaping FakeDeviceCtl.Answer = { _, _ in (0, "", nil) }) -> FakeDeviceCtl {
        FakeDeviceCtl.fixture(other: other)
    }

    // MARK: Refreshing

    /// Blue Phone stops trusting this Mac: still listed, with the model it had, not here, and not asked whether it's
    /// locked (it couldn't answer).
    func testUntrustedDevice() async throws {
        devicectl()
        let store = makeStore()
        await store.refresh()
        let fake = FakeDeviceCtl { args, _ in
            if args.starts(with: ["list", "devices"]) { return (0, "", Fixtures.untrustedJSON) }
            return (1, "ERROR: Operation timed out", nil)
        }
        fake.install()
        await store.refresh(force: true)
        let blue = try XCTUnwrap(store.devices.first { $0.id == phone.id })
        XCTAssertFalse(blue.trusted)
        XCTAssertFalse(blue.here)
        XCTAssertEqual(blue.model, "iPhone 17")
        XCTAssertFalse(fake.calls("device", "info", "lockState").contains { $0.contains(phone.udid) })
        XCTAssertNil(store.locked[phone.id])
        // Its last sighting stays: when this app last saw it here.
        XCTAssertNotNil(store.seen(blue))
    }

    /// Whether Developer Mode is on stays what it was while devicectl can't say (unknown), and changes when it does.
    func testDeveloperModeKeptWhileUnknown() async throws {
        var listing = Fixtures.developerModeOffJSON
        FakeDeviceCtl { args, _ in
            args.starts(with: ["list", "devices"]) ? (0, "", listing) : (1, "ERROR: Operation timed out", nil)
        }.install()
        let store = makeStore()
        await store.refresh()
        func ipad() throws -> Device { try XCTUnwrap(store.devices.first { $0.id == pad.id }) }
        XCTAssertEqual(try ipad().developerMode, .disabled)
        listing = Fixtures.developerModeUnknownJSON
        await store.refresh(force: true)
        XCTAssertEqual(try ipad().developerMode, .disabled)
        XCTAssertEqual(makeStore().devices.first { $0.id == pad.id }?.developerMode, .disabled)   // and it's saved
        listing = Fixtures.listingJSON
        await store.refresh(force: true)
        XCTAssertEqual(try ipad().developerMode, .enabled)
        // One never known stays unknown.
        XCTAssertEqual(store.devices.first { $0.id == away.id }?.developerMode, .unknown)
    }

    func testRefresh() async {
        let fake = devicectl()
        let store = makeStore()
        XCTAssertFalse(store.listed)
        await store.refresh()

        XCTAssertTrue(store.listed)
        XCTAssertNil(store.problem)
        XCTAssertFalse(store.refreshing)
        XCTAssertFalse(store.checkingLocks)
        XCTAssertNotNil(store.refreshed)
        XCTAssertEqual(store.devices.map(\.id), [phone.id, pad.id, away.id])
        // Only the ones that are here are asked; the iPad's no-answer is asked twice, then left unknown.
        XCTAssertEqual(store.locked, [phone.id: true])
        XCTAssertEqual(fake.calls("device", "info", "lockState").compactMap { FakeDeviceCtl.value(of: "--device", in: $0) }
                           .sorted(), [pad.udid, pad.udid, phone.udid])
        // Here now, so seen now; the away one, when CoreDevice last connected to it.
        let now = Date()
        XCTAssertEqual(store.seen(phone, now: now), now)
        XCTAssertEqual(store.seen(away, now: now), away.lastConnection)
        XCTAssertEqual(Set(store.lastHere.keys), [phone.id, pad.id])

        // The next launch shows the list at once, before devicectl answers, with when it last saw each one.
        let next = makeStore()
        XCTAssertEqual(next.devices.map(\.id), [phone.id, pad.id, away.id])
        XCTAssertFalse(next.listed)
        XCTAssertEqual(next.seen(phone, now: now), [phone.lastConnection, store.lastHere[phone.id]].compactMap { $0 }.max())
    }

    func testRefreshFails() async {
        let fake = FakeDeviceCtl { _, _ in (72, "xcrun: error: unable to find utility \"devicectl\"", nil) }
        fake.install()
        let store = makeStore()
        await store.refresh()
        XCTAssertEqual(store.problem, "devicectl couldn't list the devices: devicectl isn't available: install Xcode")
        XCTAssertFalse(store.listed)
        XCTAssertFalse(store.refreshing)
        XCTAssertEqual(store.devices, [])
        XCTAssertTrue(fake.calls("device").isEmpty)   // no device is asked whether it's locked

        // Once it answers, the problem goes.
        devicectl().install()
        await store.refresh()
        XCTAssertNil(store.problem)
        XCTAssertTrue(store.listed)
    }

    /// Opening the menu again within a few seconds keeps what it has; the refresh button asks anyway.
    func testRefreshOnlyWhenAsked() async {
        let fake = devicectl()
        let store = makeStore()
        await store.refresh()
        await store.refresh()
        XCTAssertEqual(fake.calls("list", "devices").count, 1)
        await store.refresh(force: true)
        XCTAssertEqual(fake.calls("list", "devices").count, 2)
    }

    func testOneRefreshAtATime() async {
        let gate = Gate()
        let fake = FakeDeviceCtl { args, _ in
            await gate.wait()
            return args.starts(with: ["list"]) ? (0, "", Fixtures.listingJSON) : (0, "", ["result": ["passcodeRequired": false]])
        }
        fake.install()
        let store = makeStore()
        let first = Task { await store.refresh() }
        while !store.refreshing { await Task.yield() }
        await store.refresh(force: true)   // returns at once: one is going
        gate.release()
        await first.value
        XCTAssertEqual(fake.calls("list", "devices").count, 1)
        XCTAssertEqual(store.locked, [phone.id: false, pad.id: false])
    }

    /// Each one that's here is asked what's on its clipboard; one that doesn't answer is left unknown.
    func testRefreshAsksEachClipboard() async {
        let fake = FakeDeviceCtl.fixture(clipboards: [phone.udid: [["public.png"]]])
        let store = makeStore()
        await store.refresh()
        XCTAssertEqual(store.deviceClipboards, [phone.id: Clip(items: 1, types: ["public.png"])])
        XCTAssertEqual(fake.calls("device", "pasteboard", "info").compactMap { FakeDeviceCtl.value(of: "--device", in: $0) }
                           .sorted(), [pad.udid, phone.udid])
    }

    /// A clipboard keeps its last answer until the next one comes, and is forgotten once the device is away.
    func testDeviceClipboardsKeepTheirLastAnswer() async {
        let gate = Gate()
        var listing = Fixtures.listingJSON
        FakeDeviceCtl { args, asked in
            if args.starts(with: ["list"]) { return (0, "", listing) }
            if args.starts(with: ["device", "pasteboard", "info"]) {
                if asked > 0 { await gate.wait() }
                return (0, "", ["result": ["items": []]])
            }
            return (0, "", ["result": ["passcodeRequired": false]])
        }.install()
        let store = makeStore()
        await store.refresh()
        XCTAssertEqual(store.deviceClipboards, [phone.id: Clip(items: 0, types: []), pad.id: Clip(items: 0, types: [])])
        // Blue Phone has gone: its clipboard is forgotten; the iPad's stays while it's asked again.
        var devices = ((listing["result"] as? [String: Any])?["devices"] as? [[String: Any]]) ?? []
        devices.removeFirst()
        listing = ["result": ["devices": devices]]
        let refreshing = Task { await store.refresh(force: true) }
        while !store.refreshing { await Task.yield() }
        // The lock answers come in and their spinners go, without waiting for the iPad's clipboard.
        while store.checkingLocks { await Task.yield() }
        XCTAssertEqual(store.locked, [pad.id: false])
        XCTAssertEqual(store.deviceClipboards, [pad.id: Clip(items: 0, types: [])])
        gate.release()
        await refreshing.value
    }

    func testDemoAsksNothing() async {
        let fake = devicectl()
        let store = makeStore()
        store.showDemo()
        await store.refresh(force: true)
        XCTAssertTrue(fake.calls.isEmpty)
        XCTAssertEqual(store.devices.count, 5)
    }

    /// Sorted by the names the menu shows (nicknames), the hidden ones left out unless asked for.
    func testShownDevices() {
        let store = makeStore()
        store.showDemo()   // 1 is nicknamed "QA iPhone"
        XCTAssertEqual(store.shown.map(store.title), ["Beta iPhone", "Design iPad", "Old iPad", "QA iPhone", "Test iPhone SE"])
        let ipad = store.devices.first { $0.id == "2" }!
        store.setHidden(ipad, true)
        XCTAssertEqual(store.shown.map(\.id), ["4", "5", "1", "3"])
        store.showHidden = true
        XCTAssertEqual(store.shown.map(\.id), ["4", "2", "5", "1", "3"])
        store.setHidden(ipad, false)
        store.showHidden = false
        XCTAssertEqual(store.shown.count, 5)
    }

    // MARK: Screenshot

    func testScreenshot() async throws {
        let fake = devicectl { args, _ in
            FileManager.default.createFile(atPath: FakeDeviceCtl.value(of: "--destination", in: args)!, contents: Data())
            return (0, "", nil)
        }
        let store = makeStore()
        store.rename(phone, to: "QA iPhone")
        await store.screenshot(phone)

        let path = try XCTUnwrap(store.outcome?.path)
        XCTAssertNil(store.outcome?.error)
        XCTAssertEqual((path as NSString).deletingLastPathComponent, folder.path)
        XCTAssertTrue(URL(fileURLWithPath: path).lastPathComponent.hasPrefix("QA iPhone 2"))   // by its nickname
        XCTAssertTrue(path.hasSuffix(".png"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        XCTAssertEqual(fake.calls("device", "capture", "screenshot").first.flatMap { FakeDeviceCtl.value(of: "--device", in: $0) },
                       phone.udid)
        XCTAssertTrue(store.shooting.isEmpty)
    }

    func testScreenshotFails() async {
        devicectl { _, _ in (1, "ERROR: The device is locked (10003)", nil) }
        let store = makeStore()
        await store.screenshot(phone)
        XCTAssertEqual(store.outcome?.error, "Blue Phone's screenshot: it's locked: unlock it")
        XCTAssertNil(store.outcome?.path)
        XCTAssertTrue(store.shooting.isEmpty)
    }

    // MARK: Copy and Paste

    private func transferred(_ items: Int, _ types: [String]) -> FakeDeviceCtl.Answer {
        { _, _ in (0, "", ["result": ["itemCount": items, "types": types]]) }
    }

    func testCopy() async {
        let fake = devicectl(other: transferred(1, ["public.png"]))
        let store = makeStore()
        await store.clipboard(phone, .fromDevice)
        XCTAssertEqual(store.outcome?.note, "Copied an image from Blue Phone's clipboard to this Mac's")
        XCTAssertNil(store.outcome?.error)
        XCTAssertEqual(fake.calls("device", "pasteboard", "transfer", "from").count, 1)
        XCTAssertTrue(store.clipping.isEmpty)
        XCTAssertEqual(store.deviceClipboards[phone.id], Clip(items: 1, types: ["public.png"]))
    }

    func testCopyEmptyClipboard() async {
        devicectl(other: transferred(0, []))
        let store = makeStore()
        await store.clipboard(phone, .fromDevice)
        XCTAssertEqual(store.outcome?.error, "Blue Phone's clipboard is empty")
        XCTAssertEqual(store.deviceClipboards[phone.id], Clip(items: 0, types: []))   // so Copy greys out
    }

    func testCopyFails() async {
        devicectl { _, _ in (1, "ERROR: The device is locked (10003)", nil) }
        let store = makeStore()
        store.rename(phone, to: "QA iPhone")
        await store.clipboard(phone, .fromDevice)
        XCTAssertEqual(store.outcome?.error, "Couldn't copy QA iPhone's clipboard: it's locked: unlock it")
    }

    func testPaste() async {
        pasteboard.setString("hello", forType: .string)
        let fake = devicectl(other: transferred(1, ["public.utf8-plain-text"]))
        let store = makeStore()
        await store.clipboard(phone, .toDevice)
        XCTAssertEqual(store.outcome?.note, "Pasted text onto Blue Phone's clipboard")
        XCTAssertEqual(fake.calls("device", "pasteboard", "transfer", "to").count, 1)
        XCTAssertEqual(store.deviceClipboards[phone.id], Clip(items: 1, types: ["public.utf8-plain-text"]))  // Copy works now
    }

    func testPasteNeedsSomethingOnThisMacsClipboard() async {
        let fake = devicectl()
        let store = makeStore()
        await store.clipboard(phone, .toDevice)
        XCTAssertEqual(store.outcome?.error, "Nothing on this Mac's clipboard can go to Blue Phone: copy text, a link or an image first")
        XCTAssertTrue(fake.calls.isEmpty)   // devicectl isn't asked
    }

    /// Files copied in Finder are references to files on this Mac: they don't go.
    func testPasteRefusesFilesCopiedInFinder() async {
        pasteboard.writeObjects([URL(fileURLWithPath: "/etc/hosts") as NSURL])
        let fake = devicectl()
        let store = makeStore()
        await store.clipboard(phone, .toDevice)
        XCTAssertEqual(store.outcome?.error, "Nothing on this Mac's clipboard can go to Blue Phone: copy text, a link or an image first")
        XCTAssertTrue(fake.calls.isEmpty)
    }

    func testPasteNothingWent() async {
        pasteboard.setString("hello", forType: .string)
        devicectl(other: transferred(0, []))
        let store = makeStore()
        await store.clipboard(phone, .toDevice)
        XCTAssertEqual(store.outcome?.error, "Nothing on this Mac's clipboard could go to Blue Phone")
    }

    func testPasteFails() async {
        pasteboard.setString("hello", forType: .string)
        devicectl { _, _ in (1, "Connection reset by peer", nil) }
        let store = makeStore()
        await store.clipboard(phone, .toDevice)
        XCTAssertEqual(store.outcome?.error, "Couldn't paste onto Blue Phone: the connection dropped: try again")
    }

    // MARK: Open URL

    func testOpenLink() async {
        pasteboard.setString("https://www.apple.com/iphone/", forType: .string)
        let fake = devicectl()
        let store = makeStore()
        await store.openLink(phone)
        XCTAssertEqual(store.outcome?.note, "Opened apple.com/iphone on Blue Phone")
        XCTAssertEqual(store.outcome?.symbol, "link")
        XCTAssertEqual(fake.calls("device", "process", "openURL").first?[3], "https://www.apple.com/iphone/")
        XCTAssertTrue(store.opening.isEmpty)
    }

    /// A copied link is a URL on the clipboard, which wins over its text.
    func testOpenLinkPrefersTheURL() async {
        pasteboard.declareTypes([.URL, .string], owner: nil)
        pasteboard.setString("myapp://settings", forType: .URL)
        pasteboard.setString("Settings", forType: .string)
        let fake = devicectl()
        await makeStore().openLink(phone)
        XCTAssertEqual(fake.calls("device", "process", "openURL").first?[3], "myapp://settings")
    }

    func testOpenLinkNeedsALink() async {
        pasteboard.setString("hello world", forType: .string)
        let fake = devicectl()
        let store = makeStore()
        await store.openLink(phone)
        XCTAssertEqual(store.outcome?.error, "There's no link on this Mac's clipboard: copy one first")
        XCTAssertTrue(fake.calls.isEmpty)
    }

    /// On a locked device iOS asks for the passcode: the menu says so while devicectl waits, and once the link has
    /// opened, the device is known to be unlocked.
    func testOpenLinkOnALockedDevice() async {
        pasteboard.setString("apple.com", forType: .string)
        let gate = Gate()
        devicectl { _, _ in
            await gate.wait()
            return (0, "", nil)
        }
        let store = makeStore()
        await store.refresh()
        XCTAssertEqual(store.locked[phone.id], true)

        let opening = Task { await store.openLink(phone) }
        while !store.opening.contains(phone.id) { await Task.yield() }
        XCTAssertEqual(store.outcome?.note, "Unlock Blue Phone to open apple.com")
        XCTAssertEqual(store.outcome?.symbol, "lock")
        gate.release()
        await opening.value

        XCTAssertEqual(store.outcome?.note, "Opened apple.com on Blue Phone")
        XCTAssertEqual(store.locked[phone.id], false)
    }

    func testOpenLinkOnALockedDeviceNobodyUnlocked() async {
        pasteboard.setString("apple.com", forType: .string)
        devicectl { _, _ in (1, "ERROR: Operation timed out", nil) }
        let store = makeStore()
        await store.refresh()
        await store.openLink(phone)
        XCTAssertEqual(store.outcome?.error, "Couldn't open apple.com on Blue Phone: it wasn't unlocked in time")
        XCTAssertEqual(store.locked[phone.id], true)
    }

    /// The same timeout on a device that wasn't locked is just a device that isn't answering.
    func testOpenLinkTimesOut() async {
        pasteboard.setString("apple.com", forType: .string)
        devicectl { _, _ in (1, "ERROR: Operation timed out", nil) }
        let store = makeStore()
        await store.openLink(pad)
        XCTAssertEqual(store.outcome?.error,
                       "Couldn't open apple.com on iPad: it's not answering: wake it, same Wi-Fi, or a cable")
    }

    // MARK: Where captures go

    func testCaptureFolder() throws {
        XCTAssertEqual(Store.captureFolder(setting: folder.path), folder.path)
        let desktop = NSString(string: "~/Desktop").expandingTildeInPath
        XCTAssertEqual(Store.captureFolder(setting: nil), desktop)
        XCTAssertEqual(Store.captureFolder(setting: folder.appendingPathComponent("gone").path), desktop)
        let file = folder.appendingPathComponent("a-file")
        FileManager.default.createFile(atPath: file.path, contents: Data())
        XCTAssertEqual(Store.captureFolder(setting: file.path), desktop)   // a file, not a folder
        XCTAssertEqual(Store.captureFolder(setting: "~"), NSHomeDirectory())

        let date = try XCTUnwrap(DateComponents(calendar: .current, year: 2026, month: 12, day: 1, hour: 9, minute: 5,
                                                second: 7).date)
        XCTAssertEqual(Store.capturePath(for: "a/b", at: date, ext: "mp4", in: "/x"), "/x/a-b 2026-12-01 at 09.05.07.mp4")
    }
}
