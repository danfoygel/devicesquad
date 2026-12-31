import AppKit
import XCTest
@testable import DeviceSquad

/// Long Shot against real iOS rendering: the capture loop (`Store.longShot`, with its line-up checks, retakes and
/// catching up after the page goes back to the top), the stitching and the repaging, on screenshots of a real app in
/// the iOS Simulator, with its collapsing large title, floating tab bar, scroll bar and a real notification banner.
///
/// Long Shot itself can't run on a Simulator (devicectl's device commands and Device Hub's mirror are for real
/// devices), so the simulator stands in for both: `devicectl device capture screenshot` is answered with
/// `simctl io screenshot`, and a swipe on the mirror is a Darwin notification that tells the test app
/// (Tests/SimulatorApp) to scroll, as a swipe would.
///
/// Opt in, as it needs Xcode's iOS Simulator and takes a minute or two:
///
///     DEVICESQUAD_SIMULATOR_TESTS=1 swift test --filter SimulatorTests
///
/// It uses a booted iPhone simulator, or boots one (DEVICESQUAD_SIMULATOR=<name or udid> picks it), and leaves what it
/// made in .build/simulator-test (the pictures, every screenshot, and what was expected).
/// DEVICESQUAD_SIMULATOR_SEED=<n> repeats a run's scroll distances (each run's seed is in its output).
@MainActor
final class SimulatorLongShotTests: XCTestCase {
    private var simulator: Simulator!
    private let suite = "local.devicesquad.simulator-tests"

    override func setUp() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DEVICESQUAD_SIMULATOR_TESTS"] == "1",
                          "Long Shot in the iOS Simulator: set DEVICESQUAD_SIMULATOR_TESTS=1 to run it")
        simulator = try await Simulator.prepare()
    }

    override func tearDown() async throws {
        DeviceCtl.runner = DeviceCtl.devicectl
        UserDefaults().removePersistentDomain(forName: suite)
        await simulator?.finish()
    }

    func testLongShot() async throws {
        let sim = simulator!
        let seed = ProcessInfo.processInfo.environment["DEVICESQUAD_SIMULATOR_SEED"].flatMap(Int.init)
            ?? Int.random(in: 1...999)
        print("Long Shot in the Simulator: \(sim.name), seed \(seed) (DEVICESQUAD_SIMULATOR_SEED=\(seed) repeats it)")
        let page = try await sim.launch(seed: seed)
        let out = Simulator.output.appendingPathComponent("seed-\(seed)")
        try? FileManager.default.removeItem(at: out)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

        // devicectl's screenshots, from the simulator; it's asked nothing else.
        DeviceCtl.runner = { args, _ in
            guard args.starts(with: ["device", "capture", "screenshot"]),
                  let path = args.firstIndex(of: "--destination").map({ args[$0 + 1] }) else {
                return (1, "not on a simulator", nil)
            }
            let (code, output) = await sim.xcrun("simctl", "io", sim.udid, "screenshot", path)
            return (code, Simulator.explain(output), nil)
        }
        // What happens as it scrolls: a notification slides in over the page, the ad in the page changes (while it's
        // on the screen, and again), and the page goes back to the top (it reloaded) instead of scrolling.
        let banner = 3, changes: Set<Int> = [4, 6], reload = 8
        var swipes = 0
        var bannerSeen = false
        let services = Store.Services(
            canOpen: { _ in true },
            open: { _ in true },
            deviceHubWindows: { [] },
            canTouch: { _ in true },
            mirrorWindow: { _, _ in 1 },
            swipe: { _, from, to in
                swipes += 1
                XCTAssertGreaterThan(from.y, to.y, "Long Shot only swipes up")
                await sim.notify(swipes == reload ? "reload" : "scroll")
                if changes.contains(swipes) { await sim.notify("change") }
                if swipes == banner { bannerSeen = await sim.showBanner() }
                return nil
            },
            tap: { _, at in
                XCTAssertEqual(at, Store.statusBar)
                await sim.notify("top")  // a tap on the status bar scrolls to the top
                return nil
            },
            menuOpen: { false },
            closeMenu: {},
            pause: { try? await Task.sleep(nanoseconds: UInt64($0 * 1e9)) })
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(true, forKey: "keepLongShotFrames")
        let store = Store(defaults: defaults, pasteboard: NSPasteboard(name: .init(suite)), folder: out.path,
                          services: services)
        let device = Device(id: "simulator", udid: sim.udid, name: "Simulator", model: nil, here: true, cable: true,
                            lastConnection: nil)
        await store.longShot(device)

        XCTAssertNil(store.outcome?.error)
        XCTAssertNil(store.outcome?.warning, "no gaps, and it went to the end of the page")
        XCTAssertTrue(bannerSeen, "the notification banner showed")
        XCTAssertGreaterThan(swipes, reload + 3, "it scrolled on past the reload")
        let tallPath = try XCTUnwrap(store.outcome?.path)
        let widePath = try XCTUnwrap(store.outcome?.others.first)
        let frames = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: out.path)
            .first { $0.hasSuffix("-frames") }.map { out.appendingPathComponent($0).path })
        print("Long Shot in the Simulator: \(swipes) swipes; saved \(tallPath), \(widePath)")

        // Screenshots of the top and the bottom of the page, still and with nothing over them: the stitched picture
        // should be the top's screen down to where the content starts, all of the content, then the bottom's screen
        // from where the content ends.
        await sim.notify("reload")
        try await Task.sleep(nanoseconds: 1_500_000_000)
        let top = try await sim.screenshot(to: out.appendingPathComponent("expected-top.png").path)
        await sim.notify("bottom")
        try await Task.sleep(nanoseconds: 1_500_000_000)
        let bottom = try await sim.screenshot(to: out.appendingPathComponent("expected-bottom.png").path)

        let tall = try XCTUnwrap(Stitch.image(at: tallPath))
        let expected = try Picture.expected(top: top, bottom: bottom, page: page)
        try? expected.write(to: out.appendingPathComponent("expected-tall.png").path)
        let picture = try XCTUnwrap(Picture(tall))
        let compare = "compare \(tallPath) with \(out.appendingPathComponent("expected-tall.png").path)"
        XCTAssertEqual(picture.height, expected.height,
                       "the picture is \(picture.height - expected.height) rows taller than the page: \(compare)")
        // The page, all but the right 5% (where the scroll bar shows): every row once, in order, with the navigation
        // bar once at the top, the tab bar and pinned ad once at the bottom, and no notification banner. Rows of the
        // ad may show either version of it (it changed as it scrolled).
        let head = Int(page.contentTop), strip = picture.width - picture.width / 20
        let ad = (page.adRows.lowerBound + head)..<(page.adRows.upperBound + head)
        let differences = picture.differences(from: expected, or: page.references[1], at: head, in: ad,
                                              columns: 0..<strip)
        XCTAssertTrue(differences.isEmpty, "the picture differs from the page at rows \(differences): \(compare)")
        // The right 5%: the page's blank margin, the scroll bar taken out. Except where no other screenshot shows the
        // same rows clear of the bars at the top and bottom of the screen, which Long Shot can't do yet: the last
        // screen, rows seen past the navigation bar in only one screenshot after a long swipe, and two screenshots
        // close together (catching up after the page went back up) with the scroll bar in the same place on the page.
        // It's left in there, a short grey line down the edge: bounded here, and listed.
        let leftOver = picture.differences(from: expected, or: page.references[1], at: head, in: ad,
                                           columns: strip..<picture.width)
        let leftRows = leftOver.reduce(0) { $0 + $1.count }
        if !leftOver.isEmpty { print("Long Shot in the Simulator: scroll bar left in at rows \(leftOver)") }
        XCTAssertLessThan(leftRows, picture.height / 20, "the scroll bar is left in at rows \(leftOver): \(compare)")

        // The scroll bar did show in the screenshots.
        let shots = try FileManager.default.contentsOfDirectory(atPath: frames).filter { $0.hasSuffix(".png") }
        XCTAssertTrue(shots.contains { name in
            Stitch.image(at: frames + "/" + name).flatMap(Picture.init)?.hasScrollBar(page: page) ?? false
        }, "the scroll bar showed in the screenshots")

        // The wide picture: the tall one cut into screen-high pages, side by side, each cut through rows that are
        // blank on the page itself.
        let wide = try XCTUnwrap(Stitch.image(at: widePath).flatMap(Picture.init))
        let screen = page.screenHeight
        let cuts = Repage.cuts(blank: try XCTUnwrap(Repage.blankRows(tall)), screen: screen)
        XCTAssertEqual(wide.height, screen)
        XCTAssertEqual(wide.width, picture.width * (cuts.count - 1))
        for (i, (start, end)) in zip(cuts, cuts.dropFirst()).enumerated() {
            XCTAssertTrue(wide.region(x: i * picture.width, rows: 0..<(end - start),
                                      equals: picture, rows: start..<end), "page \(i + 1) is rows \(start)..<\(end)")
            if end < min(picture.height, expected.height) {
                XCTAssertTrue(expected.blank(end - 1) && expected.blank(end),
                              "the cut at row \(end) of the picture goes through something on the page")
            }
        }
    }
}

/// What the test app says about its page (page.json), in pixels.
struct PageInfo: Decodable {
    let screen: [Double]
    let contentTop: Double
    let contentBottomAtEnd: Double
    let contentHeight: Double
    let ad: [Double]
    /// The page's content drawn whole, with the first ad and with the second.
    var references: [Picture] = []

    private enum CodingKeys: String, CodingKey { case screen, contentTop, contentBottomAtEnd, contentHeight, ad }

    var screenHeight: Int { Int(screen[1]) }
    /// The ad's rows in the content (the reference pictures), a row either side for its antialiased edges.
    var adRows: Range<Int> { (Int(ad[0]) - 1)..<(Int(ad[1].rounded(.up)) + 1) }
}

/// A picture's pixels (RGBA, sRGB), to compare row by row.
struct Picture {
    let width: Int
    let height: Int
    let pixels: [UInt8]

    init(width: Int, height: Int, pixels: [UInt8]) {
        (self.width, self.height, self.pixels) = (width, height, pixels)
    }

    init?(_ image: CGImage) {
        guard let pixels = Stitch.rgba(image) else { return nil }
        self.init(width: image.width, height: image.height, pixels: pixels)
    }

    init(path: String) throws {
        guard let picture = Stitch.image(at: path).flatMap(Picture.init) else { throw TestFailure("can't read \(path)") }
        self = picture
    }

    private func row(_ y: Int) -> ArraySlice<UInt8> { pixels[(y * width * 4)..<((y + 1) * width * 4)] }

    /// What the stitched picture should be: the top screenshot down to the content, the content (with the first
    /// ad; the second is allowed for too), and the bottom screenshot from the end of the content.
    static func expected(top: Picture, bottom: Picture, page: PageInfo) throws -> Picture {
        let content = page.references[0]
        guard top.width == content.width, bottom.width == content.width, top.height == page.screenHeight else {
            throw TestFailure("the screenshots and the page's picture aren't the same width")
        }
        let head = Int(page.contentTop), tail = Int(page.contentBottomAtEnd)
        var pixels = Array(top.pixels[0..<(head * top.width * 4)])
        pixels += content.pixels
        pixels += bottom.pixels[(tail * bottom.width * 4)...]
        return Picture(width: top.width, height: head + content.height + bottom.height - tail, pixels: pixels)
    }

    /// The rows where this picture differs from what was expected in these columns, as ranges; rows in `rows` may
    /// instead match another picture placed `offset` rows down.
    func differences(from expected: Picture, or other: Picture, at offset: Int, in rows: Range<Int>,
                     columns: Range<Int>) -> [Range<Int>] {
        var bad: [Range<Int>] = []
        for y in 0..<min(height, expected.height) where !rowMatches(y, expected, y, columns: columns)
            && !(rows.contains(y) && rowMatches(y, other, y - offset, columns: columns)) {
            if let last = bad.last, last.upperBound == y { bad[bad.count - 1] = last.lowerBound..<(y + 1) }
            else { bad.append(y..<(y + 1)) }
        }
        return bad
    }

    /// Row y of this picture against row ey of another, in these columns (all of them if not given): at most 0.2%
    /// of their pixels more than 12 levels off.
    func rowMatches(_ y: Int, _ other: Picture, _ ey: Int, columns: Range<Int>? = nil) -> Bool {
        let columns = columns ?? 0..<width
        guard width == other.width, (0..<other.height).contains(ey) else { return false }
        let a = row(y), b = other.row(ey)
        var off = 0
        for x in columns {
            let i = a.startIndex + x * 4, j = b.startIndex + x * 4
            if abs(Int(a[i]) - Int(b[j])) > 12 || abs(Int(a[i + 1]) - Int(b[j + 1])) > 12
                || abs(Int(a[i + 2]) - Int(b[j + 2])) > 12 { off += 1 }
        }
        return off <= columns.count / 500
    }

    /// Whether row y is one colour all the way across.
    func blank(_ y: Int) -> Bool {
        let r = row(y), first = r.startIndex
        return stride(from: first, to: r.endIndex, by: 4).allSatisfy { i in
            (0..<3).allSatisfy { abs(Int(r[i + $0]) - Int(r[first + $0])) <= 8 }
        }
    }

    /// Whether rows of this picture, from x across, are the same as rows of a narrower one.
    func region(x: Int, rows: Range<Int>, equals other: Picture, rows theirs: Range<Int>) -> Bool {
        guard rows.count == theirs.count, x + other.width <= width else { return false }
        return zip(rows, theirs).allSatisfy { y, ty in
            let from = (y * width + x) * 4
            return pixels[from..<(from + other.width * 4)] == other.row(ty)
        }
    }

    /// Whether a screenshot shows the scroll bar: something dark in the right margin, where the page is blank,
    /// between the bars at the top and the bottom.
    func hasScrollBar(page: PageInfo) -> Bool {
        for y in stride(from: Int(page.contentTop), to: Int(page.contentBottomAtEnd), by: 2) {
            for x in (width - 30)..<(width - 2) {
                let i = (y * width + x) * 4
                if Int(pixels[i]) + Int(pixels[i + 1]) + Int(pixels[i + 2]) < 3 * 200 { return true }
            }
        }
        return false
    }

    func write(to path: String) throws {
        guard let data = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                  provider: data, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              Stitch.write(image, to: path) else { throw TestFailure("couldn't write \(path)") }
    }
}

struct TestFailure: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// An iOS simulator with the test app on it.
final class Simulator: @unchecked Sendable {
    static let bundle = "local.devicesquad.LongShotPage"
    /// Where the test leaves what it made: .build/simulator-test in the package.
    static let output = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent(".build/simulator-test")
    static let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("SimulatorApp")

    let udid: String
    let name: String
    /// Whether it was booted for the test: shut down again after.
    private let booted: Bool

    private init(udid: String, name: String, booted: Bool) {
        (self.udid, self.name, self.booted) = (udid, name, booted)
    }

    func xcrun(_ args: String..., timeout: TimeInterval = 60) async -> (Int32, String) {
        await Shell.run("/usr/bin/xcrun", args, timeout: timeout)
    }

    static func xcrun(_ args: String..., timeout: TimeInterval = 60) async -> (Int32, String) {
        await Shell.run("/usr/bin/xcrun", args, timeout: timeout)
    }

    /// The simulator named by DEVICESQUAD_SIMULATOR (a name or udid), or the booted iPhone, or the newest iPhone,
    /// booted, with its status bar still (9:41, full battery). It never picks a two-screen iPhone itself: simctl
    /// won't take a screenshot of one without being told which screen.
    static func prepare() async throws -> Simulator {
        let (code, output) = await xcrun("simctl", "list", "devices", "available", "--json")
        guard code == 0, let json = try JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any],
              let runtimes = json["devices"] as? [String: [[String: Any]]] else {
            throw TestFailure("simctl couldn't list the simulators: \(output.prefix(300))")
        }
        let devices = runtimes.filter { $0.key.contains("iOS") }.sorted { $0.key > $1.key }.flatMap(\.value)
        let wanted = ProcessInfo.processInfo.environment["DEVICESQUAD_SIMULATOR"]
        let phones = devices.filter {
            ($0["name"] as? String)?.hasPrefix("iPhone") ?? false
                && !(($0["deviceTypeIdentifier"] as? String)?.hasSuffix(".iPhone-Duo") ?? false)
        }
        guard let device = wanted.map({ w in devices.first { $0["udid"] as? String == w || $0["name"] as? String == w } })
                ?? phones.first(where: { $0["state"] as? String == "Booted" }) ?? phones.first,
              let udid = device["udid"] as? String, let name = device["name"] as? String else {
            throw TestFailure(wanted.map { "no iPhone simulator named \($0): add one in Xcode" }
                              ?? "no single-screen iPhone simulator: add one in Xcode")
        }
        let wasBooted = device["state"] as? String == "Booted"
        if !wasBooted {
            let (code, output) = await xcrun("simctl", "bootstatus", udid, "-b", timeout: 300)
            guard code == 0 else { throw TestFailure("\(name) didn't boot: \(output.suffix(300))") }
        }
        _ = await xcrun("simctl", "status_bar", udid, "override", "--time", "9:41", "--batteryState", "charged",
                        "--batteryLevel", "100", "--wifiBars", "3", "--cellularBars", "4")
        return Simulator(udid: udid, name: name, booted: !wasBooted)
    }

    /// Builds the test app, installs it afresh and opens it, then waits for it to say where its page is.
    func launch(seed: Int) async throws -> PageInfo {
        let build = Self.output.appendingPathComponent("app").path
        let (code, output) = await Shell.run("/bin/bash", [Self.app.appendingPathComponent("build.sh").path, build],
                                             timeout: 300)
        guard code == 0 else { throw TestFailure("the test app didn't build: \(output.suffix(1000))") }
        _ = await xcrun("simctl", "terminate", udid, Self.bundle)
        _ = await xcrun("simctl", "uninstall", udid, Self.bundle)
        let (installed, why) = await xcrun("simctl", "install", udid, build + "/LongShotPage.app", timeout: 120)
        guard installed == 0 else { throw TestFailure("the test app didn't install: \(why)") }
        let (launched, whyNot) = await xcrun("simctl", "launch", udid, Self.bundle, "-seed", String(seed))
        guard launched == 0 else { throw TestFailure("the test app didn't open: \(whyNot)") }
        let (_, container) = await xcrun("simctl", "get_app_container", udid, Self.bundle, "data")
        let documents = container.trimmingCharacters(in: .whitespacesAndNewlines) + "/Documents"
        for _ in 0..<60 {
            if let data = FileManager.default.contents(atPath: documents + "/page.json") {
                var page = try JSONDecoder().decode(PageInfo.self, from: data)
                page.references = try ["A", "B"].map { try Picture(path: documents + "/reference-\($0).png") }
                return page
            }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        throw TestFailure("the test app didn't draw its page")
    }

    /// Tells the test app to do something: scroll, top, reload, change, bottom.
    func notify(_ what: String) async {
        _ = await xcrun("simctl", "spawn", udid, "notifyutil", "-p", "local.devicesquad." + what)
    }

    func screenshot(to path: String) async throws -> Picture {
        let (code, output) = await xcrun("simctl", "io", udid, "screenshot", path)
        guard code == 0 else { throw TestFailure("simctl couldn't take a screenshot: \(Self.explain(output))") }
        return try Picture(path: path)
    }

    /// What simctl said, or what to do about it when it's that the simulator has two screens. One short line: Long
    /// Shot's error shows only that much.
    static func explain(_ output: String) -> String {
        guard output.contains("Cannot choose between"), output.contains("displays") else { return output }
        return "two-screen simulators aren't supported: set DEVICESQUAD_SIMULATOR to a single-screen iPhone"
    }

    /// A real notification banner over the page, from Messages (which may notify without asking: the test app can't
    /// be allowed to show banners without someone tapping Allow). Whether it showed: the top of the screen changed.
    func showBanner() async -> Bool {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("devicesquad-banner-\(UUID())")
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        try? await Task.sleep(nanoseconds: 800_000_000)  // the scroll before it settles
        guard let before = try? await screenshot(to: scratch.appendingPathComponent("before.png").path) else { return false }
        let payload = scratch.appendingPathComponent("push.json")
        try? Data(#"{"aps":{"alert":{"title":"Breaking news","body":"A notification banner, sliding in over the page"}}}"#.utf8)
            .write(to: payload)
        _ = await xcrun("simctl", "push", udid, "com.apple.MobileSMS", payload.path)
        for i in 0..<10 {
            guard let now = try? await screenshot(to: scratch.appendingPathComponent("\(i).png").path) else { continue }
            // The banner covers the top tenth of the screen or so, below the status bar.
            let rows = (before.height * 3 / 40)..<(before.height / 7)
            if rows.contains(where: { !now.rowMatches($0, before, $0) }) { return true }
        }
        return false
    }

    /// Puts the status bar back, takes the test app off, and shuts the simulator down if the test booted it.
    func finish() async {
        _ = await xcrun("simctl", "terminate", udid, Self.bundle)
        _ = await xcrun("simctl", "status_bar", udid, "clear")
        if booted { _ = await xcrun("simctl", "shutdown", udid) }
    }
}
