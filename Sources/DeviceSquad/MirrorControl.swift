import AppKit
import CoreGraphics
import os

let trace = Logger(subsystem: "local.devicesquad", category: "longshot")

/// Touches on a device through its mirror in Xcode's Device Hub: a paired Mac can control a device it mirrors, and a
/// mouse drag on the mirror is a finger's swipe on the device. Device Hub takes only events that come as if from the
/// mouse (ones sent straight to its process are ignored), so for each touch the mirror is brought to the front and
/// the pointer moves there for a moment, then goes back where it was. Sending them needs the Accessibility permission.
enum MirrorControl {
    /// Whether DeviceSquad may send Device Hub events; ask: if not, ask for the permission (macOS asks once, then it's
    /// only in System Settings). CGPreflightPostEventAccess can keep saying no until the app restarts after the
    /// permission is turned on; AXIsProcessTrusted (the same Accessibility permission) says yes at once.
    static func allowed(ask: Bool) -> Bool {
        if AXIsProcessTrusted() || CGPreflightPostEventAccess() { return true }
        if ask { _ = CGRequestPostEventAccess() }
        return false
    }

    /// Device Hub's mirror of a device once Store.mirror has opened it, picked as MirrorWindow.pick does (by title when
    /// the window server says it, else the new window, else the one that came to the front); nil when none appears
    /// within `wait` seconds. Needs no permission: window titles may be withheld, which the picking allows for.
    static func window(of deviceName: String, before: [CGWindowID], settle: TimeInterval = 6,
                       wait: TimeInterval = 15) async -> CGWindowID? {
        let started = Date()
        while Date().timeIntervalSince(started) <= wait {
            let order = MirrorWindow.deviceHubWindowIDs()
            let hub = order.map { MirrorWindow(id: $0, title: title(of: $0)) }
            if let picked = MirrorWindow.pick(hub, of: deviceName, order: order, before: before,
                                              waited: Date().timeIntervalSince(started), settle: settle) {
                return picked
            }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        return nil
    }

    private static func title(of window: CGWindowID) -> String? {
        let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], window) as? [[String: Any]]
        return info?.first?[kCGWindowName as String] as? String
    }

    /// A window's frame on screen (top-left origin, as events use) and its app's process.
    private static func place(of window: CGWindowID) -> (frame: CGRect, pid: pid_t)? {
        guard let info = (CGWindowListCopyWindowInfo([.optionIncludingWindow], window) as? [[String: Any]])?.first,
              let pid = info[kCGWindowOwnerPID as String] as? pid_t,
              let bounds = info[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
        return (frame, pid)
    }

    /// A point in the window, as fractions of its width and height (0, 0 is its top left).
    private static func point(_ at: CGPoint, in frame: CGRect) -> CGPoint {
        CGPoint(x: frame.minX + frame.width * at.x, y: frame.minY + frame.height * at.y)
    }

    /// The window at the front at a point on screen (top-left origin): the first ordinary or floating window covering
    /// it, front to back. Not the Dock's and above: the Dock keeps a see-through window over the whole screen.
    private static func front(at point: CGPoint) -> CGWindowID? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return nil }
        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int, (0..<20).contains(layer),
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds), frame.contains(point) else { continue }
            return info[kCGWindowNumber as String] as? CGWindowID
        }
        return nil
    }

    /// Brings Device Hub to the front with this window above its others (the window has no accessibility id, so it's
    /// found by its frame). Through accessibility: macOS ignores an app in the background asking to activate another.
    private static func raise(_ window: CGWindowID, pid: pid_t, frame: CGRect) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return }
        for candidate in windows {
            var position: CFTypeRef?, size: CFTypeRef?
            var origin = CGPoint.zero, extent = CGSize.zero
            guard AXUIElementCopyAttributeValue(candidate, kAXPositionAttribute as CFString, &position) == .success,
                  AXUIElementCopyAttributeValue(candidate, kAXSizeAttribute as CFString, &size) == .success,
                  AXValueGetValue(position as! AXValue, .cgPoint, &origin),
                  AXValueGetValue(size as! AXValue, .cgSize, &extent),
                  abs(origin.x - frame.minX) < 2, abs(origin.y - frame.minY) < 2,
                  abs(extent.width - frame.width) < 2, abs(extent.height - frame.height) < 2 else { continue }
            AXUIElementSetAttributeValue(candidate, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(candidate, kAXRaiseAction as CFString)
            return
        }
    }

    /// Readies a touch at these points of the window (fractions of it): the window brought to the front if it isn't
    /// there, and the points on screen; or why it can't be touched.
    private static func ready(_ window: CGWindowID, _ points: [CGPoint]) async -> Result<[CGPoint], Refusal> {
        guard let (frame, pid) = place(of: window) else { return .failure(.closed) }
        let spots = points.map { point($0, in: frame) }
        // Device Hub must be the active app too, not just on top: a click on an inactive app's window only activates
        // it, and the swipe would go nowhere.
        let active = await MainActor.run { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid }
        if !active || spots.contains(where: { front(at: $0) != window }) {
            raise(window, pid: pid, frame: frame)
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard let (moved, _) = place(of: window) else { return .failure(.closed) }
            let spots = points.map { point($0, in: moved) }
            guard spots.allSatisfy({ front(at: $0) == window }) else { return .failure(.covered) }
            return .success(spots)
        }
        return .success(spots)
    }

    /// Why a touch couldn't be made.
    enum Refusal: String, Error {
        case closed = "its mirror closed"
        case covered = "another window covered its mirror"
    }

    private static func post(_ type: CGEventType, at point: CGPoint) {
        guard let event = CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState), mouseType: type,
                                  mouseCursorPosition: point, mouseButton: .left) else { return }
        if type != .mouseMoved { event.setIntegerValueField(.mouseEventClickState, value: 1) }
        event.post(tap: .cgSessionEventTap)
    }

    /// Runs a touch, then puts the pointer back where it was.
    private static func touch(_ body: () async -> Void) async {
        let pointer = CGEvent(source: nil)?.location
        await body()
        if let pointer {
            CGWarpMouseCursorPosition(pointer)
            CGAssociateMouseAndMouseCursorPosition(1)
        }
    }

    /// A swipe from one point of the window to another (fractions of it), slow enough to drag the page without
    /// flinging it: it holds still before lifting. Nil when it swiped, else why not.
    static func swipe(window: CGWindowID, from: CGPoint, to: CGPoint) async -> String? {
        let spots: [CGPoint]
        switch await ready(window, [from, to]) {
        case .failure(let refusal): return refusal.rawValue
        case .success(let found): spots = found
        }
        let (start, end) = (spots[0], spots[1])
        let menu = await MainActor.run { menuWindow().map { "\($0.frame) visible \($0.isVisible) alpha \($0.alphaValue) level \($0.level.rawValue)" } ?? "none" }
        trace.notice("swipe \(start.debugDescription, privacy: .public) -> \(end.debugDescription, privacy: .public) front \(String(describing: front(at: start)), privacy: .public) menu \(menu, privacy: .public)")
        await touch {
            post(.mouseMoved, at: start)
            post(.leftMouseDown, at: start)
            let steps = 30
            for i in 1...steps {
                try? await Task.sleep(nanoseconds: 16_000_000)
                let t = CGFloat(i) / CGFloat(steps)
                post(.leftMouseDragged, at: CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t))
            }
            for _ in 0..<15 {  // a quarter of a second holding still: no fling
                try? await Task.sleep(nanoseconds: 16_000_000)
                post(.leftMouseDragged, at: end)
            }
            post(.leftMouseUp, at: end)
        }
        return nil
    }

    /// A tap at a point of the window (fractions of it): nil when it tapped, else why not.
    static func tap(window: CGWindowID, at: CGPoint) async -> String? {
        let spot: CGPoint
        switch await ready(window, [at]) {
        case .failure(let refusal): return refusal.rawValue
        case .success(let found): spot = found[0]
        }
        trace.notice("tap \(spot.debugDescription, privacy: .public)")
        await touch {
            post(.mouseMoved, at: spot)
            post(.leftMouseDown, at: spot)
            try? await Task.sleep(nanoseconds: 60_000_000)
            post(.leftMouseUp, at: spot)
        }
        return nil
    }
}
