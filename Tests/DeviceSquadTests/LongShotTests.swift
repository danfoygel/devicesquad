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
    /// A scroll bar at the screen's right edge, over the page's margin: 40 rows, lower the further it's scrolled.
    var scrollBar = false
    /// Rows of the screen with something pinned over the page (a sticky ad): the same in every frame.
    var pinned: Range<Int>?

    /// margin: the blank columns at the right, where the scroll bar shows (12 is more than the 5% the rows leave
    /// out; a page whose pictures come nearer the edge has less).
    init(height: Int, seed: Int = 1, margin: Int = 12) {
        self.height = height
        var pixels = [UInt8](repeating: 255, count: Self.width * height * 4)
        for y in 0..<height {
            let band = y / 4
            guard band % 11 != 10 else { continue }  // a blank band now and then, like the space between paragraphs
            for x in 0..<(Self.width - margin) {  // a blank margin on the right, as pages have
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
                if y < Self.header || y >= Self.screen - Self.footer || pinned?.contains(y) == true {
                    let (r, g, b) = Self.chrome(y, x)
                    out[o] = r; out[o + 1] = g; out[o + 2] = b
                } else {
                    let i = (pageRow * Self.width + x) * 4
                    let over = overlays.contains { $0.contains(y) }
                    let bar = 260 + offset / 20
                    if scrollBar, (bar..<(bar + 40)).contains(y), (Self.width - 6)..<(Self.width - 2) ~= x {
                        out[o] = 120; out[o + 1] = 120; out[o + 2] = 120
                    } else {
                        for c in 0..<3 { out[o + c] = over ? pixels[i + c] / 3 : pixels[i + c] }
                    }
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
        page.overlays = [60..<100, 424..<450]
        let (image, plan) = stitched(page, offsets: [0, 140, 280, 410])
        XCTAssertEqual(plan.gaps, 0)
        assertSame(image, page.expected(last: 410))
    }

    /// A scroll bar in every frame, a little lower in each: it's taken out, each row's right edge coming from a frame
    /// where it's clear.
    func testScrollBar() {
        var page = FakePage(height: 800)
        page.scrollBar = true
        let offsets = [0, 150, 300, 410]
        let frames = offsets.map(page.frame(at:))
        let rows = frames.map { Stitch.rows(of: $0)! }
        let plan = Stitch.plan(rows)
        XCTAssertEqual(plan.gaps, 0)
        assertSame(Stitch.render(plan, frames: frames, rows: rows), page.expected(last: 410))
        // Without the frames' rows, it's left in.
        XCTAssertNotEqual(Stitch.render(plan, frames: frames)?.pixels, page.expected(last: 410).pixels)
    }

    /// The same, beside pictures that reach into the right 5% (16-point margins are 4% of an iPhone's width): the
    /// right edge of a row with the scroll bar on it isn't taken as the plainer one because the bar is nearer the
    /// picture's colour than the blank margin is.
    func testScrollBarBesidePictures() {
        var page = FakePage(height: 800, margin: 6)
        page.scrollBar = true
        let frames = [0, 150, 300, 410].map(page.frame(at:))
        let rows = frames.map { Stitch.rows(of: $0)! }
        assertSame(Stitch.render(Stitch.plan(rows), frames: frames, rows: rows), page.expected(last: 410))
    }

    /// Something pinned over the page above a translucent bar (a sticky ad over Safari's toolbar, or over a floating
    /// tab bar): it stays put, but the bar below it shows the page through it, so it isn't among the rows that stay
    /// put at the bottom. A long swipe still lines up: rows that are the same in the same place in both frames didn't
    /// move with the page, so they don't count against it.
    func testPinnedAboveATranslucentBar() {
        var page = FakePage(height: 1600)
        page.overlays = [440..<450]
        page.pinned = 380..<440
        let (a, b) = (Stitch.rows(of: page.frame(at: 0))!, Stitch.rows(of: page.frame(at: 170))!)
        XCTAssertEqual(Stitch.fixed([a, b]).bottom, 450)
        XCTAssertTrue(Stitch.linesUp(a, b))
        XCTAssertEqual(Stitch.shift(from: a, to: b, top: 60, bottom: 450), 170)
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

    /// A frame that doesn't line up with the one before (part of the page changed) is joined where the others lined
    /// up, not whole: the picture is as tall as the page, nothing repeated. (The frame after it, compared with the
    /// changed one, doesn't line up either: two gaps.)
    func testUnmatchedJoinedAtTheUsualShift() throws {
        let page = FakePage(height: 1100)
        var changed = page
        changed.overlays = [120..<300]
        let frames = [0, 150, 300, 450, 600].map { $0 == 450 ? changed.frame(at: $0) : page.frame(at: $0) }
        let plan = Stitch.plan(frames.map { Stitch.rows(of: $0)! })
        XCTAssertEqual(plan.gaps, 2)
        XCTAssertEqual(plan.pieces.map(\.frame), [0, 1, 2, 3, 4])
        XCTAssertEqual(plan.height, page.expected(last: 600).height)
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
        WiFi.browser = WiFi.browse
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
            FakePage.write(page.frame(at: min(hub.scrolled, page.height - FakePage.shown)), to: path)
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
        let name = URL(fileURLWithPath: path).lastPathComponent
        XCTAssertTrue(name.hasPrefix("QA iPhone 2"))
        XCTAssertTrue(name.hasSuffix("-tall.png"))
        let image = try XCTUnwrap(Stitch.image(at: path))
        XCTAssertEqual(image.pixels, page.expected(last: 410).pixels)
        // And beside it, the same cut into screen-sized pages, side by side.
        XCTAssertEqual(store.outcome?.others, [path.replacingOccurrences(of: "-tall.png", with: "-wide.png")])
        let wide = try XCTUnwrap(store.outcome?.others.first.flatMap(Stitch.image(at:)))
        XCTAssertEqual(wide.height, FakePage.screen)
        XCTAssertEqual(wide.width, FakePage.width * 2)  // 890 rows: two screens of 480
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
        var dot: [Bool] = []
        hub.swiped = { _ in
            let (state, capturing) = await MainActor.run { (store.longShots[self.phone.id], store.capturing) }
            seen.append(state)
            dot.append(capturing)
        }
        XCTAssertFalse(store.capturing)
        await store.longShot(phone)
        XCTAssertEqual(seen, [.scrolling(frames: 1), .scrolling(frames: 2), .scrolling(frames: 3), .scrolling(frames: 4)])
        XCTAssertEqual(dot, [true, true, true, true])  // the menubar icon's red dot, all the while
        XCTAssertFalse(store.capturing)
    }

    /// devicectl's screenshots as `devicectl()` takes them, but the `n`th (from 0) has `cover` over it.
    @discardableResult
    private func devicectl(covering n: Int, with cover: Range<Int>) -> FakeDeviceCtl {
        let (hub, page) = (hub!, page)
        var covered = page
        covered.overlays = [cover]
        return FakeDeviceCtl.fixture { args, asked in
            guard args.starts(with: ["device", "capture", "screenshot"]),
                  let path = FakeDeviceCtl.value(of: "--destination", in: args) else { return (0, "", nil) }
            let shot = Int(URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent) ?? -1
            let offset = min(hub.scrolled, page.height - FakePage.shown)
            FakePage.write((shot == n ? covered : page).frame(at: offset), to: path)
            return (0, "", nil)
        }
    }

    /// A notification over the top of a screenshot, above the rows that line screenshots up: that part of each
    /// screenshot isn't used, so it's not in the picture, and nothing is taken again. (One that reaches further down
    /// gets the screenshot taken again, below.)
    func testNotificationAtTheTop() async throws {
        let fake = devicectl(covering: 2, with: 62..<100)
        let store = makeStore()
        await store.longShot(phone)
        XCTAssertEqual(try XCTUnwrap(store.outcome?.path.flatMap(Stitch.image(at:))).pixels,
                       page.expected(last: 410).pixels)
        XCTAssertEqual(fake.calls("device", "capture", "screenshot").count, 5)
        XCTAssertNil(store.outcome?.warning)
    }

    /// Something over the middle of a screenshot, where it would be in the picture: that screenshot doesn't line up
    /// with the one before, so it's taken again a moment later.
    func testCoveredScreenshotRetaken() async throws {
        let fake = devicectl(covering: 2, with: 120..<300)
        let store = makeStore()
        await store.longShot(phone)
        XCTAssertEqual(try XCTUnwrap(store.outcome?.path.flatMap(Stitch.image(at:))).pixels,
                       page.expected(last: 410).pixels)
        XCTAssertEqual(fake.calls("device", "capture", "screenshot").count, 6)  // one more
        XCTAssertEqual(hub.swipes, 4)  // no going back
        XCTAssertNil(store.outcome?.warning)
    }

    /// A swipe that went too far for the screenshots to overlap: taken again, then joined anyway, and the menu says
    /// there's a gap. It doesn't go back up to look again.
    func testTooFarIsAGap() async throws {
        let page = FakePage(height: 1600)
        hub.jumps = [2: 600]
        FakeDeviceCtl.fixture { [hub] args, _ in
            if let path = FakeDeviceCtl.value(of: "--destination", in: args) {
                FakePage.write(page.frame(at: min(hub!.scrolled, page.height - FakePage.shown)), to: path)
            }
            return (0, "", nil)
        }
        let store = makeStore()
        await store.longShot(phone)
        XCTAssertNotNil(store.outcome?.path)
        XCTAssertEqual(store.outcome?.warning, "Saved with a gap: part of the page changed as it scrolled")
        XCTAssertFalse(hub.swipedBack)
    }

    /// devicectl's screenshots of a page of this height, scrolled as the fake mirror says.
    private func devicectl(page: FakePage) {
        let hub = hub!
        FakeDeviceCtl.fixture { args, _ in
            if let path = FakeDeviceCtl.value(of: "--destination", in: args) {
                FakePage.write(page.frame(at: min(hub.scrolled, page.height - FakePage.shown)), to: path)
            }
            return (0, "", nil)
        }
    }

    /// The page goes back to the top partway (it reloads, as some do every few minutes): nothing from then on is
    /// kept until it's scrolled back to where it was, so the picture is the page once, top to bottom.
    func testPageGoesBackToTheTop() async throws {
        let page = FakePage(height: 1100)
        hub.reloadAfter = 3  // at 0, 150 and 300, then back to 0
        devicectl(page: page)
        let store = makeStore()
        await store.longShot(phone)
        XCTAssertNil(store.outcome?.warning)
        XCTAssertEqual(try XCTUnwrap(store.outcome?.path.flatMap(Stitch.image(at:))).pixels,
                       page.expected(last: page.height - FakePage.shown).pixels)
    }

    /// Back at the top, it never gets back down to where it was: it saves what it had, and says why it stopped.
    func testPageGoesBackAndStaysUp() async throws {
        let page = FakePage(height: 1100)
        hub.reloadAfter = 3
        hub.farthestAfterReload = 200
        devicectl(page: page)
        let store = makeStore()
        await store.longShot(phone)
        XCTAssertEqual(store.outcome?.warning,
                       "It stopped before the end of the page: the page went back to the top and didn't come back to where it was")
        XCTAssertEqual(try XCTUnwrap(store.outcome?.path.flatMap(Stitch.image(at:))).pixels, page.expected(last: 300).pixels)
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

/// Cutting a tall picture into screen-sized pages side by side.
final class RepageTests: XCTestCase {
    /// Rows with something on them, with blank gaps of `gap` rows starting at each of `gaps`.
    private func blank(height: Int, gaps: [Int], gap: Int = 30) -> [Bool] {
        (0..<height).map { y in gaps.contains { (($0)..<($0 + gap)).contains(y) } }
    }

    private func pages(_ cuts: [Int]) -> [Int] { zip(cuts, cuts.dropFirst()).map { $1 - $0 } }

    /// Each page as full as a gap allows, cut as low in the gap as keeps it clear of what's below; what's left on the
    /// last page.
    func testCutsInGaps() {
        let rows = blank(height: 1000, gaps: [90, 270, 400, 560, 700, 850])
        XCTAssertEqual(Repage.cuts(blank: rows, screen: 300), [0, 288, 578, 868, 1000])
    }

    /// Nowhere blank: full screens, cut wherever.
    func testNoGaps() {
        XCTAssertEqual(Repage.cuts(blank: Array(repeating: false, count: 1000), screen: 300), [0, 300, 600, 900, 1000])
    }

    /// Something taller than the gaps allow around it (a photo): the page ends before it rather than cutting it.
    func testKeepsAPhotoWhole() {
        // Gaps every 100 rows, except none from 200 to 420: a photo too tall for the page it starts on.
        let rows = blank(height: 900, gaps: [80, 180, 420, 520, 620, 720, 820], gap: 20)
        let cuts = Repage.cuts(blank: rows, screen: 300)
        XCTAssertEqual(cuts.first, 0)
        XCTAssertEqual(cuts.last, 900)
        XCTAssertTrue(cuts.contains { (180..<200).contains($0) }, "\(cuts)")  // before the photo
        XCTAssertFalse(cuts.contains { (200...420).contains($0) }, "\(cuts)")  // not through it
        for cut in cuts.dropFirst().dropLast() { XCTAssertTrue(rows[cut - 1] && rows[cut], "cut at \(cut) isn't in a gap") }
        XCTAssertTrue(pages(cuts).allSatisfy { $0 <= 300 })
    }

    func testShortPicture() {
        XCTAssertEqual(Repage.cuts(blank: Array(repeating: true, count: 250), screen: 300), [0, 250])
    }

    func testBlankRows() {
        var pixels = [UInt8](repeating: 200, count: 100 * 4 * 4)
        pixels[(1 * 100 + 50) * 4] = 0  // row 1: one dark pixel in the middle
        pixels[(2 * 100 + 98) * 4] = 0  // row 2: one in the right 5%, where a scroll bar shows
        pixels[(3 * 100 + 50) * 4] = 205  // row 3: barely different
        let image = FakePage.image(pixels, width: 100, height: 4)
        XCTAssertEqual(Repage.blankRows(image), [true, false, true, true])
    }

    /// Pages side by side at the screen's height, each filled out with the colour of its last row.
    func testRender() throws {
        let width = 4, height = 10
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height { for x in 0..<width { pixels[(y * width + x) * 4] = UInt8(y * 10) } }
        let image = FakePage.image(pixels, width: width, height: height)
        let wide = try XCTUnwrap(Repage.render(image, cuts: [0, 6, 10], screen: 6))
        XCTAssertEqual(wide.width, 8)
        XCTAssertEqual(wide.height, 6)
        let out = wide.pixels
        func red(_ x: Int, _ y: Int) -> UInt8 { out[(y * 8 + x) * 4] }
        XCTAssertEqual((0..<6).map { red(0, $0) }, [0, 10, 20, 30, 40, 50])
        XCTAssertEqual((0..<6).map { red(5, $0) }, [60, 70, 80, 90, 90, 90])  // rows 6 to 9, then row 9's colour
    }

    /// The made-up page from the stitching tests, laid out wide: each page is its rows of the tall picture, and the
    /// pages take every row, in order.
    func testWideKeepsEverything() throws {
        let tall = FakePage(height: 800).expected(last: 410)
        let cuts = Repage.cuts(blank: try XCTUnwrap(Repage.blankRows(tall)), screen: FakePage.screen)
        XCTAssertEqual(cuts.first, 0)
        XCTAssertEqual(cuts.last, tall.height)
        let wide = try XCTUnwrap(Repage.wide(tall, screen: FakePage.screen))
        XCTAssertEqual(wide.height, FakePage.screen)
        XCTAssertEqual(wide.width, FakePage.width * (cuts.count - 1))
        let (a, b) = (tall.pixels, wide.pixels)
        let rowBytes = FakePage.width * 4
        for (page, (start, end)) in zip(cuts, cuts.dropFirst()).enumerated() {
            for y in start..<end {
                let from = ((y - start) * wide.width + page * FakePage.width) * 4
                XCTAssertEqual(b[from..<(from + rowBytes)], a[(y * rowBytes)..<((y + 1) * rowBytes)], "row \(y)")
            }
        }
    }

    func testSavedText() {
        XCTAssertEqual(Store.savedText(["/d/QA iPhone 2026-12-01 at 13.04.05.png"]), "Saved QA iPhone 2026-12-01 at 13.04.05.png")
        XCTAssertEqual(Store.savedText(["/d/QA iPhone 2026-12-01 at 13.04.05-tall.png", "/d/QA iPhone 2026-12-01 at 13.04.05-wide.png"]),
                       "Saved QA iPhone 2026-12-01 at 13.04.05-tall.png and -wide.png")
        let parts = Store.savedParts(["/d/A-tall.png", "/d/A-wide.png"])
        XCTAssertEqual(parts.map(\.text), ["Saved ", "A-tall.png", " and ", "-wide.png"])
        XCTAssertEqual(parts.map(\.path), [nil, "/d/A-tall.png", nil, "/d/A-wide.png"])
        XCTAssertEqual(Store.captureName(for: "Pad", at: Date(timeIntervalSince1970: 0), suffix: "-wide", ext: "png").hasSuffix("-wide.png"), true)
    }
}
