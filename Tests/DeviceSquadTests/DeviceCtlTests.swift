import XCTest
import os
@testable import DeviceSquad

/// What DeviceSquad asks devicectl, and what it makes of the answers, with a fake devicectl in its place.
final class DeviceCtlTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("devicesquad-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        DeviceCtl.runner = DeviceCtl.devicectl
        WiFi.browser = WiFi.browse
        try? FileManager.default.removeItem(at: folder)
    }

    func testListing() async throws {
        let fake = FakeDeviceCtl { _, _ in (0, "", Fixtures.listingJSON) }
        fake.install()
        guard case .success(let found) = await DeviceCtl.list() else { return XCTFail("expected the devices") }
        XCTAssertEqual(found.map(\.name), ["Blue Phone", "iPad", "Sam’s phone"])
        XCTAssertEqual(fake.calls, [["list", "devices"]])
    }

    /// Each device's name on the Wi-Fi comes from the one CoreDevice looks for by its name, not by its identifier.
    func testWiFiHost() {
        let devices = Fixtures.devices()
        XCTAssertEqual(devices.map(\.wifiHost), [nil, nil, "sams-phone.local"])
        XCTAssertNil(DeviceCtl.wifiHost(["BBBB-2.coredevice.local", "00008130-B.coredevice.local"], id: "BBBB-2",
                                        udid: "00008130-B"))
    }

    /// `dns-sd -Z _apple-mobdev2._tcp`'s answer: the host each announcement's SRV record names.
    func testWiFiHostsFromBrowsing() {
        let out = """
        Browsing for _apple-mobdev2._tcp.local.
        DATE: ---Fri 11 Dec 2026---
        15:30:10.762  ...STARTING...

        ; To direct clients to browse a different domain, substitute that domain in place of '@'
        lb._dns-sd._udp                                 PTR     @

        _apple-mobdev2._tcp                             PTR     62:a1:74:9c:e0:db@fe80::60a1:74ff:fe9c:e0db-supportsRP-24._apple-mobdev2._tcp
        62:a1:74:9c:e0:db@fe80::60a1:74ff:fe9c:e0db-supportsRP-24._apple-mobdev2._tcp SRV     0 0 32498 Stellas-phone.local. ; Replace with unicast FQDN of target host
        62:a1:74:9c:e0:db@fe80::60a1:74ff:fe9c:e0db-supportsRP-24._apple-mobdev2._tcp TXT     "identifier=F1A9ED41" "authTag=cYgixMU7ZMQ="
        aa:bb:cc:dd:ee:ff@fe80::1-supportsRP-24._apple-mobdev2._tcp SRV     0 0 32498 Big-Green-Phone.local. ; Replace with unicast FQDN of target host
        """
        XCTAssertEqual(WiFi.parseHosts(out), ["stellas-phone.local", "big-green-phone.local"])
        XCTAssertEqual(WiFi.parseHosts("Browsing for _apple-mobdev2._tcp.local.\n"), [])
    }

    /// A phone that has left the Wi-Fi is still in the Bonjour cache for a while: only the hosts still there count.
    func testWiFiHostsStillThere() async {
        let both: Set = ["stellas-phone.local", "big-green-phone.local"]
        let found = await WiFi.present(both, of: both) { $0 == "big-green-phone.local" }
        XCTAssertEqual(found, ["big-green-phone.local"])
        let none = await WiFi.present([], of: both) { _ in true }
        XCTAssertEqual(none, [])
    }

    /// Only the wanted hosts are pinged, however many others are announcing themselves.
    func testWiFiPingsOnlyWantedHosts() async {
        let pinged = OSAllocatedUnfairLock(initialState: [String]())
        let found = await WiFi.present(["stellas-phone.local", "someone-else.local"],
                                       of: ["stellas-phone.local", "away-phone.local"]) { host in
            pinged.withLock { $0.append(host) }
            return true
        }
        XCTAssertEqual(found, ["stellas-phone.local"])
        XCTAssertEqual(pinged.withLock { $0 }, ["stellas-phone.local"])
    }

    /// What ping says of a phone: one that answers, or one asleep that this Mac finds but that doesn't answer, is
    /// there; one that has left, or whose name no longer resolves, isn't.
    func testPingFindsPhone() {
        XCTAssertTrue(WiFi.pingFound(status: 0, output: "64 bytes from 192.168.4.103: icmp_seq=0 ttl=64 time=8.790 ms"))
        XCTAssertTrue(WiFi.pingFound(status: 2, output: "Request timeout for icmp_seq 0\nRequest timeout for icmp_seq 1"))
        XCTAssertFalse(WiFi.pingFound(status: 2, output: "ping: sendto: Host is down\nRequest timeout for icmp_seq 0"))
        XCTAssertFalse(WiFi.pingFound(status: 2, output: "ping: sendto: No route to host"))
        XCTAssertFalse(WiFi.pingFound(status: 68, output: "ping: cannot resolve stellas-phone.local: Unknown host"))
    }

    func testListingFails() async {
        FakeDeviceCtl { _, _ in (72, "xcrun: error: unable to find utility \"devicectl\"", nil) }.install()
        let missing = await DeviceCtl.list()
        XCTAssertEqual(missing.failureReason, "devicectl isn't available: install Xcode")

        // It exited 0 but wrote no JSON: still a failure.
        FakeDeviceCtl { _, _ in (0, "partial", nil) }.install()
        let partial = await DeviceCtl.list()
        XCTAssertEqual(partial, .failure(DeviceError(code: 0, output: "partial")))
    }

    /// The first ask after the tunnel has been idle often fails, so it asks twice; nil when neither answers.
    func testLockStateIsAskedTwiceIfNeedBe() async {
        let fake = FakeDeviceCtl { _, asked in
            asked == 0 ? (1, "ERROR: Operation timed out", nil) : (0, "", ["result": ["passcodeRequired": true]])
        }
        fake.install()
        let locked = await DeviceCtl.locked(udid: "U1")
        XCTAssertEqual(locked, true)
        XCTAssertEqual(fake.calls, Array(repeating: ["device", "info", "lockState", "--device", "U1", "--timeout", "8"],
                                         count: 2))

        let unlocked = FakeDeviceCtl { _, _ in (0, "", ["result": ["passcodeRequired": false]]) }
        unlocked.install()
        let answer = await DeviceCtl.locked(udid: "U1")
        XCTAssertEqual(answer, false)
        XCTAssertEqual(unlocked.calls.count, 1)

        let silent = FakeDeviceCtl { _, _ in (1, "ERROR: Operation timed out", nil) }
        silent.install()
        let none = await DeviceCtl.locked(udid: "U1")
        XCTAssertNil(none)
        XCTAssertEqual(silent.calls.count, 2)

        // It answered, but not with a yes or no.
        FakeDeviceCtl { _, _ in (0, "", ["result": [:]]) }.install()
        let odd = await DeviceCtl.locked(udid: "U1")
        XCTAssertNil(odd)
    }

    func testScreenshotNeedsTheFile() async throws {
        let path = folder.appendingPathComponent("shot.png").path
        let fake = FakeDeviceCtl { args, _ in
            FileManager.default.createFile(atPath: FakeDeviceCtl.value(of: "--destination", in: args)!, contents: Data())
            return (0, "", nil)
        }
        fake.install()
        let worked = await DeviceCtl.screenshot(udid: "U1", to: path)
        XCTAssertNil(worked)
        XCTAssertEqual(fake.calls, [["device", "capture", "screenshot", "--device", "U1", "--destination", path,
                                     "--timeout", "60"]])

        // Exit 0, but nothing was written there.
        FakeDeviceCtl { _, _ in (0, "", nil) }.install()
        let missing = await DeviceCtl.screenshot(udid: "U1", to: folder.appendingPathComponent("none.png").path)
        XCTAssertEqual(missing, "exit 0")

        FakeDeviceCtl { _, _ in (1, "ERROR: The device is locked (10003)", nil) }.install()
        let locked = await DeviceCtl.screenshot(udid: "U1", to: path)
        XCTAssertEqual(locked, "it's locked: unlock it")
    }

    /// A watch's connection often drops while it comes up: the screenshot is taken again, three tries in all; other
    /// failures aren't tried again.
    func testScreenshotTriesAgainWhenTheConnectionDrops() async {
        DeviceCtl.retryPause = 0
        defer { DeviceCtl.retryPause = 2 }
        let path = folder.appendingPathComponent("shot.png").path
        let flaky = FakeDeviceCtl { args, asked in
            if asked == 0 { return (1, "ERROR: The tunnel was interrupted while establishing connectivity", nil) }
            if asked == 1 { return (1, "ERROR: A connection to this device could not be established. (error 4000)", nil) }
            FileManager.default.createFile(atPath: FakeDeviceCtl.value(of: "--destination", in: args)!, contents: Data())
            return (0, "", nil)
        }
        flaky.install()
        let worked = await DeviceCtl.screenshot(udid: "W1", to: path)
        XCTAssertNil(worked)
        XCTAssertEqual(flaky.calls.count, 3)

        let gone = FakeDeviceCtl { _, _ in (1, "ERROR: The device disconnected immediately after connecting.", nil) }
        gone.install()
        let failed = await DeviceCtl.screenshot(udid: "W1", to: folder.appendingPathComponent("gone.png").path)
        XCTAssertEqual(failed, "the connection dropped: try again")
        XCTAssertEqual(gone.calls.count, 3)

        let locked = FakeDeviceCtl { _, _ in (1, "ERROR: The device is locked (10003)", nil) }
        locked.install()
        _ = await DeviceCtl.screenshot(udid: "W1", to: path)
        XCTAssertEqual(locked.calls.count, 1)
    }

    /// all-resolved sends the data itself, so devicectl exits at once rather than staying to hand it over later.
    func testClipboardCommands() async {
        let fake = FakeDeviceCtl { _, _ in
            (0, "", Fixtures.json(#"{"result": {"itemCount": 1, "types": ["public.utf8-plain-text"]}}"#))
        }
        fake.install()
        let copied = await DeviceCtl.clipboard(.fromDevice, udid: "U1")
        let pasted = await DeviceCtl.clipboard(.toDevice, udid: "U2")
        XCTAssertEqual(copied, .success(Clip(items: 1, types: ["public.utf8-plain-text"])))
        XCTAssertEqual(pasted, .success(Clip(items: 1, types: ["public.utf8-plain-text"])))
        XCTAssertEqual(fake.calls, [
            ["device", "pasteboard", "transfer", "from", "--device", "U1", "--data-policy", "all-resolved", "--timeout", "30"],
            ["device", "pasteboard", "transfer", "to", "--device", "U2", "--data-policy", "all-resolved", "--timeout", "30"],
        ])

        FakeDeviceCtl { _, _ in (1, "ERROR: The device is locked (10003)", nil) }.install()
        let failed = await DeviceCtl.clipboard(.fromDevice, udid: "U1")
        XCTAssertEqual(failed.failureReason, "it's locked: unlock it")
    }

    /// pasteboard info lists the items and their types, sending none of the data.
    func testClipboardInfoCommand() async {
        let fake = FakeDeviceCtl { args, _ in
            let udid = FakeDeviceCtl.value(of: "--device", in: args)
            return (0, "", Fixtures.json(udid == "U1" ? """
                {"result": {"changeCount": 72, "pasteboardName": "general", "items": [
                  {"index": 0, "flavors": [{"type": "public.utf8-plain-text"}, {"type": "public.plain-text"}]},
                  {"index": 1, "flavors": [{"type": "public.png"}]}]}}
                """ : #"{"result": {"changeCount": 0, "pasteboardName": "general", "items": []}}"#))
        }
        fake.install()
        let full = await DeviceCtl.clipboardInfo(udid: "U1")
        let empty = await DeviceCtl.clipboardInfo(udid: "U2")
        XCTAssertEqual(full, Clip(items: 2, types: ["public.utf8-plain-text", "public.plain-text"]))
        XCTAssertEqual(full?.what, "2 items")
        XCTAssertEqual(empty, Clip(items: 0, types: []))
        XCTAssertEqual(fake.calls.first, ["device", "pasteboard", "info", "--device", "U1", "--timeout", "20"])

        // No answer, or one without the items, is unknown, not empty.
        FakeDeviceCtl { _, _ in (1, "ERROR: Operation timed out", nil) }.install()
        let failed = await DeviceCtl.clipboardInfo(udid: "U1")
        XCTAssertNil(failed)
        XCTAssertNil(DeviceCtl.parseClipboardInfo(["result": ["changeCount": 3]]))
    }

    func testOpenURLCommand() async throws {
        let url = try XCTUnwrap(URL(string: "myapp://settings?tab=2"))
        let fake = FakeDeviceCtl { _, _ in (0, "", nil) }
        fake.install()
        let opened = await DeviceCtl.open(url, udid: "U1")
        XCTAssertNil(opened)
        XCTAssertEqual(fake.calls, [["device", "process", "openURL", "myapp://settings?tab=2", "--device", "U1",
                                     "--timeout", "60"]])

        FakeDeviceCtl { _, _ in (1, "ERROR: Unable to determine the default application for the specified URL. (10007)", nil) }
            .install()
        let failed = await DeviceCtl.open(url, udid: "U1")
        XCTAssertEqual(failed, "no app on it opens that kind of link")
    }
}

extension Result where Failure == DeviceError {
    var failureReason: String? {
        if case .failure(let error) = self { return error.reason }
        return nil
    }
}
