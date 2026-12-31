import XCTest
@testable import DeviceSquad

/// Which of Device Hub's windows Record takes to be a device's mirror.
final class MirrorWindowTests: XCTestCase {
    private func pick(_ hub: [MirrorWindow], order: [CGWindowID], before: [CGWindowID], waited: TimeInterval = 0,
                      settle: TimeInterval = 6) -> CGWindowID? {
        MirrorWindow.pick(hub, of: "Blue Phone", order: order, before: before, waited: waited, settle: settle)
    }

    /// The window titled with the device's own name wins, whatever else is new or in front.
    func testTitled() {
        let hub = [MirrorWindow(id: 1, title: "Sam’s phone – iOS 27.2"), MirrorWindow(id: 2, title: "Blue Phone – iOS 27.2.1")]
        XCTAssertEqual(pick(hub, order: [1, 2], before: [1, 2]), 2)
        XCTAssertEqual(pick(hub, order: [3, 1], before: []), 2)
    }

    /// "Blue Phone 2" isn't "Blue Phone": the name has to be followed by " – " and more.
    func testTitleMatchesTheWholeName() {
        let hub = [MirrorWindow(id: 1, title: "Blue Phone"), MirrorWindow(id: 2, title: "Blue Phones – iOS 27")]
        XCTAssertNil(pick(hub, order: [1, 2], before: [1, 2]))
    }

    /// Another device whose name starts with this one's ("Blue Phone 2") has its mirror open: not that window, neither
    /// before this mirror's window appears nor after.
    func testNamePrefixOfAnotherDevice() {
        let other = MirrorWindow(id: 1, title: "Blue Phone 2 – iOS 27")
        XCTAssertNil(pick([other], order: [1], before: [1]))
        XCTAssertEqual(pick([other, MirrorWindow(id: 2, title: nil)], order: [2, 1], before: [1]), 2)
    }

    /// Untitled (as Device Hub's mirrors can be): the frontmost window that wasn't there before.
    func testNewWindow() {
        let hub = [MirrorWindow(id: 1, title: nil), MirrorWindow(id: 2, title: ""), MirrorWindow(id: 3, title: nil)]
        XCTAssertEqual(pick(hub, order: [3, 1, 2], before: [1, 2]), 3)
        XCTAssertEqual(pick(hub, order: [1, 3, 2], before: [1, 2]), 3)
    }

    /// A new window the window server lists before ScreenCaptureKit does: look again.
    func testNewWindowNotYetShareable() {
        let hub = [MirrorWindow(id: 1, title: nil)]
        XCTAssertNil(pick(hub, order: [9, 1], before: [1]))
    }

    /// Its mirror was open already, behind another: once the mirror URL has brought it to the front (1.5 s), that one.
    func testAlreadyOpenBroughtForward() {
        let hub = [MirrorWindow(id: 1, title: nil), MirrorWindow(id: 2, title: nil)]
        XCTAssertNil(pick(hub, order: [2, 1], before: [1, 2], waited: 1))
        XCTAssertEqual(pick(hub, order: [2, 1], before: [1, 2], waited: 2), 2)
    }

    /// Its mirror was open and in front already: only after `settle`, so a mirror slow to open isn't mistaken for
    /// whatever was in front.
    func testAlreadyInFront() {
        let hub = [MirrorWindow(id: 1, title: nil), MirrorWindow(id: 2, title: nil)]
        XCTAssertNil(pick(hub, order: [1, 2], before: [1, 2], waited: 2))
        XCTAssertNil(pick(hub, order: [1, 2], before: [1, 2], waited: 6))
        XCTAssertEqual(pick(hub, order: [1, 2], before: [1, 2], waited: 6.5), 1)
        XCTAssertEqual(pick(hub, order: [1, 2], before: [1, 2], waited: 3, settle: 2), 1)
    }

    func testNothingYet() {
        XCTAssertNil(pick([], order: [], before: [], waited: 20))
        XCTAssertNil(pick([MirrorWindow(id: 1, title: nil)], order: [], before: [1], waited: 20))
        // In front in the window server's order, but not one ScreenCaptureKit can record.
        XCTAssertNil(pick([MirrorWindow(id: 1, title: nil)], order: [2, 1], before: [2, 1], waited: 20))
    }
}
