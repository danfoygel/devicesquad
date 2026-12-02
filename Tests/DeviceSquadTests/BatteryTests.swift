import AppKit
import SwiftUI
import XCTest
@testable import DeviceSquad

/// Reading the battery from a screenshot's status bar: real ones from the Simulator, and ones drawn here for what the
/// Simulator won't show (the percentage, Low Power Mode). Then the Battery setting: off until it's ticked, and what
/// the menu shows once it is.
@MainActor
final class BatteryTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!
    private let (phone, pad, away) = { let d = Fixtures.devices(); return (d[0], d[1], d[2]) }()

    override func setUpWithError() throws {
        _ = NSApplication.shared
        suite = "devicesquad-test-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    override func tearDownWithError() throws {
        DeviceCtl.runner = DeviceCtl.devicectl
        defaults.removePersistentDomain(forName: suite)
    }

    private func makeStore() -> Store {
        Store(defaults: defaults, pasteboard: NSPasteboard(name: .init(suite)), folder: NSTemporaryDirectory())
    }

    // MARK: Reading a status bar

    /// iPhone 17, iPad and iPhone SE status bars, light and dark, on the Home Screen and in an app, at various levels,
    /// charging or not: each read to within a few percent from how full the icon is.
    func testReadsSimulatorStatusBars() throws {
        XCTAssertGreaterThanOrEqual(Fixtures.statusBars.count, 9)
        for name in Fixtures.statusBars {
            let parts = name.split(separator: "-")
            let (state, level) = (String(parts[parts.count - 2]), try XCTUnwrap(Int(parts[parts.count - 1])))
            let battery = try XCTUnwrap(StatusBar.battery(inScreenshotAt: Fixtures.statusBar(name).path), name)
            XCTAssertEqual(Double(battery.level), Double(level), accuracy: 3, name)
            XCTAssertEqual(battery.charging, state != "discharging", name)
            XCTAssertFalse(battery.lowPower, name)
            // The Simulator doesn't show the percentage; the charging bolt looks like a 4, but isn't taken for one.
            XCTAssertFalse(battery.exact, name)
        }
    }

    /// With Battery Percentage on, the number in the icon is the level.
    func testReadsThePercentage() throws {
        let battery = try XCTUnwrap(StatusBar.battery(in: Self.statusBar(level: 67, number: "67")))
        XCTAssertEqual(battery, Battery(level: 67, exact: true, charging: false, lowPower: false, at: battery.at))
        // On an iPad it's beside the icon.
        let beside = try XCTUnwrap(StatusBar.battery(in: Self.statusBar(level: 42, number: "42%", numberBeside: true)))
        XCTAssertEqual(beside.level, 42)
        XCTAssertTrue(beside.exact)
    }

    /// A number that doesn't agree with the icon isn't the battery's.
    func testIgnoresANumberTheIconDisagreesWith() throws {
        let battery = try XCTUnwrap(StatusBar.battery(in: Self.statusBar(level: 30, number: "67")))
        XCTAssertEqual(Double(battery.level), 30, accuracy: 2)
        XCTAssertFalse(battery.exact)
    }

    func testLowPowerMode() throws {
        let yellow = CGColor(srgbRed: 1, green: 0.84, blue: 0.04, alpha: 1)
        let battery = try XCTUnwrap(StatusBar.battery(in: Self.statusBar(level: 40, fill: yellow)))
        XCTAssertEqual(Double(battery.level), 40, accuracy: 2)
        XCTAssertTrue(battery.lowPower)
        XCTAssertFalse(battery.charging)
    }

    /// No status bar, nothing like a battery in it, or one lower than a status bar goes: nothing is read.
    func testNoBattery() throws {
        XCTAssertNil(StatusBar.battery(in: Self.statusBar(level: nil)))
        XCTAssertNil(StatusBar.battery(in: Self.statusBar(level: 50, size: CGSize(width: 39, height: 39))))
        XCTAssertNil(StatusBar.battery(in: Self.statusBar(level: 50, top: 400, height: 600)))
        XCTAssertNil(StatusBar.battery(inScreenshotAt: "/nonexistent/screen.png"))
    }

    func testNumberText() {
        XCTAssertEqual(StatusBar.number(in: "87"), 87)
        XCTAssertEqual(StatusBar.number(in: "87%"), 87)
        XCTAssertEqual(StatusBar.number(in: " 100 % "), 100)
        XCTAssertEqual(StatusBar.number(in: "5"), 5)
        for text in ["101", "9:41", "5G", "LTE", "", "%", "1000", "٤٢"] { XCTAssertNil(StatusBar.number(in: text), text) }
    }

    /// The screenshot goes to a file of its own, deleted once the battery's read.
    func testScreenshotIsDeleted() async throws {
        var destination: String?
        FakeDeviceCtl.fixture(screens: [phone.udid: "iphone17-light-home-discharging-67"], other: { _, _ in (1, "", nil) })
        let spy = DeviceCtl.runner
        DeviceCtl.runner = { args, timeout in
            if args.starts(with: ["device", "capture", "screenshot"]) {
                destination = FakeDeviceCtl.value(of: "--destination", in: args)
            }
            return await spy(args, timeout)
        }
        guard case .read(let battery) = await DeviceCtl.battery(udid: phone.udid) else { return XCTFail("no reading") }
        XCTAssertEqual(battery.level, 67)
        let path = try XCTUnwrap(destination)
        XCTAssertTrue(path.hasPrefix(FileManager.default.temporaryDirectory.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        // A device that doesn't answer: nothing.
        let none = await DeviceCtl.battery(udid: pad.udid)
        XCTAssertEqual(none, .noAnswer)
    }

    /// A screen that's off (asleep, or the always-on lock screen, which hides the battery) isn't screenshotted.
    func testAsleep() async {
        let fake = FakeDeviceCtl.fixture(screens: [phone.udid: "iphone17-light-home-discharging-67"], asleep: [phone.udid])
        let read = await DeviceCtl.battery(udid: phone.udid)
        XCTAssertEqual(read, .asleep)
        XCTAssertTrue(fake.calls("device", "capture", "screenshot").isEmpty)
        // A screenshot with no status bar.
        FakeDeviceCtl.fixture()
        let blank = await DeviceCtl.battery(udid: phone.udid)
        XCTAssertEqual(blank, .hidden)
    }

    // MARK: The Battery setting

    func testOffByDefault() async {
        let fake = FakeDeviceCtl.fixture(screens: [phone.udid: "iphone17-light-home-discharging-67"])
        let store = makeStore()
        XCTAssertFalse(store.showBattery)
        await store.refresh()
        XCTAssertTrue(fake.calls("device", "capture", "screenshot").isEmpty)
        XCTAssertTrue(store.batteries.isEmpty)
    }

    /// Ticked, each refresh reads the battery of each device that's here; the readings are kept, and the next launch
    /// shows them (as of when they were read).
    func testReadsEachDeviceThatsHere() async throws {
        let fake = FakeDeviceCtl.fixture(screens: [phone.udid: "iphone17-dark-app-charging-23",
                                                   pad.udid: "ipad-light-home-discharging-50"])
        defaults.set(true, forKey: "showBattery")
        let store = makeStore()
        XCTAssertTrue(store.showBattery)
        await store.refresh()
        XCTAssertEqual(fake.calls("device", "capture", "screenshot").compactMap { FakeDeviceCtl.value(of: "--device", in: $0) }
                           .sorted(), [phone.udid, pad.udid].sorted())
        XCTAssertEqual(store.batteries[phone.id]?.level, 23)
        XCTAssertEqual(store.batteries[phone.id]?.charging, true)
        XCTAssertEqual(store.batteries[pad.id]?.level, 50)
        XCTAssertNil(store.batteries[away.id])
        XCTAssertTrue(store.readingBatteries.isEmpty)

        let next = makeStore()
        XCTAssertEqual(next.batteries, store.batteries)
    }

    /// A screen that shows no status bar keeps the last reading.
    func testKeepsTheLastReading() async {
        defaults.set(true, forKey: "showBattery")
        FakeDeviceCtl.fixture(screens: [phone.udid: "iphone17-light-home-discharging-67"])
        let store = makeStore()
        await store.refresh()
        let first = store.batteries[phone.id]
        XCTAssertEqual(first?.level, 67)
        FakeDeviceCtl.fixture()   // the screenshot comes back empty
        await store.refresh(force: true)
        XCTAssertEqual(store.batteries[phone.id], first)
    }

    /// Ticking it reads the batteries at once; unticking it forgets them.
    func testTickingAndUnticking() async throws {
        FakeDeviceCtl.fixture(screens: [phone.udid: "iphone17-light-home-discharging-67"])
        let store = makeStore()
        await store.refresh()
        store.showBattery = true
        XCTAssertTrue(defaults.bool(forKey: "showBattery"))
        for _ in 0..<200 where store.batteries[phone.id] == nil { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(store.batteries[phone.id]?.level, 67)
        XCTAssertTrue(store.readingBatteries.isEmpty)

        store.showBattery = false
        XCTAssertTrue(store.batteries.isEmpty)
        XCTAssertNil(defaults.data(forKey: "batteries"))
        XCTAssertTrue(makeStore().batteries.isEmpty)
    }

    // MARK: The Battery column

    func testBatteryCell() async throws {
        defaults.set(true, forKey: "showBattery")
        let gate = Gate()
        let fake = FakeDeviceCtl.fixture(screens: [phone.udid: "iphone17-light-home-discharging-67"])
        DeviceCtl.runner = { [answer = DeviceCtl.runner] args, timeout in
            if args.starts(with: ["device", "capture", "screenshot"]) { await gate.wait() }
            return await answer(args, timeout)
        }
        _ = fake
        let store = makeStore()
        let refresh = Task { await store.refresh() }
        for _ in 0..<200 where store.readingBatteries.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        let now = Date()
        func cell(_ device: Device, at time: Date = now) -> DeviceRowState.BatteryCell {
            DeviceRowState(store: store, device: device).battery(now: time)
        }
        XCTAssertEqual(cell(phone), .init(text: "", busy: true, help: "Reading Blue Phone's battery from its status bar"))
        XCTAssertEqual(cell(away).text, "–")
        XCTAssertEqual(cell(away).help, "Sam’s phone's battery hasn't been read: it's read from the status bar while the device is here")
        let reading = try width(store)
        gate.release()
        await refresh.value

        let read = cell(phone, at: store.batteries[phone.id]!.at)
        XCTAssertEqual(read.symbol, "battery.75")
        XCTAssertEqual(read.text, "~67%")
        XCTAssertEqual(read.tint, .plain)
        XCTAssertEqual(read.help, "About 67%\nRead from Blue Phone's status bar just now\nMeasured from the battery icon: turn on Battery Percentage on the device for the exact number")
        // The iPad's screenshot showed no status bar.
        XCTAssertEqual(cell(pad).text, "–")
        XCTAssertEqual(cell(pad).help, "Couldn't see iPad's battery: its status bar wasn't showing (an app hides it, or a notification covers it)")
        // Half an hour on, faded.
        XCTAssertEqual(cell(phone, at: store.batteries[phone.id]!.at.addingTimeInterval(1800)).tint, .faded)
        // The menu keeps its width as the readings come.
        XCTAssertEqual(try width(store), reading)
    }

    /// Asleep: it says so, and keeps the last reading (faded once it's old) with why there's no new one.
    func testAsleepCell() async throws {
        defaults.set(true, forKey: "showBattery")
        FakeDeviceCtl.fixture(screens: [phone.udid: "iphone17-light-home-discharging-67"], asleep: [pad.udid])
        let store = makeStore()
        await store.refresh()
        let now = Date()
        let asleep = DeviceRowState(store: store, device: pad).battery(now: now)
        XCTAssertEqual(asleep, .init(symbol: "moon.zzz", text: "Asleep", tint: .faded,
                                     help: "iPad's screen is off, so its battery can't be read: it's read from the status bar, the next time the menu opens with the screen on"))
        // The phone falls asleep: its reading stays, with why it wasn't read again.
        FakeDeviceCtl.fixture(asleep: [phone.udid, pad.udid])
        await store.refresh(force: true)
        let kept = DeviceRowState(store: store, device: phone).battery(now: now.addingTimeInterval(600))
        XCTAssertEqual(kept.text, "~67%")
        XCTAssertEqual(kept.tint, .faded)
        XCTAssertTrue(kept.help.hasSuffix("\nNow: Blue Phone's screen is off, so its battery can't be read: it's read from the status bar, the next time the menu opens with the screen on"), kept.help)
    }

    func testBatteryCellColours() throws {
        let now = Date()
        func cell(_ battery: Battery) throws -> DeviceRowState.BatteryCell {
            defaults.set(try JSONEncoder().encode([phone.id: battery]), forKey: "batteries")
            return DeviceRowState(store: makeStore(), device: phone).battery(now: now)
        }
        let charging = try cell(Battery(level: 23, exact: true, charging: true, lowPower: false, at: now))
        XCTAssertEqual(charging.symbol, "battery.100.bolt")
        XCTAssertEqual(charging.text, "23%")
        XCTAssertEqual(charging.tint, .green)
        XCTAssertEqual(charging.help, "23%, charging\nRead from Blue Phone's status bar just now")
        let low = try cell(Battery(level: 8, exact: true, charging: false, lowPower: false, at: now))
        XCTAssertEqual(low.symbol, "battery.0")
        XCTAssertEqual(low.tint, .red)
        let saving = try cell(Battery(level: 55, exact: false, charging: false, lowPower: true, at: now.addingTimeInterval(-120)))
        XCTAssertEqual(saving.symbol, "battery.50")
        XCTAssertEqual(saving.tint, .yellow)
        XCTAssertTrue(saving.help.hasPrefix("About 55%, in Low Power Mode\nRead from Blue Phone's status bar 2m ago"))
    }

    func testColumnOnlyWhenTicked() async throws {
        FakeDeviceCtl.fixture()
        let store = makeStore()
        await store.refresh()
        let without = try width(store)
        store.showBattery = true
        XCTAssertGreaterThan(try width(store), without)
        store.showBattery = false
        XCTAssertEqual(try width(store), without)
    }

    /// The menu's width, drawn as the menubar draws it.
    private func width(_ store: Store) throws -> CGFloat {
        let host = NSHostingView(rootView: DevicesMenu().environmentObject(store))
        host.frame = CGRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        return host.fittingSize.width
    }

    // MARK: Drawing a status bar

    /// The top of an iPhone screenshot (3x) with its battery at the top right: `level` percent full of `fill`, the
    /// rest see-through white, `number` cut out of the middle (or drawn beside it, as an iPad does). No level: no
    /// battery.
    static func statusBar(level: Int?, fill: CGColor = CGColor(gray: 1, alpha: 1), number: String? = nil,
                          numberBeside: Bool = false, size: CGSize = CGSize(width: 75, height: 39), top: CGFloat = 79,
                          height: Int = 200) -> CGImage {
        let width = 1206
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let level else { return context.makeImage()! }
        // CoreGraphics counts from the bottom.
        let body = CGRect(x: 1017, y: CGFloat(height) - top - size.height, width: size.width, height: size.height)
        let shape = CGPath(roundedRect: body, cornerWidth: 12, cornerHeight: 12, transform: nil)
        context.addPath(shape)
        context.setFillColor(CGColor(gray: 1, alpha: 0.5))
        context.fillPath()
        context.saveGState()
        context.addPath(shape)
        context.clip()
        context.setFillColor(fill)
        context.fill(CGRect(x: body.minX, y: body.minY, width: body.width * CGFloat(level) / 100, height: body.height))
        context.restoreGState()
        if let number {
            let font = NSFont.systemFont(ofSize: 30, weight: .bold)
            let colour = numberBeside ? NSColor.white : NSColor.black
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: number, attributes: [
                .font: font, .foregroundColor: colour]))
            let bounds = CTLineGetImageBounds(line, context)
            let x = numberBeside ? body.minX - bounds.width - 14 : body.midX - bounds.width / 2
            context.textPosition = CGPoint(x: x - bounds.minX, y: body.midY - bounds.height / 2 - bounds.minY)
            CTLineDraw(line, context)
        }
        return context.makeImage()!
    }
}
