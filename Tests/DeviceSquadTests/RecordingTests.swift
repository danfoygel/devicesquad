import AppKit
import XCTest
@testable import DeviceSquad

/// Mirror, and Record from Starting to Stop to the saved video, with stand-ins for Device Hub and ScreenCaptureKit.
@MainActor
final class RecordingTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!
    private var folder: URL!
    private var hub: FakeServices!
    private let (phone, pad) = { let d = Fixtures.devices(); return (d[0], d[1]) }()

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
        for recorder in hub.recorders { try? FileManager.default.removeItem(at: recorder.url) }
    }

    private func makeStore() -> Store {
        Store(defaults: defaults, pasteboard: NSPasteboard(name: .init(suite)), folder: folder.path,
              services: hub.services)
    }

    /// Waits (up to a few seconds) for something the store does on its own, like saving a recording that stopped.
    private func eventually(_ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(5)
        while !condition() && Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition())
    }

    // MARK: Mirror

    func testMirror() {
        let store = makeStore()
        XCTAssertTrue(store.mirror(phone))
        XCTAssertEqual(hub.opened.map(\.absoluteString), ["devices://device/open?id=AAAA-1"])
        XCTAssertNil(store.outcome)
    }

    func testMirrorNeedsDeviceHub() {
        hub.hubInstalled = false
        let store = makeStore()
        XCTAssertFalse(store.mirror(phone))
        XCTAssertEqual(store.outcome?.error, "Mirroring needs Xcode's Device Hub, which isn't installed")
        XCTAssertTrue(hub.opened.isEmpty)
    }

    // MARK: Record

    func testRecordThenStop() async throws {
        let store = makeStore()
        store.rename(phone, to: "QA iPhone")
        await store.startRecording(phone)

        guard case .recording(let since)? = store.recording[phone.id] else { return XCTFail("expected a recording") }
        XCTAssertNil(store.outcome)
        XCTAssertEqual(hub.opened.map(\.absoluteString), ["devices://device/open?id=AAAA-1"])   // its mirror, first
        // Found by the device's own name (the mirror's title), not its nickname, among windows that weren't there.
        XCTAssertEqual(hub.recorded.map(\.name), ["Blue Phone"])
        XCTAssertEqual(hub.recorded.map(\.before), [[7, 8]])
        let recorder = try XCTUnwrap(hub.recorders.first)
        XCTAssertEqual(recorder.url.pathExtension, "mp4")

        await store.stopRecording(phone)
        XCTAssertNil(store.recording[phone.id])
        XCTAssertEqual(recorder.stops, 1)
        let saved = URL(fileURLWithPath: try XCTUnwrap(store.outcome?.path))
        XCTAssertEqual(saved.path, Store.capturePath(for: "QA iPhone", at: since, ext: "mp4", in: folder.path))
        XCTAssertEqual(try Data(contentsOf: saved), Data("video".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: recorder.url.path))   // moved, not copied
        XCTAssertEqual(hub.opened.count, 1)   // Show files is off: the video isn't opened

        // Stopping again does nothing.
        await store.stopRecording(phone)
        XCTAssertEqual(recorder.stops, 1)
    }

    func testShowFilesOpensTheVideo() async throws {
        let store = makeStore()
        store.showFiles = true
        await store.startRecording(phone)
        await store.stopRecording(phone)
        let saved = try XCTUnwrap(store.outcome?.path)
        XCTAssertEqual(hub.opened.last, URL(fileURLWithPath: saved))
    }

    /// Starting, while Device Hub's mirror opens and its window is found: the button waits, and a second click does
    /// nothing.
    func testStarting() async {
        let gate = Gate()
        hub.startGate = gate
        let store = makeStore()
        let starting = Task { await store.startRecording(phone) }
        while hub.recorded.isEmpty { await Task.yield() }
        XCTAssertEqual(store.recording[phone.id], .starting)
        await store.startRecording(phone)
        await store.stopRecording(phone)   // nothing to stop yet
        XCTAssertEqual(store.recording[phone.id], .starting)
        gate.release()
        await starting.value
        XCTAssertEqual(hub.recorded.count, 1)
        guard case .recording? = store.recording[phone.id] else { return XCTFail("expected a recording") }
        XCTAssertTrue(store.capturing)  // the menubar icon's red dot
        await store.stopRecording(phone)
        XCTAssertFalse(store.capturing)
    }

    func testRecordWithoutDeviceHub() async {
        hub.hubInstalled = false
        let store = makeStore()
        await store.startRecording(phone)
        XCTAssertNil(store.recording[phone.id])
        XCTAssertEqual(store.outcome?.error, "Mirroring needs Xcode's Device Hub, which isn't installed")
        XCTAssertTrue(hub.recorded.isEmpty)
    }

    /// No permission, or the mirror's window never showed: the reason, and Record is back.
    func testRecordFailsToStart() async {
        hub.startError = TestError("Device Hub's mirror of Blue Phone didn't open")
        let store = makeStore()
        await store.startRecording(phone)
        XCTAssertNil(store.recording[phone.id])
        XCTAssertEqual(store.outcome?.error, "Device Hub's mirror of Blue Phone didn't open")
    }

    func testRecordingFailsToSave() async throws {
        let store = makeStore()
        await store.startRecording(phone)
        try XCTUnwrap(hub.recorders.first).stopError = TestError("the disk is full")
        await store.stopRecording(phone)
        XCTAssertNil(store.recording[phone.id])
        XCTAssertEqual(store.outcome?.error, "Blue Phone's recording didn't save: the disk is full")
        XCTAssertNil(store.outcome?.path)

        // It stopped, but no video was written: there's nothing to move, and it says so.
        await store.startRecording(phone)
        try XCTUnwrap(hub.recorders.last).writesVideo = false
        await store.stopRecording(phone)
        XCTAssertNil(store.recording[phone.id])
        XCTAssertTrue(store.outcome?.error?.hasPrefix("Blue Phone's recording didn't save: ") == true)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    /// Two captures in the same second under the same name: neither takes the other's file.
    func testTakenPathsAreNumbered() throws {
        let store = makeStore()
        let date = Date()
        let usual = Store.capturePath(for: "iPhone", at: date, ext: "png", in: folder.path)
        let second = Store.capturePath(for: "iPhone", at: date, suffix: " (2)", ext: "png", in: folder.path)
        XCTAssertEqual(store.takePaths(for: "iPhone", at: date, ext: "png"), [usual])
        XCTAssertEqual(store.takePaths(for: "iPhone", at: date, ext: "png"), [second])
        XCTAssertNotEqual(store.takePaths(for: "IPHONE", at: date, ext: "png")[0].lowercased(), usual.lowercased())
        store.releasePaths([usual])
        XCTAssertEqual(store.takePaths(for: "iPhone", at: date, ext: "png"), [usual])
    }

    /// A long screenshot's two files keep the same number, even when only one of the usual names is in use.
    func testTakenPathsStayPaired() throws {
        let store = makeStore()
        let date = Date()
        func path(_ suffix: String) -> String {
            Store.capturePath(for: "iPhone", at: date, suffix: suffix, ext: "png", in: folder.path)
        }
        try Data("old".utf8).write(to: URL(fileURLWithPath: path("-wide")))
        XCTAssertEqual(store.takePaths(for: "iPhone", at: date, suffixes: ["-tall", "-wide"], ext: "png"),
                       [path(" (2)-tall"), path(" (2)-wide")])
    }

    func testRecordingKeepsAnExistingFile() async throws {
        let store = makeStore()
        await store.startRecording(phone)
        guard case .recording(let since)? = store.recording[phone.id] else { return XCTFail("expected a recording") }
        let old = URL(fileURLWithPath: Store.capturePath(for: "Blue Phone", at: since, ext: "mp4", in: folder.path))
        try Data("old".utf8).write(to: old)
        await store.stopRecording(phone)
        XCTAssertEqual(store.outcome?.path,
                       Store.capturePath(for: "Blue Phone", at: since, suffix: " (2)", ext: "mp4", in: folder.path))
        XCTAssertEqual(try Data(contentsOf: old), Data("old".utf8))
    }

    /// The video can't be moved to where it goes: it's kept, and the error says where.
    func testRecordingThatCannotBeMovedSaysWhereItIs() async throws {
        let store = makeStore()
        await store.startRecording(phone)
        let recorder = try XCTUnwrap(hub.recorders.first)
        try FileManager.default.removeItem(at: folder)
        await store.stopRecording(phone)
        XCTAssertNil(store.outcome?.path)
        XCTAssertTrue(store.outcome?.error?.hasPrefix("Blue Phone's recording didn't save: ") == true)
        XCTAssertTrue(store.outcome?.error?.hasSuffix("\nThe video is at \(recorder.url.path)") == true)
        XCTAssertEqual(try Data(contentsOf: recorder.url), Data("video".utf8))
    }

    /// The mirror's window closed, say: the recording is saved as if Stop had been clicked.
    func testRecordingStopsByItself() async throws {
        let store = makeStore()
        await store.startRecording(phone)
        let recorder = try XCTUnwrap(hub.recorders.first)
        recorder.stoppedByItself?(TestError("the window closed"))
        await eventually { store.recording[phone.id] == nil }
        XCTAssertEqual(recorder.stops, 1)
        XCTAssertNotNil(store.outcome?.path)
    }

    /// Quitting saves every recording going first.
    func testQuittingSavesEveryRecording() async throws {
        FakeDeviceCtl.fixture()
        let store = makeStore()
        await store.refresh()
        await store.startRecording(phone)
        await store.startRecording(pad)
        XCTAssertEqual(store.recording.count, 2)
        await store.stopAllRecordings()
        XCTAssertTrue(store.recording.isEmpty)
        XCTAssertEqual(hub.recorders.map(\.stops), [1, 1])
        let saved = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        XCTAssertEqual(saved.count, 2)
        XCTAssertTrue(saved[0].hasPrefix("Blue Phone ") && saved[1].hasPrefix("iPad "))
    }
}
