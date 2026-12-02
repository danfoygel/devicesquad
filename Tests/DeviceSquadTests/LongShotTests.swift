import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import DeviceSquad

/// A made-up page and screenshots of it scrolled to different places: rows in bands of dark and light blocks (every
/// band different), a header and footer that stay put, and optionally bars that float over the page and show it
/// darkened through them, as a translucent navigation bar and a floating tab bar do.
struct FakePage {
    static let width = 160
    /// The screen: a header (status bar and navigation bar) of 60 rows, 390 rows of page, a footer of 30.
    static let screen = 480, header = 60, footer = 30
    static var shown: Int { screen - header - footer }

    let height: Int
    /// The page's pixels, RGBA, top row first.
    let pixels: [UInt8]
    /// Bars over the page, in screen rows: the page shows through them darkened.
    var overlays: [Range<Int>] = []

    init(height: Int, seed: Int = 1) {
        self.height = height
        var pixels = [UInt8](repeating: 255, count: Self.width * height * 4)
        for y in 0..<height {
            let band = y / 4
            guard band % 11 != 10 else { continue }  // a blank band now and then, like the space between paragraphs
            for x in 0..<Self.width {
                let block = x / 10
                var h = UInt32(truncatingIfNeeded: band &* 7919 &+ block &* 104_729 &+ seed &* 31)
                h = (h ^ (h >> 13)) &* 0x5bd1e995
                h ^= h >> 15
                let dark = h & 1 == 0
                let i = (y * Self.width + x) * 4
                pixels[i] = dark ? 30 : 220
                pixels[i + 1] = dark ? UInt8(40 + h % 60) : 230
                pixels[i + 2] = dark ? 90 : UInt8(150 + h % 100)
            }
        }
        self.pixels = pixels
    }

    /// The header's or footer's pixels: a pattern of their own, the same in every frame.
    private static func chrome(_ y: Int, _ x: Int) -> (UInt8, UInt8, UInt8) {
        ((x / 20 + y / 6) % 2 == 0) ? (10, 10, 10) : (200, 60, UInt8(100 + y % 50))
    }

    /// The screen with the page scrolled down by `offset` rows.
    func frame(at offset: Int) -> CGImage {
        var out = [UInt8](repeating: 0, count: Self.width * Self.screen * 4)
        for y in 0..<Self.screen {
            for x in 0..<Self.width {
                let o = (y * Self.width + x) * 4
                let pageRow = offset + y - Self.header
                if y < Self.header || y >= Self.screen - Self.footer {
                    let (r, g, b) = Self.chrome(y, x)
                    out[o] = r; out[o + 1] = g; out[o + 2] = b
                } else {
                    let i = (pageRow * Self.width + x) * 4
                    let over = overlays.contains { $0.contains(y) }
                    for c in 0..<3 { out[o + c] = over ? pixels[i + c] / 3 : pixels[i + c] }
                }
                out[o + 3] = 255
            }
        }
        return Self.image(out, width: Self.width, height: Self.screen)
    }

    /// What the stitched picture should be when the frames went down to `last`: the header, the page from the top to
    /// as far as the last frame showed, the footer, with the top bars where the first frame had them and the bottom
    /// bars where the last frame had them.
    func expected(last: Int) -> CGImage {
        let rows = last + Self.shown
        let height = Self.header + rows + Self.footer
        var out = [UInt8](repeating: 0, count: Self.width * height * 4)
        let first = frame(at: 0).pixels, final = frame(at: last).pixels
        for y in 0..<height {
            for x in 0..<Self.width {
                let o = (y * Self.width + x) * 4
                // The header and anything floating at the top: the first frame's. The footer and anything floating
                // at the bottom: the last frame's. In between, the page.
                let fromLast = y - (height - Self.screen)
                if y < Self.header || overlays.contains(where: { $0.contains(y) && $0.upperBound <= Self.screen / 2 }) {
                    for c in 0..<4 { out[o + c] = first[(y * Self.width + x) * 4 + c] }
                } else if fromLast >= Self.screen - Self.footer
                            || overlays.contains(where: { $0.contains(fromLast) && $0.lowerBound > Self.screen / 2 }) {
                    for c in 0..<4 { out[o + c] = final[(fromLast * Self.width + x) * 4 + c] }
                } else {
                    let i = ((y - Self.header) * Self.width + x) * 4
                    for c in 0..<3 { out[o + c] = pixels[i + c] }
                    out[o + 3] = 255
                }
            }
        }
        return Self.image(out, width: Self.width, height: height)
    }

    static func image(_ pixels: [UInt8], width: Int, height: Int) -> CGImage {
        let data = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: data, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    static func write(_ image: CGImage, to path: String) {
        let out = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString,
                                                  1, nil)!
        CGImageDestinationAddImage(out, image, nil)
        CGImageDestinationFinalize(out)
    }
}

extension CGImage {
    /// Its pixels as RGBA, 8 bits each, top row first.
    var pixels: [UInt8] {
        var out = [UInt8](repeating: 0, count: width * height * 4)
        out.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                    bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(self, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return out
    }
}

/// Stitching screenshots of a scrolled page into one tall picture.
final class StitchTests: XCTestCase {
    private func stitched(_ page: FakePage, offsets: [Int]) -> (CGImage?, Stitch.Plan) {
        let frames = offsets.map(page.frame(at:))
        let plan = Stitch.plan(frames.map { Stitch.rows(of: $0)! })
        return (Stitch.render(plan, frames: frames), plan)
    }

    private func assertSame(_ image: CGImage?, _ expected: CGImage, file: StaticString = #filePath, line: UInt = #line) {
        guard let image else { return XCTFail("nothing was stitched", file: file, line: line) }
        XCTAssertEqual(image.height, expected.height, file: file, line: line)
        XCTAssertEqual(image.width, expected.width, file: file, line: line)
        guard image.height == expected.height else { return }
        let (a, b) = (image.pixels, expected.pixels)
        let row = (0..<image.height).first { y in a[(y * image.width * 4)..<((y + 1) * image.width * 4)]
            != b[(y * image.width * 4)..<((y + 1) * image.width * 4)] }
        XCTAssertNil(row, "the pictures differ from row \(row ?? 0)", file: file, line: line)
    }

    func testShift() {
        let page = FakePage(height: 900)
        let a = Stitch.rows(of: page.frame(at: 0))!, b = Stitch.rows(of: page.frame(at: 150))!
        let (top, bottom) = Stitch.fixed([a, b])
        XCTAssertEqual(top, FakePage.header)
        XCTAssertEqual(bottom, FakePage.screen - FakePage.footer)
        XCTAssertEqual(Stitch.shift(from: a, to: b, top: top, bottom: bottom), 150)
        XCTAssertNil(Stitch.shift(from: b, to: a, top: top, bottom: bottom))  // that way, it scrolled up
    }

    /// Four screens a swipe apart, the last one short (the end of the page): the whole page, with the header and
    /// footer once each.
    func testWholePage() {
        let page = FakePage(height: 800)
        let (image, plan) = stitched(page, offsets: [0, 150, 300, 410])
        XCTAssertEqual(plan.gaps, 0)
        XCTAssertEqual(plan.pieces.map(\.frame), [0, 1, 2, 3])
        assertSame(image, page.expected(last: 410))
    }

    /// A translucent navigation bar and a floating tab bar over the page: each shows once, the first frame's at the top
    /// and the last frame's at the bottom, not at every seam.
    func testFloatingBars() {
        var page = FakePage(height: 800)
        page.overlays = [60..<100, 400..<440]
        let (image, plan) = stitched(page, offsets: [0, 140, 280, 410])
        XCTAssertEqual(plan.gaps, 0)
        assertSame(image, page.expected(last: 410))
    }

    /// A frame that didn't move, or went back up, adds nothing.
    func testStillAndBackwards() {
        let page = FakePage(height: 800)
        let (image, plan) = stitched(page, offsets: [0, 0, 150, 100, 300, 410, 410])
        XCTAssertEqual(plan.pieces.map(\.frame), [0, 2, 4, 5])
        assertSame(image, page.expected(last: 410))
    }

    /// Frames that don't overlap are joined anyway, counted as a gap.
    func testGap() {
        let page = FakePage(height: 1200)
        let (image, plan) = stitched(page, offsets: [0, 500])
        XCTAssertEqual(plan.gaps, 1)
        XCTAssertEqual(image?.height, FakePage.screen * 2 - FakePage.header - FakePage.footer)
    }

    func testOneFrame() {
        let page = FakePage(height: 800)
        let (image, plan) = stitched(page, offsets: [0])
        XCTAssertEqual(plan.pieces, [.init(frame: 0, rows: 0..<FakePage.screen)])
        assertSame(image, page.frame(at: 0))
    }

    /// The same page with a different status bar (the clock ticked) is the same place.
    func testSameIgnoresStatusBar() {
        let page = FakePage(height: 800)
        var pixels = page.frame(at: 0).pixels
        for i in 0..<(FakePage.width * 10 * 4) where i % 4 == 0 { pixels[i] = 255 &- pixels[i] }
        let ticked = FakePage.image(pixels, width: FakePage.width, height: FakePage.screen)
        XCTAssertTrue(Stitch.same(Stitch.rows(of: page.frame(at: 0))!, Stitch.rows(of: ticked)!))
        XCTAssertFalse(Stitch.same(Stitch.rows(of: page.frame(at: 0))!, Stitch.rows(of: page.frame(at: 4))!))
    }

    func testStitchFiles() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("devicesquad-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let page = FakePage(height: 800)
        let paths = [0, 200, 410].enumerated().map { i, offset -> String in
            let path = folder.appendingPathComponent("\(i).png").path
            FakePage.write(page.frame(at: offset), to: path)
            return path
        }
        let out = folder.appendingPathComponent("tall.png").path
        let plan = try XCTUnwrap(Stitch.stitch(paths, to: out))
        XCTAssertEqual(plan.gaps, 0)
        assertSame(Stitch.image(at: out), page.expected(last: 410))
        XCTAssertNil(Stitch.stitch([folder.appendingPathComponent("none.png").path], to: out))
    }
}

/// Long Shot from the button to the saved picture, with a fake devicectl whose screenshots scroll as the fake mirror
/// is swiped.
@MainActor
final class LongShotTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!
    private var folder: URL!
    private var hub: FakeServices!
    private let phone = Fixtures.devices()[0]
    private let page = FakePage(height: 800)

    override func setUpWithError() throws {
        suite = "devicesquad-test-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        hub = FakeServices()
    }

    override func tearDownWithError() throws {
        DeviceCtl.runner = DeviceCtl.devicectl
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    private func makeStore() -> Store {
        Store(defaults: defaults, pasteboard: NSPasteboard(name: .init(suite)), folder: folder.path,
              services: hub.services)
    }

    /// devicectl's screenshots: the page scrolled 150 rows further for each swipe so far, as far as it goes.
    @discardableResult
    private func devicectl() -> FakeDeviceCtl {
        let (hub, page) = (hub!, page)
        return FakeDeviceCtl.fixture { args, _ in
            guard args.starts(with: ["device", "capture", "screenshot"]),
                  let path = FakeDeviceCtl.value(of: "--destination", in: args) else { return (0, "", nil) }
            FakePage.write(page.frame(at: min(hub.swipes * 150, page.height - FakePage.shown)), to: path)
            return (0, "", nil)
        }
    }

    func testLongShot() async throws {
        let fake = devicectl()
        let store = makeStore()
        store.rename(phone, to: "QA iPhone")
        await store.longShot(phone)

        XCTAssertNil(store.outcome?.error)
        XCTAssertNil(store.outcome?.warning)
        let path = try XCTUnwrap(store.outcome?.path)
        XCTAssertEqual((path as NSString).deletingLastPathComponent, folder.path)
        XCTAssertTrue(URL(fileURLWithPath: path).lastPathComponent.hasPrefix("QA iPhone 2"))
        let image = try XCTUnwrap(Stitch.image(at: path))
        XCTAssertEqual(image.pixels, page.expected(last: 410).pixels)
        // It opened the mirror, tapped the status bar to go to the top, and swiped until the page stopped: 0, 150, 300
        // and 410 rows down, then a swipe that didn't move it.
        XCTAssertEqual(hub.opened, [Store.mirrorURL(for: phone)!])
        XCTAssertEqual(hub.taps, [Store.statusBar])
        XCTAssertEqual(hub.swipes, 4)
        XCTAssertEqual(fake.calls("device", "capture", "screenshot").count, 5)
        XCTAssertTrue(store.longShots.isEmpty)
        XCTAssertEqual(hub.menuClosings, 1)  // the menu closes: swipes move the pointer to the mirror
    }

    /// The menu opened while it scrolls (to click Stop): it waits, and goes on once the menu is closed.
    func testMenuOpenPauses() async throws {
        devicectl()
        let store = makeStore()
        let lock = NSLock()
        var asked = 0
        hub.menuIsOpen = { lock.withLock { asked += 1; return (2...4).contains(asked) } }
        await store.longShot(phone)
        XCTAssertEqual(lock.withLock { asked }, 4 + 3)  // once before each of the 4 swipes, and 3 more while it waited
        XCTAssertEqual(try XCTUnwrap(store.outcome?.path.flatMap(Stitch.image(at:))).pixels,
                       page.expected(last: 410).pixels)
    }

    /// Stopping with the menu open stops at once, without waiting for it to close.
    func testStopWithMenuOpen() async throws {
        devicectl()
        let store = makeStore()
        hub.menuIsOpen = { true }
        let task = Task { await store.longShot(phone) }
        while store.longShots[phone.id] != .scrolling(frames: 1) { await Task.yield() }
        store.stopLongShot(phone)
        await task.value
        XCTAssertEqual(hub.swipes, 0)
        XCTAssertNotNil(store.outcome?.path)
    }

    /// A window over the mirror: it saves what it has, and says why it stopped.
    func testCovered() async throws {
        devicectl()
        hub.swiped = { count in if count == 2 { self.hub.swipeRefusal = "another window covered its mirror" } }
        let store = makeStore()
        await store.longShot(phone)
        XCTAssertEqual(try XCTUnwrap(store.outcome?.path.flatMap(Stitch.image(at:))).pixels,
                       page.expected(last: 150).pixels)
        XCTAssertEqual(store.outcome?.warning, "It stopped before the end of the page: another window covered its mirror")
    }

    func testCannotTap() async {
        let fake = devicectl()
        hub.tapRefusal = "another window covered its mirror"
        let store = makeStore()
        await store.longShot(phone)
        XCTAssertEqual(store.outcome?.error, "Couldn't scroll Blue Phone: another window covered its mirror")
        XCTAssertTrue(fake.calls("device", "capture", "screenshot").isEmpty)
        XCTAssertTrue(store.longShots.isEmpty)
    }

    func testStop() async throws {
        devicectl()
        let store = makeStore()
        hub.swiped = { count in
            if count == 2 { await MainActor.run { store.stopLongShot(self.phone) } }
        }
        await store.longShot(phone)
        let image = try XCTUnwrap(store.outcome?.path.flatMap(Stitch.image(at:)))
        XCTAssertEqual(image.pixels, page.expected(last: 150).pixels)
        XCTAssertEqual(hub.swipes, 2)
        XCTAssertTrue(store.longShots.isEmpty)
    }

    func testShowsItsState() async {
        devicectl()
        let store = makeStore()
        var seen: [Store.LongShot?] = []
        hub.swiped = { _ in let state = await MainActor.run { store.longShots[self.phone.id] }; seen.append(state) }
        await store.longShot(phone)
        XCTAssertEqual(seen, [.scrolling(frames: 1), .scrolling(frames: 2), .scrolling(frames: 3), .scrolling(frames: 4)])
    }

    /// A page no longer than the screen: one screen, and a word that it didn't scroll.
    func testDoesNotScroll() async throws {
        let page = page
        FakeDeviceCtl.fixture { args, _ in
            if let path = FakeDeviceCtl.value(of: "--destination", in: args) { FakePage.write(page.frame(at: 0), to: path) }
            return (0, "", nil)
        }
        let store = makeStore()
        await store.longShot(phone)
        XCTAssertNotNil(store.outcome?.path)
        XCTAssertEqual(store.outcome?.warning, "Blue Phone didn't scroll, so it's one screen: is the page longer than the screen?")
        XCTAssertEqual(hub.swipes, 1)
    }

    func testNeedsAccessibility() async {
        let fake = devicectl()
        hub.touchAllowed = false
        let store = makeStore()
        await store.longShot(phone)
        XCTAssertEqual(store.outcome?.error, "To scroll Blue Phone, DeviceSquad needs the Accessibility permission: turn it on in System Settings › Privacy & Security › Accessibility, then click Long Shot again (if it's on already, quit and reopen DeviceSquad)")
        XCTAssertTrue(hub.opened.isEmpty)
        XCTAssertTrue(fake.calls("device", "capture", "screenshot").isEmpty)
        XCTAssertTrue(store.longShots.isEmpty)
    }

    func testMirrorDoesNotOpen() async {
        devicectl()
        hub.mirrorWindow = nil
        let store = makeStore()
        await store.longShot(phone)
        XCTAssertEqual(store.outcome?.error, "Device Hub's mirror of Blue Phone didn't open")
        XCTAssertEqual(hub.swipes, 0)
        XCTAssertTrue(store.longShots.isEmpty)
    }

    func testScreenshotFails() async {
        FakeDeviceCtl.fixture { _, _ in (1, "ERROR: Operation timed out", nil) }
        let store = makeStore()
        await store.longShot(phone)
        XCTAssertEqual(store.outcome?.error, "Blue Phone's long screenshot: it's not answering: wake it, same Wi-Fi, or a cable")
        XCTAssertNil(store.outcome?.path)
        XCTAssertTrue(store.longShots.isEmpty)
    }

    func testNotes() {
        XCTAssertNil(Store.longShotNote(frames: 3, gaps: 0, name: "Pad"))
        XCTAssertEqual(Store.longShotNote(frames: 3, gaps: 1, name: "Pad"),
                       "Saved with a gap: part of the page changed as it scrolled")
        XCTAssertEqual(Store.longShotNote(frames: 4, gaps: 2, name: "Pad"),
                       "Saved with 2 gaps: part of the page changed as it scrolled")
    }

    /// Like Mirror, it works locked or not, on a device that's here.
    func testButton() async {
        devicectl()
        let store = makeStore()
        await store.refresh()
        let devices = store.devices
        let blue = DeviceRowState(store: store, device: devices.first { $0.id == phone.id }!)
        XCTAssertTrue(blue.longShot.enabled)  // locked
        let pad = DeviceRowState(store: store, device: devices.first { $0.name == "iPad" }!)
        XCTAssertTrue(pad.longShot.enabled)  // not known to be locked
        XCTAssertTrue(blue.longShot.help.hasPrefix("Take a screenshot of the whole page on Blue Phone's screen"))
        let away = DeviceRowState(store: store, device: devices.first { !$0.here }!)
        XCTAssertFalse(away.longShot.enabled)
    }
}
