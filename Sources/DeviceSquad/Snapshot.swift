import AppKit
import SwiftUI

/// `DeviceSquad --snapshot <dir>`: draws the menu with real devices to <dir>/loading.png (the moment it opens),
/// <dir>/menu.png and <dir>/menu-dark.png (once every answer is in), then opens the real menu for a moment and draws
/// that too (<dir>/menu-live.png, the size the menubar gives it), and quits. For checking the layout without clicking.
@MainActor
enum Snapshot {
    static var directory: String? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    static func run(store: Store, to dir: String) async {
        await save(DevicesMenu().environmentObject(store), to: dir + "/loading.png", settle: 0.05)
        while store.refreshing { try? await Task.sleep(nanoseconds: 100_000_000) }
        await store.refresh(force: true)
        for dark in [false, true] {
            await save(DevicesMenu().environmentObject(store), to: dir + (dark ? "/menu-dark.png" : "/menu.png"),
                       dark: dark)
        }
        await captureLiveMenu(to: dir + "/menu-live.png")
        NSApp.terminate(nil)
    }

    private static func captureLiveMenu(to path: String) async {
        let before = Set(NSApp.windows.map(ObjectIdentifier.init))
        guard let click = statusItemButton(), let item = click.window else {
            print("snapshot: no status item found")
            return
        }
        click.performClick(nil)
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        guard let menu = NSApp.windows.first(where: { $0.isVisible && !before.contains(ObjectIdentifier($0)) })
                ?? NSApp.windows.first(where: { $0.isVisible && $0 !== item && $0.frame.width >= 300 }),
              let view = menu.contentView else {
            print("snapshot: the menu didn't open")
            return
        }
        print("snapshot: live menu \(Int(menu.frame.width))x\(Int(menu.frame.height))")
        if let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
        click.performClick(nil)
    }

    private static func save(_ view: some View, to path: String, settle: Double = 1, dark: Bool = false) async {
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        host.frame = CGRect(origin: .zero, size: host.fittingSize)
        let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        window.orderFrontRegardless()
        try? await Task.sleep(nanoseconds: UInt64(settle * 1_000_000_000))
        host.setFrameSize(host.fittingSize)
        window.setContentSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        window.orderOut(nil)
    }
}
