import AppKit
import SwiftUI
import XCTest
@testable import DeviceSquad

/// The menu: each row's rules (which buttons work, what hovering says), and its layout as answers come and buttons
/// work: drawn off screen, as `--snapshot` draws it.
@MainActor
final class MenuTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!
    private var folder: URL!
    private var hub: FakeServices!
    private let (phone, pad, away) = { let d = Fixtures.devices(); return (d[0], d[1], d[2]) }()

    override func setUpWithError() throws {
        _ = NSApplication.shared
        suite = "devicesquad-test-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        hub = FakeServices()
    }

    override func tearDownWithError() throws {
        DeviceCtl.runner = DeviceCtl.devicectl
        WiFi.browser = WiFi.browse
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
        for recorder in hub.recorders { try? FileManager.default.removeItem(at: recorder.url) }
    }

    private func makeStore() -> Store {
        Store(defaults: defaults, pasteboard: NSPasteboard(name: .init(suite)), folder: folder.path,
              services: hub.services)
    }

    /// Blue Phone locked, the iPad unlocked, Sam’s phone away.
    private func listedStore(clipboards: [String: [[String]]] = [:],
                             other: @escaping FakeDeviceCtl.Answer = { _, _ in (0, "", nil) }) async -> Store {
        FakeDeviceCtl.fixture(locks: [phone.udid: true, pad.udid: false], clipboards: clipboards, other: other)
        let store = makeStore()
        await store.refresh()
        return store
    }

    private func row(_ store: Store, _ device: Device) -> DeviceRowState { DeviceRowState(store: store, device: device) }

    /// Draws the menu and says its size: the size the menubar window takes.
    private func draw(_ store: Store, dark: Bool = false) throws -> CGSize {
        let host = NSHostingView(rootView: DevicesMenu().environmentObject(store))
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = CGRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        XCTAssertGreaterThan(host.bounds.width, 0)
        XCTAssertGreaterThan(host.bounds.height, 0)
        return host.fittingSize
    }

    private func width(_ store: Store) throws -> CGFloat { try draw(store).width }

    // MARK: Each row's rules

    /// A device that no longer trusts this Mac: it says so under its name and on hover, and nothing works.
    func testUntrustedRow() async throws {
        FakeDeviceCtl { args, _ in
            args.starts(with: ["list", "devices"]) ? (0, "", Fixtures.untrustedJSON) : (1, "ERROR: Operation timed out", nil)
        }.install()
        let store = makeStore()
        await store.refresh()
        let blue = row(store, try XCTUnwrap(store.devices.first { $0.id == phone.id }))
        XCTAssertFalse(blue.here)
        XCTAssertEqual(blue.warning, "Doesn't trust this Mac")
        XCTAssertEqual(blue.connectionHelp, "Doesn't trust this Mac")
        XCTAssertEqual(blue.lock, .none)
        for control in [blue.screenshot, blue.record, blue.mirror, blue.clipboard(.fromDevice), blue.openLink] {
            XCTAssertEqual(control, .init(enabled: false, help: "Blue Phone doesn't trust this Mac: plug it in, unlock it, and pair it again in Xcode's Devices window"))
        }
        XCTAssertNil(row(store, pad).warning)
        _ = try width(store)   // it draws
    }

    /// A device Xcode can't reach that's announcing itself on the Wi-Fi all the same: an orange Wi-Fi, "On the
    /// Wi-Fi: plug it in once" under its name, seen now, and its buttons say to plug it in.
    func testOnTheWiFiButNotReachable() async throws {
        FakeDeviceCtl.fixture(locks: [phone.udid: true, pad.udid: false], wifi: ["sams-phone.local", "someone-else.local"])
        let store = makeStore()
        await store.refresh()
        // The first listing is what says which names to look for on the Wi-Fi.
        await store.refresh(force: true)
        let sam = row(store, away)
        XCTAssertFalse(sam.here)
        XCTAssertTrue(sam.onWiFi)
        XCTAssertEqual(sam.warning, "On the Wi-Fi: plug it in once")
        XCTAssertEqual(sam.connectionHelp, "On this Mac's Wi-Fi, but Xcode can't reach it: plugging it in for a moment brings it back")
        XCTAssertEqual(sam.seen(now: Date()), "Now")
        XCTAssertEqual(sam.screenshot, .init(enabled: false, help: "Sam’s phone is on this Mac's Wi-Fi, but Xcode can't reach it: plug it in for a moment, then it works over the Wi-Fi again"))
        XCTAssertNotNil(store.lastHere[away.id])
        // The ones Xcode reaches say nothing more.
        XCTAssertFalse(row(store, phone).onWiFi)
        XCTAssertNil(row(store, phone).warning)
        _ = try width(store)   // it draws

        // Once it stops announcing itself, it's away again.
        FakeDeviceCtl.fixture(locks: [phone.udid: true, pad.udid: false])
        await store.refresh(force: true)
        XCTAssertFalse(row(store, away).onWiFi)
        XCTAssertNil(row(store, away).warning)
        XCTAssertEqual(row(store, away).connectionHelp, "Xcode can't reach it")
    }

    /// The saved list, before devicectl answers: nothing is known to be here, so no button works yet.
    /// A watch: here, and asked whether it's locked, with Screenshot but no Copy or Paste, and no Long Shot or Open
    /// URL; on watchOS 26, no Mirror or Record either (Device Hub mirrors a watch from watchOS 27).
    func testWatchRow() async {
        let watch = Fixtures.watch()
        FakeDeviceCtl.fixture(listing: Fixtures.watchJSON, locks: [watch.udid: false])
        let store = makeStore()
        let pasteboard = NSPasteboard(name: .init(suite))
        pasteboard.clearContents()
        pasteboard.setString("https://apple.com", forType: .string)
        store.readClipboard()
        await store.refresh()
        let w = row(store, watch)
        XCTAssertTrue(w.here)
        XCTAssertEqual(store.locked[watch.id], false)
        XCTAssertEqual(w.caption, "Apple Watch Series 8")
        XCTAssertEqual(w.screenshot, .init(enabled: true, help: "Take a screenshot of Lee’s Apple Watch's screen and open it (saved where macOS saves screenshots)"))
        // No Copy or Paste at all: a watch has no clipboard.
        XCTAssertFalse(w.showsClipboard)
        XCTAssertTrue(row(store, pad).showsClipboard)
        XCTAssertFalse(w.clipboard(.fromDevice).enabled)
        XCTAssertFalse(w.clipboard(.toDevice).enabled)
        XCTAssertEqual(w.longShot, .init(enabled: false, help: "Lee’s Apple Watch is an Apple Watch: DeviceSquad can't scroll a watch's page for a long screenshot"))
        XCTAssertEqual(w.openLink, .init(enabled: false, help: "Lee’s Apple Watch is an Apple Watch: DeviceSquad can't open links on a watch"))
        let tooOld = DeviceRowState.Control(enabled: false, help: "Device Hub can only mirror an Apple Watch on watchOS 27 or later: Lee’s Apple Watch has watchOS 26.6")
        XCTAssertEqual(w.mirror, tooOld)
        XCTAssertEqual(w.record, tooOld)
        // The phones beside it keep every button.
        XCTAssertTrue(row(store, pad).openLink.enabled)
        XCTAssertTrue(row(store, pad).mirror.enabled)
    }

    /// On watchOS 27 Device Hub mirrors a watch, so Mirror and Record work; Long Shot and Open URL still don't.
    func testWatchOn27Mirrors() async {
        let watch = Fixtures.watch(os: "27.0")
        FakeDeviceCtl.fixture(listing: Fixtures.watchJSON(os: "27.0"), locks: [watch.udid: false])
        let store = makeStore()
        await store.refresh()
        let w = row(store, watch)
        XCTAssertEqual(w.mirror, .init(enabled: true, help: "Show Lee’s Apple Watch's screen live in Xcode's Device Hub, locked or not: click and drag on it to use it"))
        XCTAssertTrue(w.record.enabled)
        XCTAssertTrue(w.record.help.hasPrefix("Record Lee’s Apple Watch's screen"))
        XCTAssertFalse(w.longShot.enabled)
        XCTAssertFalse(w.showsClipboard)
    }

    func testRowsBeforeTheListing() async {
        _ = await listedStore()
        let store = makeStore()   // the next launch, before it asks
        for device in [phone, pad, away] {
            let saved = row(store, device)
            XCTAssertFalse(saved.here)
            XCTAssertEqual(saved.connectionHelp, "Looking…")
            XCTAssertEqual(saved.lock, .none)
            for control in [saved.screenshot, saved.record, saved.mirror, saved.clipboard(.fromDevice),
                            saved.clipboard(.toDevice), saved.openLink] {
                XCTAssertEqual(control, .init(enabled: false, help: "Still looking for \(device.name)"))
            }
        }
    }

    /// Listed, and asking each one that's here whether it's locked: a spinner by those, and nothing blocked yet.
    func testRowsWhileAskingAboutLocks() async {
        let gate = Gate()
        FakeDeviceCtl.fixture(locks: [phone.udid: true, pad.udid: false], lockGate: gate)
        let store = makeStore()
        let refreshing = Task { await store.refresh() }
        while !store.listed { await Task.yield() }
        XCTAssertEqual([row(store, phone).lock, row(store, pad).lock, row(store, away).lock], [.asking, .asking, .none])
        XCTAssertTrue(row(store, pad).mirror.enabled)   // unknown blocks nothing
        gate.release()
        await refreshing.value
        XCTAssertEqual([row(store, phone).lock, row(store, pad).lock, row(store, away).lock], [.locked, .none, .none])
    }

    func testRowsOnceEveryAnswerIsIn() async {
        let store = await listedStore()
        let locked = row(store, phone), unlocked = row(store, pad), gone = row(store, away)
        XCTAssertEqual([locked.connectionHelp, unlocked.connectionHelp, gone.connectionHelp],
                       ["On this Mac's Wi-Fi", "On a cable to this Mac", "Xcode can't reach it"])
        XCTAssertEqual(locked.seen(now: Date()), "Now")

        // Device Hub mirrors a device whether it's locked or not, so Mirror and Record work either way.
        XCTAssertEqual(locked.mirror, .init(enabled: true, help: "Show Blue Phone's screen live in Xcode's Device Hub, locked or not: click and drag on it to use it"))
        XCTAssertTrue(locked.record.enabled)
        XCTAssertTrue(locked.record.help.hasPrefix("Record Blue Phone's screen: its mirror in Xcode's Device Hub"))
        XCTAssertTrue(locked.screenshot.enabled)

        // Unlocked: everything works, Mirror and Record included.
        XCTAssertEqual(unlocked.mirror, .init(enabled: true, help: "Show iPad's screen live in Xcode's Device Hub, locked or not: click and drag on it to use it"))
        XCTAssertTrue(unlocked.record.enabled)
        XCTAssertTrue(unlocked.record.help.hasPrefix("Record iPad's screen: its mirror in Xcode's Device Hub"))
        XCTAssertEqual(unlocked.screenshot, .init(enabled: true, help: "Take a screenshot of iPad's screen and open it (saved where macOS saves screenshots)"))
        XCTAssertEqual(unlocked.clipboard(.fromDevice), .init(enabled: true, help: "Copy iPad's clipboard to this Mac's clipboard"))
        // Paste and Open URL wait for something on this Mac's clipboard: a link does for both.
        XCTAssertEqual(unlocked.clipboard(.toDevice), .init(enabled: false, help: "Nothing on this Mac's clipboard can go to iPad: copy text, a link or an image"))
        XCTAssertEqual(unlocked.openLink, .init(enabled: false, help: "There's no link on this Mac's clipboard: copy one to open it on iPad"))
        let pasteboard = NSPasteboard(name: .init(suite))
        pasteboard.clearContents()
        pasteboard.setString("apple.com/iphone", forType: .string)
        store.readClipboard()
        // Each says what it would send.
        XCTAssertEqual(row(store, pad).clipboard(.toDevice),
                       .init(enabled: true, help: "Paste this Mac's clipboard onto iPad's clipboard:\n“apple.com/iphone”"))
        XCTAssertEqual(row(store, pad).openLink, .init(enabled: true, help: """
            Open the link on this Mac's clipboard on iPad: a web page, in its browser
            https://apple.com/iphone
            """))
        pasteboard.clearContents()
        pasteboard.setString("hello there", forType: .string)   // text, not a link
        store.readClipboard()
        XCTAssertEqual(row(store, pad).clipboard(.toDevice),
                       .init(enabled: true, help: "Paste this Mac's clipboard onto iPad's clipboard:\n“hello there”"))
        XCTAssertFalse(row(store, pad).openLink.enabled)
        pasteboard.releaseGlobally()

        // Away: nothing works.
        for control in [gone.screenshot, gone.record, gone.mirror, gone.clipboard(.fromDevice), gone.openLink] {
            XCTAssertEqual(control, .init(enabled: false, help: "Xcode can't reach Sam’s phone: wake it and unlock it, check it's on this Mac's Wi-Fi, or plug it in"))
        }
    }
    /// Copy follows what's on the device's clipboard: greyed out while it's empty, saying what it would bring when
    /// there's something, and working while it's unknown.
    func testCopyFollowsTheDevicesClipboard() async {
        let store = await listedStore(clipboards: [pad.udid: [], phone.udid: [["public.utf8-plain-text"]]])
        XCTAssertEqual(row(store, pad).clipboard(.fromDevice),
                       .init(enabled: false, help: "iPad's clipboard is empty: copy something on it first"))
        XCTAssertEqual(row(store, phone).clipboard(.fromDevice),
                       .init(enabled: true, help: "Copy Blue Phone's clipboard to this Mac's clipboard:\ntext"))
        XCTAssertEqual(row(store, away).clipboard(.fromDevice),
                       .init(enabled: false, help: "Xcode can't reach Sam’s phone: wake it and unlock it, check it's on this Mac's Wi-Fi, or plug it in"))
    }

    /// A button that's working shows a spinner and can't be clicked again; the others in its row still work.
    func testBusyButtons() async throws {
        let gate = Gate()
        let store = await listedStore { _, _ in
            await gate.wait()
            return (1, "ERROR: Operation timed out", nil)
        }
        let pasteboard = NSPasteboard(name: .init(suite))
        pasteboard.clearContents()
        pasteboard.setString("apple.com", forType: .string)
        let work = [
            Task { await store.screenshot(pad) },
            Task { await store.clipboard(pad, .fromDevice) },
            Task { await store.openLink(pad) },
        ]
        while store.shooting.isEmpty || store.clipping.isEmpty || store.opening.isEmpty { await Task.yield() }
        let busy = row(store, pad)
        for control in [busy.screenshot, busy.clipboard(.fromDevice), busy.clipboard(.toDevice), busy.openLink] {
            XCTAssertEqual([control.busy, control.enabled], [true, false])
        }
        XCTAssertEqual(row(store, phone).screenshot.busy, false)
        XCTAssertTrue(store.capturing)  // the menubar icon's red dot while the screenshot is taken
        gate.release()
        for task in work { await task.value }
        XCTAssertEqual(row(store, pad).screenshot, .init(enabled: true, help: busy.screenshot.help))
        XCTAssertFalse(store.capturing)
        pasteboard.releaseGlobally()
    }

    /// Record: Starting waits; Stop works, and Mirror too, after the device has been unlocked.
    func testRecordButton() async {
        let gate = Gate()
        hub.startGate = gate
        let store = await listedStore()
        let starting = Task { await store.startRecording(phone) }
        while hub.recorded.isEmpty { await Task.yield() }
        XCTAssertEqual([row(store, phone).record.busy, row(store, phone).record.enabled], [true, false])
        gate.release()
        await starting.value

        FakeDeviceCtl.fixture(locks: [phone.udid: false])
        await store.refresh(force: true)
        let unlocked = row(store, phone)
        XCTAssertEqual(unlocked.record, .init(enabled: true, help: "Stop and save the recording where macOS saves screenshots, then open it"))
        XCTAssertTrue(unlocked.mirror.enabled)
        await store.stopRecording(phone)
    }

    /// The model, and the device's own name when it has a nickname.
    func testCaption() async {
        let store = await listedStore()
        XCTAssertEqual(row(store, phone).caption, "iPhone 17")
        XCTAssertEqual(row(store, pad).caption, " ")   // no model: a blank line keeps the row's height
        store.rename(phone, to: "QA iPhone")
        store.rename(pad, to: "Design iPad")
        XCTAssertEqual(row(store, phone).caption, "iPhone 17 · Blue Phone")
        XCTAssertEqual(row(store, pad).caption, "iPad")
        XCTAssertEqual(row(store, phone).title, "QA iPhone")
        store.setHidden(pad, true)
        XCTAssertTrue(row(store, pad).hidden)
    }

    func testEmptyMenuText() async {
        let none = FakeDeviceCtl { _, _ in (0, "", ["result": ["devices": []]]) }
        none.install()
        let store = makeStore()
        XCTAssertEqual(DevicesMenu.emptyText(store),
                       "No iPhone, iPad or Apple Watch is paired with this Mac. Pair one in Xcode (its Devices window, or Device Hub). For an Android phone, turn on USB debugging and plug it in (this Mac needs adb).")

        let gate = Gate()
        FakeDeviceCtl { _, _ in
            await gate.wait()
            return (0, "", Fixtures.listingJSON)
        }.install()
        let refreshing = Task { await store.refresh(force: true) }
        while !store.refreshing { await Task.yield() }
        XCTAssertEqual(DevicesMenu.emptyText(store), "Looking for devices…")
        gate.release()
        await refreshing.value

        for device in [phone, pad, away] { store.setHidden(device, true) }
        XCTAssertEqual(DevicesMenu.emptyText(store), "Every device is hidden.")
    }

    // MARK: Layout

    /// The list shows the moment the menu opens, then fills in: the menu keeps its width throughout.
    func testWidthHoldsAsAnswersCome() async throws {
        _ = await listedStore()
        let gate = Gate()
        FakeDeviceCtl.fixture(locks: [phone.udid: true, pad.udid: false], lockGate: gate)
        let store = makeStore()
        let opening = try width(store)   // the saved list

        let refreshing = Task { await store.refresh() }
        while !store.listed { await Task.yield() }
        let asking = try width(store)
        gate.release()
        await refreshing.value
        let answered = try width(store)

        XCTAssertEqual(asking, opening)
        XCTAssertEqual(answered, opening)
    }

    /// Spinners, a running Stop clock and the line under the list don't widen it either; long messages wrap.
    func testWidthHoldsWhileButtonsWork() async throws {
        let gate = Gate()
        let store = await listedStore { _, _ in
            await gate.wait()
            return (1, "ERROR: " + String(repeating: "a very long reason ", count: 6), nil)
        }
        let plain = try width(store)

        hub.startGate = gate
        let work = [Task { await store.screenshot(pad) }, Task { await store.clipboard(pad, .fromDevice) },
                    Task { await store.startRecording(phone) }]
        while store.shooting.isEmpty || store.clipping.isEmpty || hub.recorded.isEmpty { await Task.yield() }
        XCTAssertEqual(try width(store), plain, "while busy")
        gate.release()
        for task in work { await task.value }

        guard case .recording? = store.recording[phone.id] else { return XCTFail("expected a recording") }
        XCTAssertEqual(try width(store), plain, "while recording")
        await store.clipboard(pad, .fromDevice)   // a long error
        XCTAssertGreaterThan(store.outcome?.error?.count ?? 0, 100)
        XCTAssertEqual(try width(store), plain, "with a long error")
        await store.stopRecording(phone)   // a saved file
        XCTAssertNotNil(store.outcome?.path)
        XCTAssertEqual(try width(store), plain, "with a saved file")

        // devicectl stops answering: its long problem wraps across the table.
        FakeDeviceCtl { _, _ in (1, "ERROR: " + String(repeating: "the tunnel is down ", count: 6), nil) }.install()
        await store.refresh(force: true)
        XCTAssertNotNil(store.problem)
        XCTAssertEqual(try width(store), plain, "with a problem")
    }

    func testCompactIsNarrower() async throws {
        let store = await listedStore()
        let full = try width(store)
        store.compact = true
        XCTAssertLessThan(try width(store), full * 0.8)
        store.compact = false
        XCTAssertEqual(try width(store), full)
    }

    /// With no rows, the message sets the width, and a long problem wraps to it.
    func testEmptyMenus() async throws {
        FakeDeviceCtl { _, _ in (0, "", ["result": ["devices": []]]) }.install()
        let store = makeStore()
        await store.refresh()
        let empty = try width(store)
        XCTAssertEqual(empty, 420)   // the message's 392, and its padding

        FakeDeviceCtl { _, _ in (1, "ERROR: " + String(repeating: "devicectl failed badly ", count: 6), nil) }.install()
        await store.refresh(force: true)
        XCTAssertNotNil(store.problem)
        XCTAssertEqual(try width(store), empty, "with a problem")

        let hiding = await listedStore()
        for device in [phone, pad, away] { hiding.setHidden(device, true) }
        // Every device hidden: the footer's added "Show hidden (3)" needs more than the message's width, so the
        // footer sets it (473 rather than 420 on macOS 26).
        let allHidden = try width(hiding)
        XCTAssertGreaterThanOrEqual(allHidden, empty, "every device hidden")
        hiding.showHidden = true
        XCTAssertGreaterThan(try width(hiding), allHidden)
    }

    func testDarkMode() async throws {
        let store = await listedStore()
        XCTAssertEqual(try draw(store, dark: true), try draw(store))
    }
}

/// Where the menubar window goes as its size changes: under its icon, as MenuBarExtra places it when it opens.
final class WindowAnchorTests: XCTestCase {
    /// A 1512 × 982 screen, its menubar 34 high and the Dock 58, the icon 30 wide.
    private let visible = CGRect(x: 0, y: 58, width: 1512, height: 890)
    private let top: CGFloat = 947

    private func origin(width: CGFloat, height: CGFloat = 201, iconX: CGFloat = 968) -> CGPoint {
        WindowAnchor.origin(size: CGSize(width: width, height: height), top: top,
                            icon: CGRect(x: iconX, y: 951.5, width: 30, height: 29), visible: visible)
    }

    func testLeftEdgeAtTheIconWhenItFits() {
        XCTAssertEqual(origin(width: 487), CGPoint(x: 968, y: 746))
    }

    func testRightEdgeAtTheIconWhenTheLeftWouldRunOffTheScreen() {
        XCTAssertEqual(origin(width: 793), CGPoint(x: 205, y: 746))
    }

    /// Wide (right edge at the icon), then Compact: back to the left edge at the icon, not left where it was.
    func testNarrowingMovesItBackUnderTheIcon() {
        XCTAssertEqual(origin(width: 793).x + 793, 998)
        XCTAssertEqual(origin(width: 487).x, 968)
    }

    func testTopStaysAsTheHeightChanges() {
        XCTAssertEqual(origin(width: 487, height: 224).y + 224, top)
    }

    /// An icon near the screen's left: a window that fits goes from the icon; one too wide either way stays on the screen.
    func testStaysOnTheScreen() {
        XCTAssertEqual(origin(width: 1400, iconX: 40).x, 40)
        XCTAssertEqual(origin(width: 1500, iconX: 40).x, 0)
        XCTAssertEqual(origin(width: 1600, iconX: 40).x, 0)
    }
}
