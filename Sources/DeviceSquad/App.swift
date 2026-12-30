import AppKit
import ServiceManagement
import SwiftUI

@main
struct DeviceSquad: App {
    @StateObject private var store = Store()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            DevicesMenu()
                .environmentObject(store)
        } label: {
            MenuLabel()
                .environmentObject(store)
                .task {
                    if let dir = Snapshot.directory {
                        await Snapshot.run(store: store, to: dir)
                    } else {
                        store.startPolling()
                    }
                }
        }
        .menuBarExtraStyle(.window)
        // The window follows its content's size both ways. Without this it only ever grows: after Compact (or anything
        // else) narrows the content, the window stays wide with the content centred in it, the panel well left of the
        // icon. WindowAnchor then keeps it under the icon as its size changes.
        .windowResizability(.contentSize)
    }
}

/// The menubar icon: an iPhone, with a red dot while a device's screen is being captured (a screenshot, a long
/// screenshot or a recording).
struct MenuLabel: View {
    @EnvironmentObject var store: Store

    var body: some View {
        let capturing = store.capturing
        Image(nsImage: MenuIcon.image(recording: capturing))
            .help(capturing ? "DeviceSquad: capturing a device's screen" : "DeviceSquad: your iPhones, iPads and Android phones")
    }
}

/// The menubar draws a template image in its own colour, which would turn the dot grey too, so with the dot the image
/// isn't a template: it draws the iPhone in the menubar's colour itself, each time the menubar draws it.
enum MenuIcon {
    static func image(recording: Bool) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        guard let symbol = NSImage(systemSymbolName: "iphone", accessibilityDescription: "DeviceSquad")?
            .withSymbolConfiguration(config) else { return NSImage() }
        guard recording else {
            symbol.isTemplate = true
            return symbol
        }
        let size = symbol.size
        let image = NSImage(size: size, flipped: false) { rect in
            guard let cg = NSGraphicsContext.current?.cgContext else { return false }
            // In a layer of its own, so tinting the iPhone and cutting round the dot touch only the icon.
            cg.beginTransparencyLayer(auxiliaryInfo: nil)
            symbol.draw(in: rect)
            // The menubar's light or dark follows the wallpaper, not the app, so the colour is the status item's.
            MainActor.assumeIsolated {
                let appearance = statusItemButton()?.effectiveAppearance ?? NSAppearance.currentDrawing()
                appearance.performAsCurrentDrawingAppearance { NSColor.labelColor.set() }
            }
            rect.fill(using: .sourceAtop)
            let d = (size.height * 0.4).rounded()
            let spot = NSRect(x: rect.maxX - d, y: rect.maxY - d, width: d, height: d)
            cg.setBlendMode(.clear)
            NSBezierPath(ovalIn: spot.insetBy(dx: -1.25, dy: -1.25)).fill()
            cg.setBlendMode(.normal)
            NSColor.systemRed.set()
            NSBezierPath(ovalIn: spot).fill()
            cg.endTransparencyLayer()
            return true
        }
        image.cacheMode = .never  // redrawn in the menubar's current colour when it switches between light and dark
        image.accessibilityDescription = "DeviceSquad: capturing a screen"
        return image
    }
}

/// DeviceSquad's menu, when it's open.
@MainActor
func menuWindow() -> NSWindow? {
    NSApp.windows.first { window in
        window.isVisible && window.frame.width >= 300 && !String(describing: type(of: window)).contains("StatusBar")
    }
}

/// The app's button in the menubar.
@MainActor
func statusItemButton() -> NSButton? {
    func button(in view: NSView?) -> NSButton? {
        guard let view else { return nil }
        if let found = view as? NSButton { return found }
        return view.subviews.lazy.compactMap { button(in: $0) }.first
    }
    let item = NSApp.windows.first { String(describing: type(of: $0)).contains("StatusBar") }
    return button(in: item?.contentView)
}

/// Saves a recording going before the app quits.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store = Store.current, !store.recording.isEmpty else { return .terminateNow }
        Task { @MainActor in
            await store.stopAllRecordings()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

enum Format {
    static let time: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()
    static let day: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMM d, h:mm a"
        return f
    }()

    static func ago(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "never" }
        let seconds = Int(now.timeIntervalSince(date))
        return seconds < 60 ? "just now" : "\(seconds / 60)m ago"
    }

    /// When a device was last on the network: "Now", "12m ago", "3h ago", "Yesterday 7:06 PM", "Nov 28, 7:06 PM".
    /// Today and yesterday are `now`'s, not the clock's.
    static func seen(_ date: Date, here: Bool, now: Date = Date()) -> String {
        if here { return "Now" }
        let minutes = max(0, Int(now.timeIntervalSince(date) / 60))
        if minutes < 1 { return "Just now" }
        if minutes < 60 { return "\(minutes)m ago" }
        if minutes < 12 * 60 { return "\(minutes / 60)h ago" }
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return "Today " + time.string(from: date) }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) { return "Yesterday " + time.string(from: date) }
        return day.string(from: date)
    }

    /// How long a recording has been going: "0:07", "12:30".
    static func clock(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        return "\(s / 60):" + String(format: "%02d", s % 60)
    }
}

struct LoginToggle: View {
    @State private var on = SMAppService.mainApp.status == .enabled

    var body: some View {
        Toggle("Open at login", isOn: $on)
            .toggleStyle(.checkbox)
            .onChange(of: on) { want in
                do {
                    if want { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                } catch {
                    on = SMAppService.mainApp.status == .enabled
                }
            }
    }
}

/// Calls back each time the menubar window it's in opens (shows and becomes key), so the menu can ask again.
struct MenuOpened: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> Watcher { Watcher(action: action) }
    func updateNSView(_ nsView: Watcher, context: Context) { nsView.action = action }

    final class Watcher: NSView {
        var action: () -> Void
        private var observer: NSObjectProtocol?

        init(action: @escaping () -> Void) {
            self.action = action
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("not from a nib") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observer.map(NotificationCenter.default.removeObserver)
            observer = nil
            guard let window else { return }
            observer = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification,
                                                              object: window, queue: .main) { [weak self] _ in
                self?.action()
            }
        }

        deinit { observer.map(NotificationCenter.default.removeObserver) }
    }
}

/// Keeps the menubar window hanging from its icon while its content changes size. MenuBarExtra's `.window` style
/// resizes the window the AppKit way, bottom-left corner fixed, so its top would drift down from the menubar and, as
/// it narrows, its right edge would drift away from the icon (as when Compact drops the buttons' titles). After every
/// resize this puts the top back where it was when the window opened, and the window back under its icon.
struct WindowAnchor: NSViewRepresentable {
    func makeNSView(context: Context) -> AnchorView { AnchorView() }
    func updateNSView(_ nsView: AnchorView, context: Context) {}

    /// Where the window of `size` goes, its top at `top`: as MenuBarExtra places it when it opens, its left edge at the
    /// icon's, or, when that would run off the screen's right, its right edge at the icon's; on the screen either way.
    static func origin(size: CGSize, top: CGFloat, icon: CGRect, visible: CGRect) -> CGPoint {
        var x = icon.minX
        if x + size.width > visible.maxX { x = icon.maxX - size.width }
        x = max(visible.minX, min(x, visible.maxX - size.width))
        return CGPoint(x: x, y: top - size.height)
    }

    final class AnchorView: NSView {
        private var top: CGFloat?
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            top = nil
            guard let window else { return }
            let center = NotificationCenter.default
            observers.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window,
                                                queue: .main) { [weak self] _ in
                self?.top = window.frame.maxY
            })
            observers.append(center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window,
                                                queue: .main) { [weak self] _ in
                self?.top = window.occlusionState.contains(.visible) ? window.frame.maxY : nil
            })
            observers.append(center.addObserver(forName: NSWindow.didResizeNotification, object: window,
                                                queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.reanchor(window) }
            })
        }

        /// Puts the window's top back where it was when it opened, and the window back under its icon.
        @MainActor private func reanchor(_ window: NSWindow) {
            guard window.isVisible, let top else { return }
            let frame = window.frame
            var origin = NSPoint(x: frame.minX, y: top - frame.height)
            if let icon = statusItemButton(), let bar = icon.window,
               let visible = (bar.screen ?? window.screen)?.visibleFrame {
                let iconFrame = bar.convertToScreen(icon.convert(icon.bounds, to: nil))
                origin = WindowAnchor.origin(size: frame.size, top: top, icon: iconFrame, visible: visible)
            }
            guard abs(origin.x - frame.minX) > 0.5 || abs(origin.y - frame.minY) > 0.5 else { return }
            window.setFrameOrigin(origin)
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    }
}

/// Closes the menubar window when a click lands outside the app: on the desktop, another app's window, or another app's
/// menubar item. MenuBarExtra's `.window` style closes only when its window stops being key, and the window isn't
/// always key (the app wasn't active when it opened, or a context menu or Device Hub took the focus), so then it stays
/// open over everything until its icon is clicked again. A global monitor sees only clicks bound for other apps, so
/// clicks in the window, on its icon, or in its context menus are left alone.
struct ClosesOnOutsideClick: NSViewRepresentable {
    func makeNSView(context: Context) -> Watcher { Watcher() }
    func updateNSView(_ nsView: Watcher, context: Context) {}

    final class Watcher: NSView {
        private var monitor: Any?
        private var observer: NSObjectProtocol?
        /// Counts the window's openings, so a close meant for one opening never closes the next.
        private var opening = 0

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            monitor.map(NSEvent.removeMonitor)
            observer.map(NotificationCenter.default.removeObserver)
            monitor = nil
            observer = nil
            guard let window else { return }
            observer = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification,
                                                              object: window, queue: .main) { [weak self] _ in
                if window.occlusionState.contains(.visible) { self?.opening += 1 }
            }
            monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
                [weak self] _ in
                guard let self, window.isVisible else { return }
                // A moment later: when the click also took the focus from the window, MenuBarExtra closes it itself,
                // fading it out, and clicking the icon then would open it again. Only a window still open is closed.
                let opening = self.opening
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                    guard let self, self.opening == opening else { return }
                    self.close()
                }
            }
        }

        private func close() {
            guard let window, window.isVisible, window.occlusionState.contains(.visible) else { return }
            // Through the icon, as a click on it would, so MenuBarExtra knows the window is closed and the next click
            // on the icon opens it rather than closing it a second time.
            if let button = statusItemButton() {
                button.performClick(nil)
            } else {
                window.orderOut(nil)
            }
        }

        deinit {
            monitor.map(NSEvent.removeMonitor)
            observer.map(NotificationCenter.default.removeObserver)
        }
    }
}
