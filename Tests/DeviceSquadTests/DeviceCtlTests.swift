import XCTest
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
        try? FileManager.default.removeItem(at: folder)
    }

    func testListing() async throws {
        let fake = FakeDeviceCtl { _, _ in (0, "", Fixtures.listingJSON) }
        fake.install()
        guard case .success(let found) = await DeviceCtl.list() else { return XCTFail("expected the devices") }
        XCTAssertEqual(found.map(\.name), ["Blue Phone", "iPad", "Sam’s phone"])
        XCTAssertEqual(fake.calls, [["list", "devices"]])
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
        XCTAssertEqual(fake.calls, Array(repeating: ["device", "info", "lockState", "--device", "U1", "--timeout", "20"],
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
