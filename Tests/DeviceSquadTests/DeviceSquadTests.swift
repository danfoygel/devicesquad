import XCTest
@testable import DeviceSquad

final class DeviceSquadTests: XCTestCase {
    private func devices() throws -> [Device] { Fixtures.devices() }

    func testListsPairedPhonesAndIPadsOnly() throws {
        let found = try devices()
        XCTAssertEqual(found.map(\.name), ["Blue Phone", "iPad", "Sam’s phone"])   // by name
        let (phone, pad, away) = (found[0], found[1], found[2])
        XCTAssertEqual([phone.here, phone.cable], [true, false])
        XCTAssertEqual([pad.here, pad.cable], [true, true])
        XCTAssertEqual([away.here, away.cable], [false, false])
        XCTAssertEqual(phone.id, "AAAA-1")
        XCTAssertEqual(phone.udid, "00008150-A")
        XCTAssertEqual(phone.model, "iPhone 17")
        XCTAssertEqual(phone.lastConnection?.timeIntervalSince1970, 1796157720)
        XCTAssertEqual(away.lastConnection?.timeIntervalSince1970, 1796137080)   // without fractional seconds
        XCTAssertNil(pad.lastConnection)
    }

    /// An Apple Watch is listed with the phones, as a watch; one devicectl gives no name is called "Apple Watch".
    func testListsWatches() throws {
        let found = DeviceCtl.parseList(Fixtures.watchJSON)
        XCTAssertEqual(found.map(\.name), ["Blue Phone", "iPad", "Lee’s Apple Watch", "Sam’s phone"])
        let watch = found[2]
        XCTAssertEqual(watch.kind, "appleWatch")
        XCTAssertTrue(watch.watch)
        XCTAssertEqual(watch.model, "Apple Watch Series 8")
        XCTAssertEqual([watch.here, watch.cable], [true, false])
        XCTAssertEqual(found.filter(\.watch).map(\.id), [watch.id])
        XCTAssertEqual(watch.osVersion, "26.6")
        XCTAssertFalse(watch.mirrors)   // Device Hub mirrors a watch from watchOS 27
        XCTAssertTrue(Fixtures.watch(os: "27.0").mirrors)
        XCTAssertTrue(Fixtures.watch(os: "28").mirrors)
        XCTAssertTrue(found[0].mirrors)   // a phone, whatever it says
        XCTAssertEqual(found[0].kind, "iPhone")
        XCTAssertEqual(found[1].kind, "iPad")

        let nameless = DeviceCtl.parseList(Fixtures.json("""
        {"result": {"devices": [{"identifier": "W-1",
          "hardwareProperties": {"udid": "W1", "reality": "physical", "deviceType": "appleWatch"}}]}}
        """))
        XCTAssertEqual(nameless.map(\.name), ["Apple Watch"])

        // A device saved before its kind was kept: no kind, so not a watch.
        let old = try JSONDecoder().decode(Device.self, from: Data("""
        {"id": "A", "udid": "U", "name": "Old", "here": false, "cable": false}
        """.utf8))
        XCTAssertNil(old.kind)
        XCTAssertNil(old.osVersion)
        XCTAssertFalse(old.watch)
        XCTAssertTrue(old.mirrors)
        let again = try JSONDecoder().decode(Device.self, from: JSONEncoder().encode(watch))
        XCTAssertEqual(again, watch)
    }

    func testListingEdgeCases() {
        let found = DeviceCtl.parseList(Fixtures.json("""
        {"result": {"devices": [
          {"identifier": "E-1", "hardwareProperties": {"udid": "U1", "reality": "physical", "deviceType": "iPad"},
           "connectionProperties": {}},
          {"hardwareProperties": {"udid": "U2", "reality": "physical", "deviceType": "iPhone"}},
          {"identifier": "E-3", "hardwareProperties": {"reality": "physical", "deviceType": "iPhone"}},
          {"identifier": "E-4", "deviceProperties": {"name": "No hardware"}}
        ]}}
        """))
        // No name: called by its kind. No identifier or no udid: left out, as devicectl's commands couldn't reach it.
        XCTAssertEqual(found.map(\.id), ["E-1"])
        XCTAssertEqual(found.first?.name, "iPad")
        XCTAssertEqual([found.first?.here, found.first?.cable], [false, false])
        XCTAssertNil(found.first?.model)
        XCTAssertEqual(DeviceCtl.parseList([:]), [])
        XCTAssertEqual(DeviceCtl.parseList(["result": ["devices": "no"]]), [])
        XCTAssertNil(DeviceCtl.date("yesterday"))
        XCTAssertNil(DeviceCtl.date(nil))
    }

    /// A device that no longer trusts this Mac is listed (it isn't here: Xcode can't reach it), however little devicectl
    /// says about it; a Simulator still isn't. A device whose tunnel is coming up is here.
    func testUntrustedAndConnecting() throws {
        let found = DeviceCtl.parseList(Fixtures.json("""
        {"result": {"devices": [
          {"identifier": "U-1", "deviceProperties": {"name": "Big Green Phone"},
           "hardwareProperties": {"udid": "U1", "deviceType": "iPhone"},
           "connectionProperties": {"pairingState": "unpaired", "transportType": "wired", "tunnelState": "disconnected"}},
          {"identifier": "U-2", "deviceProperties": {"name": "Odd Simulator"},
           "hardwareProperties": {"udid": "U2", "reality": "simulated", "deviceType": "iPhone"},
           "connectionProperties": {"pairingState": "unpaired"}},
          {"identifier": "U-3", "deviceProperties": {"name": "No reality"},
           "hardwareProperties": {"udid": "U3", "deviceType": "iPhone"},
           "connectionProperties": {"pairingState": "paired", "tunnelState": "connected"}},
          {"identifier": "C-4", "deviceProperties": {"name": "Coming up"},
           "hardwareProperties": {"udid": "C4", "reality": "physical", "deviceType": "iPhone"},
           "connectionProperties": {"pairingState": "paired", "tunnelState": "connecting", "transportType": "localNetwork"}}
        ]}}
        """))
        XCTAssertEqual(found.map(\.id), ["U-1", "C-4"])
        let (untrusted, connecting) = (found[0], found[1])
        XCTAssertFalse(untrusted.trusted)
        XCTAssertFalse(untrusted.here)
        XCTAssertTrue(untrusted.cable)
        XCTAssertNil(untrusted.model)
        XCTAssertTrue(connecting.trusted)
        XCTAssertTrue(connecting.here)
    }

    /// A device saved before `trusted` was is read back as trusted; one saved since keeps what it was.
    func testSavedDevicesWithoutTrust() throws {
        let old = Data(#"[{"id": "A", "udid": "U", "name": "Phone", "here": true, "cable": false}]"#.utf8)
        let read = try JSONDecoder().decode([Device].self, from: old)
        XCTAssertEqual(read, [Device(id: "A", udid: "U", name: "Phone", model: nil, here: true, cable: false,
                                     lastConnection: nil)])
        XCTAssertTrue(read[0].trusted)
        let untrusted = Device(id: "B", udid: "V", name: "Pad", model: "iPad", here: false, cable: true,
                               lastConnection: Date(timeIntervalSince1970: 0), trusted: false)
        XCTAssertEqual(try JSONDecoder().decode(Device.self, from: JSONEncoder().encode(untrusted)), untrusted)
    }

    func testFailureReasons() {
        XCTAssertEqual(DeviceError(code: 1, output: "ERROR: The device is locked (10003)").reason, "it's locked: unlock it")
        XCTAssertEqual(DeviceError(code: 1, output: "error: Operation timed out").reason,
                       "it's not answering: wake it, same Wi-Fi, or a cable")
        XCTAssertEqual(DeviceError(code: 72, output: "xcrun: error: unable to find utility \"devicectl\"").reason,
                       "devicectl isn't available: install Xcode")
        XCTAssertEqual(DeviceError(code: 1, output: "something\nERROR: Bad thing happened\nmore").reason,
                       "ERROR: Bad thing happened")
        XCTAssertEqual(DeviceError(code: -1, output: "The file doesn't exist.").reason, "devicectl isn't available: install Xcode")
        XCTAssertEqual(DeviceError(code: 1, output: "Connection reset by peer").reason, "the connection dropped: try again")
        XCTAssertEqual(DeviceError(code: 1, output: "NWError 57").reason, "the connection dropped: try again")
        XCTAssertEqual(DeviceError(code: 1, output: "ERROR: Device not found (4016)").reason,
                       "it's not answering: wake it, same Wi-Fi, or a cable")
        // Nothing it recognises: the line that says what failed, else the last line, else the exit status.
        XCTAssertEqual(DeviceError(code: 1, output: "first\n  last  \n").reason, "last")
        XCTAssertEqual(DeviceError(code: 9, output: "").reason, "exit 9")
        let long = "ERROR: " + String(repeating: "x", count: 200)
        XCTAssertEqual(DeviceError(code: 1, output: long).reason, String(long.prefix(120)))
    }

    func testSeenText() {
        let now = Date()
        XCTAssertEqual(Format.seen(now, here: true, now: now), "Now")
        XCTAssertEqual(Format.seen(now.addingTimeInterval(-20), here: false, now: now), "Just now")
        XCTAssertEqual(Format.seen(now.addingTimeInterval(-(12 * 60 + 5)), here: false, now: now), "12m ago")
        XCTAssertEqual(Format.seen(now.addingTimeInterval(-(3 * 3600 + 60)), here: false, now: now), "3h ago")
        let old = now.addingTimeInterval(-10 * 86400)
        XCTAssertEqual(Format.seen(old, here: false, now: now), Format.day.string(from: old))
        XCTAssertEqual(Format.seen(now.addingTimeInterval(60), here: false, now: now), "Just now")   // clocks disagree
    }

    /// More than 12 hours ago: today's or yesterday's time, by `now`'s day, whatever the clock says.
    func testSeenTodayAndYesterday() throws {
        func at(_ day: Int, _ hour: Int) throws -> Date {
            try XCTUnwrap(DateComponents(calendar: .current, year: 2025, month: 3, day: day, hour: hour).date)
        }
        let late = try at(20, 23), morning = try at(20, 9)
        XCTAssertEqual(Format.seen(morning, here: false, now: late), "Today " + Format.time.string(from: morning))
        let evening = try at(19, 20)
        XCTAssertEqual(Format.seen(evening, here: false, now: try at(20, 10)), "Yesterday " + Format.time.string(from: evening))
        let before = try at(18, 20)
        XCTAssertEqual(Format.seen(before, here: false, now: try at(20, 10)), Format.day.string(from: before))
    }

    func testUpdatedAndRecordingClocks() {
        let now = Date()
        XCTAssertEqual(Format.ago(nil, now: now), "never")
        XCTAssertEqual(Format.ago(now.addingTimeInterval(-59), now: now), "just now")
        XCTAssertEqual(Format.ago(now.addingTimeInterval(-5 * 60 - 3), now: now), "5m ago")

        XCTAssertEqual(Format.clock(0), "0:00")
        XCTAssertEqual(Format.clock(7.9), "0:07")
        XCTAssertEqual(Format.clock(12 * 60 + 30), "12:30")
        XCTAssertEqual(Format.clock(-3), "0:00")
    }

    func testScreenshotAndRecordingNames() throws {
        let date = try XCTUnwrap(DateComponents(calendar: .current, year: 2026, month: 12, day: 1, hour: 13, minute: 4,
                                                second: 5).date)
        XCTAssertEqual(Store.captureName(for: "Sam’s phone", at: date, ext: "png"), "Sam’s phone 2026-12-01 at 13.04.05.png")
        XCTAssertEqual(Store.captureName(for: "Sam’s phone", at: date, ext: "mp4"), "Sam’s phone 2026-12-01 at 13.04.05.mp4")
        XCTAssertEqual(Store.captureName(for: "a/b:c", at: date, ext: "png"), "a-b-c 2026-12-01 at 13.04.05.png")
        XCTAssertEqual(Store.mirrorURL(for: try devices()[0])?.absoluteString, "devices://device/open?id=AAAA-1")
    }

    /// `devicectl device pasteboard transfer from --json-output` (from Big Green Phone), and what Copy and Paste say.
    func testClipboardTransfers() throws {
        let transfer = """
        {"info": {"outcome": "success"}, "result": {"destination": "host", "itemCount": 1, "source": "device",
         "sourceInfo": {"changeCount": 21, "pasteboardName": "general"}, "types": ["public.png"]}}
        """
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(transfer.utf8)) as? [String: Any])
        XCTAssertEqual(DeviceCtl.parseClip(json), Clip(items: 1, types: ["public.png"]))
        XCTAssertEqual(DeviceCtl.parseClip([:]), Clip(items: 0, types: []))

        XCTAssertEqual(Clip(items: 1, types: ["public.png"]).what, "an image")
        XCTAssertEqual(Clip(items: 1, types: ["public.utf8-plain-text", "public.rtf"]).what, "text")
        XCTAssertEqual(Clip(items: 1, types: ["public.url", "public.utf8-plain-text"]).what, "a link")
        XCTAssertEqual(Clip(items: 1, types: ["com.adobe.pdf"]).what, "1 item")
        XCTAssertEqual(Clip(items: 3, types: ["public.png"]).what, "3 items")
        XCTAssertEqual(Clip(items: 0, types: []).what, "nothing")
        XCTAssertEqual(Clip(items: 1, types: ["public.html"]).what, "text")
        XCTAssertEqual(Clip(items: 1, types: ["public.heic"]).what, "an image")
        XCTAssertEqual(Clip(items: 1, types: []).what, "1 item")
    }

    /// What on this Mac's clipboard shows Paste: something a device can take, not files copied in Finder.
    func testWhatCanBePasted() {
        XCTAssertTrue(Store.pasteable([["public.utf8-plain-text"]]))
        XCTAssertTrue(Store.pasteable([["public.rtf", "public.html", "public.utf8-plain-text"]]))
        XCTAssertTrue(Store.pasteable([["public.url", "public.utf8-plain-text"]]))
        XCTAssertTrue(Store.pasteable([["public.png"]]))
        XCTAssertTrue(Store.pasteable([["public.tiff"]]))
        XCTAssertTrue(Store.pasteable([["com.adobe.pdf"]]))
        XCTAssertTrue(Store.pasteable([["public.file-url", "public.utf8-plain-text"], ["public.utf8-plain-text"]]))
        XCTAssertFalse(Store.pasteable([]))
        XCTAssertFalse(Store.pasteable([[]]))
        XCTAssertFalse(Store.pasteable([["public.file-url", "public.utf8-plain-text", "public.tiff"]]))
        XCTAssertFalse(Store.pasteable([["com.example.private-type"]]))
    }

    /// What Paste's tooltip says it would send.
    func testClipboardPreviews() throws {
        let text = [["public.utf8-plain-text"]]
        XCTAssertEqual(Store.preview(text, text: "hello there"), "“hello there”")
        XCTAssertEqual(Store.preview(text, text: "  first line\n\n  second\tline \n"), "“first line second line” (2 lines)")
        let long = try XCTUnwrap(Store.preview(text, text: String(repeating: "a", count: 200)))
        XCTAssertEqual(long, "“" + String(repeating: "a", count: 119) + "…”")
        XCTAssertEqual(Store.preview([["public.html", "public.utf8-plain-text"]], text: "Bold words"), "“Bold words”")
        XCTAssertEqual(Store.preview([["public.url", "public.utf8-plain-text"]], text: nil), "a link")
        XCTAssertEqual(Store.preview([["com.adobe.pdf"]], text: nil), "a PDF")
        XCTAssertEqual(Store.preview([["public.png"]], text: nil), "an image (PNG)")
        XCTAssertEqual(Store.preview(text + text + text, text: "one"), "3 items, the first: “one”")
        // Files copied in Finder go nowhere: no preview, as Paste is greyed out.
        XCTAssertNil(Store.preview([["public.file-url", "public.utf8-plain-text"]], text: "notes.txt"))
        XCTAssertNil(Store.preview([], text: nil))

        // An image's size, from its header.
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 30, pixelsHigh: 20, bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        XCTAssertEqual(Store.preview([["public.png"]], text: nil, imageData: { _ in png }), "an image (PNG, 30 × 20)")

        // And Open URL's, what the link opens.
        XCTAssertEqual(Store.linkKind(URL(string: "https://apple.com")!), "a web page, in its browser")
        XCTAssertEqual(Store.linkKind(URL(string: "mailto:sam@example.com")!), "a new email, in Mail")
        XCTAssertEqual(Store.linkKind(URL(string: "myapp://settings")!), "a myapp: link, in the app that opens those")
        XCTAssertEqual(Store.longLink(URL(string: "https://www.apple.com/iphone/")!), "https://www.apple.com/iphone/")
        XCTAssertEqual(Store.longLink(URL(string: "https://a.com/" + String(repeating: "a", count: 400))!).count, 300)
    }

    /// The link Open URL finds on the clipboard, and how the menu line shows it.
    func testLinksFromTheClipboard() {
        func link(_ text: String) -> String? { Store.link(from: text)?.absoluteString }
        XCTAssertEqual(link("https://www.apple.com/iphone/"), "https://www.apple.com/iphone/")
        XCTAssertEqual(link("  myapp://settings?tab=2\n"), "myapp://settings?tab=2")
        XCTAssertEqual(link("apple.com/iphone"), "https://apple.com/iphone")
        XCTAssertEqual(link("mailto:sam@example.com"), "mailto:sam@example.com")
        XCTAssertNil(link("hello world"))
        XCTAssertNil(link("hello"))
        XCTAssertNil(link("file:///Users/sam/notes.txt"))
        XCTAssertNil(link("v1.2"))
        XCTAssertNil(link("12:30"))
        XCTAssertNil(Store.link(from: nil))
        XCTAssertNil(link(""))
        XCTAssertNil(link("https://apple.com\nhttps://example.com"))   // several lines
        XCTAssertEqual(link("tel:+15551234567"), "tel:+15551234567")
        XCTAssertEqual(link("HTTPS://Apple.com/x"), "HTTPS://Apple.com/x")
        XCTAssertEqual(link("sub.example.co.uk/a?b=1"), "https://sub.example.co.uk/a?b=1")
        // Not taken as links: a dev server without its scheme, an IP address, a file name, a dot first.
        XCTAssertNil(link("localhost:3000"))
        XCTAssertNil(link("192.168.1.10:8080/x"))
        XCTAssertNil(link("192.168.1.10"))
        XCTAssertNil(link("notes.txt2"))
        XCTAssertNil(link(".apple.com"))
        XCTAssertEqual(link("http://localhost:3000/a"), "http://localhost:3000/a")

        // On the clipboard: its URL, else its text; nothing for files copied in Finder, whose text is their names.
        let web = [["public.url", "public.utf8-plain-text"]]
        XCTAssertEqual(Store.link(web, url: "https://apple.com/", text: "Apple")?.absoluteString, "https://apple.com/")
        XCTAssertEqual(Store.link([["public.utf8-plain-text"]], url: nil, text: "apple.com")?.absoluteString,
                       "https://apple.com")
        XCTAssertNil(Store.link([["public.utf8-plain-text"]], url: nil, text: "hello there"))
        XCTAssertNil(Store.link([["public.file-url", "public.utf8-plain-text"]], url: nil, text: "notes.txt"))
        XCTAssertNil(Store.link([], url: nil, text: nil))

        XCTAssertEqual(Store.shortLink(URL(string: "https://www.apple.com/")!), "apple.com")
        XCTAssertEqual(Store.shortLink(URL(string: "myapp://settings")!), "myapp://settings")
        XCTAssertEqual(Store.shortLink(URL(string: "http://www.example.com/a/")!), "example.com/a")
        let long = Store.shortLink(URL(string: "https://example.com/" + String(repeating: "a", count: 60))!)
        XCTAssertEqual(long.count, 50)
        XCTAssertEqual(long, "example.com/" + String(repeating: "a", count: 37) + "…")
        XCTAssertEqual(DeviceError(code: 1, output: "ERROR: Unable to determine the default application for the specified URL. (com.apple.dt.CoreDeviceError error 10007 (0x2717))").reason,
                       "no app on it opens that kind of link")
    }

    @MainActor
    func testNicknamesHidingAndLastSeenAreKept() throws {
        let suite = "devicesquad-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let (phone, _, away) = try { let d = try devices(); return (d[0], d[1], d[2]) }()

        let store = Store(defaults: defaults)
        store.rename(phone, to: "  Lee ")
        store.rename(away, to: "Sam’s phone")   // its own name: no nickname
        store.setHidden(away, true)
        XCTAssertEqual(store.title(phone), "Lee")
        XCTAssertNil(store.nicknames[away.id])
        XCTAssertEqual(store.hidden, [away.id])

        let again = Store(defaults: defaults)       // what the next launch reads
        XCTAssertEqual(again.title(phone), "Lee")
        XCTAssertEqual(again.hidden, [away.id])
        again.rename(phone, to: "")
        XCTAssertEqual(again.title(phone), "Blue Phone")

        // Away, and not listed this time: the later of CoreDevice's last connection and none of our own sightings.
        XCTAssertEqual(again.seen(away), away.lastConnection)
    }
}
