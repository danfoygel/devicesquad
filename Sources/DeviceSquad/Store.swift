import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import os

/// What Long Shot did with each screenshot, for looking into one that came out wrong: `log stream --predicate
/// 'subsystem == "local.devicesquad"'`.
private let longShotLog = Logger(subsystem: "local.devicesquad", category: "longshot")

/// Everything the menu shows, filled in as it comes: the devices as last listed (saved, so the menu shows them the
/// moment it opens), then devicectl's list now (a fraction of a second), then whether each one that's here is locked
/// (a few seconds) and whether its clipboard has anything on it (half a second). The list is also asked every few minutes in the background, so "last seen" counts the times the
/// menu wasn't open.
@MainActor
final class Store: ObservableObject {
    @Published private(set) var devices: [Device] = []
    /// Whether `devices` is devicectl's answer from this refresh, not the saved list from before.
    @Published private(set) var listed = false
    /// Whether each device's screen is locked, by id: asked of each one that's here.
    @Published private(set) var locked: [String: Bool] = [:]
    @Published private(set) var checkingLocks = false
    @Published private(set) var refreshing = false
    @Published private(set) var refreshed: Date?
    @Published private(set) var problem: String?
    /// The devices announcing themselves on this Mac's Wi-Fi, by their names there (WiFi): asked as the menu opens.
    @Published private(set) var wifiHosts: Set<String> = []
    /// The Android devices whose Wireless debugging was turned on since they were plugged in, and the network it was on.
    private var wifiTurnedOn: [String: String] = [:]
    /// When this app last saw each device on the network, by id.
    @Published private(set) var lastHere: [String: Date] = [:]
    /// The owner's own names for devices, and the devices they've hidden, by id.
    @Published private(set) var nicknames: [String: String] = [:]
    @Published private(set) var hidden: Set<String> = []
    @Published var showHidden = false
    /// Whether a screenshot or recording opens once it's saved (in Preview, or whatever opens it). Off by default.
    @Published var showFiles: Bool { didSet { defaults.set(showFiles, forKey: "showFiles") } }
    /// The buttons show only their icons, not their titles: the owner's choice, kept.
    @Published var compact = false { didSet { defaults.set(compact, forKey: "compact") } }
    @Published private(set) var shooting: Set<String> = []
    /// The devices whose mirror is being recorded, by id.
    @Published private(set) var recording: [String: Recording] = [:]
    private var recorders: [String: MirrorRecording] = [:]
    /// The files that captures under way are going to write, lowercased (a Mac's disk usually ignores case).
    private var takenPaths: Set<String> = []
    /// The devices a long screenshot is being taken of, by id.
    @Published private(set) var longShots: [String: LongShot] = [:]
    /// Whether a screenshot, long screenshot or recording is under way: the menubar icon's red dot.
    var capturing: Bool { !shooting.isEmpty || !longShots.isEmpty || !recording.isEmpty }
    /// The devices a link is being opened on, by id.
    @Published private(set) var opening: Set<String> = []
    /// The devices whose clipboard is being copied or pasted, by id.
    @Published private(set) var clipping: Set<String> = []
    /// What's on each device's clipboard, by id: asked of each one that's here when the menu opens (Copy is greyed
    /// out while it's empty), and updated by Copy and Paste. Missing while unknown, which blocks nothing.
    @Published private(set) var deviceClipboards: [String: Clip] = [:]
    /// Whether anything on this Mac's clipboard would go to a device (Paste), and the link on it (Open URL): read when
    /// the menu opens and whenever the clipboard changes while it's open.
    @Published private(set) var canPaste = false
    @Published private(set) var clipboardLink: URL?
    /// What Paste would send, for its tooltip: the text (quoted, cut short), the image's kind and size, a PDF.
    @Published private(set) var clipboardPreview: String?
    private var clipboardChange = -1
    /// The last screenshot's, recording's, mirror's or clipboard's outcome.
    @Published private(set) var outcome: Outcome?

    /// Where a file was saved, what was done, or why it failed.
    struct Outcome {
        var path: String?
        /// Other files saved with it: a long screenshot's wide layout.
        var others: [String] = []
        var note: String?
        var error: String?
        /// Something to know about the file saved: a long screenshot that's only one screen, or has a gap.
        var warning: String?
        /// The note's symbol.
        var symbol = "doc.on.clipboard"
    }

    enum Recording: Equatable {
        case starting
        case recording(since: Date)
        case saving
    }

    /// A long screenshot: opening the mirror, then a screenshot and a swipe at a time (how many screenshots so far),
    /// then stitching them together. Stop stitches what it has.
    enum LongShot: Equatable {
        case starting
        case scrolling(frames: Int)
        case saving
    }

    /// What the store asks of macOS and Device Hub: opening a file or the mirror, and recording the mirror. The real
    /// ones, unless the tests stand in.
    struct Services {
        /// Whether some app (Device Hub, for the mirror) opens this URL.
        var canOpen: (URL) -> Bool = { NSWorkspace.shared.urlForApplication(toOpen: $0) != nil }
        /// Opens a URL or file in the app that opens it: whether it did.
        var open: (URL) -> Bool = { NSWorkspace.shared.open($0) }
        /// Device Hub's windows on screen now, front to back.
        var deviceHubWindows: () -> [CGWindowID] = MirrorWindow.deviceHubWindowIDs
        /// Starts recording a device's mirror once it's open (its window found by the device's name, and the windows
        /// that were there `before` it opened) to a video at url.
        var record: (_ deviceName: String, _ before: [CGWindowID], _ url: URL) async throws -> MirrorRecording
            = Store.recordMirror
        /// Starts recording an Android device's screen, on the device, for a video at url.
        var recordAndroid: (_ device: Device, _ url: URL) async throws -> MirrorRecording = { device, url in
            let recorder = AndroidRecorder(serial: device.udid, url: url)
            try await recorder.start()
            return recorder
        }
        /// Shows an Android device's mirror (scrcpy) until its window closes: nil, or why it didn't open.
        var mirrorAndroid: (_ device: Device, _ title: String) async -> String? = {
            await AndroidMirror.show($0, title: $1)
        }
        /// Whether DeviceSquad may touch a device through its mirror (the Accessibility permission); ask: if not,
        /// ask for it.
        var canTouch: (_ ask: Bool) -> Bool = MirrorControl.allowed
        /// The mirror's window once it's open (by the device's name, and Device Hub's windows before it opened).
        var mirrorWindow: (_ deviceName: String, _ before: [CGWindowID]) async -> CGWindowID? = {
            await MirrorControl.window(of: $0, before: $1)
        }
        /// A swipe on the mirror, from one point to another as fractions of its window: nil when it swiped, else why not.
        var swipe: (_ window: CGWindowID, _ from: CGPoint, _ to: CGPoint) async -> String? = MirrorControl.swipe
        /// A tap on the mirror, at a point as fractions of its window: nil when it tapped, else why not.
        var tap: (_ window: CGWindowID, _ at: CGPoint) async -> String? = MirrorControl.tap
        /// Whether DeviceSquad's menu is open, and closing it: a swipe would land on it, and a click on Stop needs it
        /// left alone.
        var menuOpen: () -> Bool = { MainActor.assumeIsolated { menuWindow() != nil } }
        var closeMenu: () -> Void = { MainActor.assumeIsolated { if menuWindow() != nil { statusItemButton()?.performClick(nil) } } }
        /// Waits a while (the tests don't).
        var pause: (_ seconds: Double) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1e9)) }
    }

    /// The store the app made, for quitting: a recording going is saved first (AppDelegate).
    static weak var current: Store?

    static let pollEvery: UInt64 = 300
    private let defaults: UserDefaults
    /// This Mac's clipboard: what Paste and Open URL read.
    private let pasteboard: NSPasteboard
    /// Where screenshots and recordings are saved: where macOS saves screenshots, unless the tests say otherwise.
    private let folder: String?
    private let services: Services
    private var polling = false
    /// How long to wait before each try at the Android devices after launch or waking, in seconds: the Wi-Fi may not be
    /// back yet, and just after a restart the Mac is too busy for a phone to answer in time.
    static let reconnectAfter: [Double] = [0, 5, 15, 30, 60]
    /// Those tries, while they last; and which set of them is the latest: a new one replaces the one before.
    private(set) var reconnecting: Task<Void, Never>?
    private var reconnects = 0
    /// Connecting to Android devices now: whoever else wants to waits for the same answer, as a second `adb connect`
    /// would drop the first one's connection.
    private var connecting: Task<(devices: [Device]?, failed: Bool), Never>?
    /// Made-up devices for the README's screenshots (`--snapshot <dir> --demo`): it asks devicectl nothing.
    private var demo = false

    init(defaults: UserDefaults = .standard, pasteboard: NSPasteboard = .general, folder: String? = nil,
         services: Services = Services()) {
        self.defaults = defaults
        self.pasteboard = pasteboard
        self.folder = folder
        self.services = services
        showFiles = defaults.bool(forKey: "showFiles")
        devices = load([Device].self, "devices") ?? []
        lastHere = load([String: Date].self, "lastHere") ?? [:]
        nicknames = load([String: String].self, "nicknames") ?? [:]
        hidden = Set(load([String].self, "hidden") ?? [])
        compact = defaults.bool(forKey: "compact")
        Self.current = self
    }

    /// The devices the menu shows: the hidden ones too when the owner asks to see them.
    var shown: [Device] {
        devices.filter { showHidden || !hidden.contains($0.id) }
            .sorted { title($0).localizedCaseInsensitiveCompare(title($1)) == .orderedAscending }
    }

    func title(_ device: Device) -> String { nicknames[device.id] ?? device.name }

    /// When it was last on the network: now when it's here; else the later of when CoreDevice last connected to it
    /// and when this app last saw it here.
    func seen(_ device: Device, now: Date = Date()) -> Date? {
        if (device.here || onWiFi(device)) && listed { return now }
        return [device.lastConnection, lastHere[device.id]].compactMap { $0 }.max()
    }

    /// On this Mac's Wi-Fi, but Xcode can't reach it: it's stopped announcing itself to Xcode but still announces
    /// itself for syncing (WiFi). Plugging it in for a moment brings it back.
    func onWiFi(_ device: Device) -> Bool {
        listed && !device.here && device.trusted && device.wifiHost.map(wifiHosts.contains) == true
    }

    /// Asks every few minutes, the list only (it wakes no device), for "last seen". And connects to the Android devices
    /// again now and whenever the Mac wakes (`wakes` says when): restarting or sleeping drops their connections.
    func startPolling(wakes: NotificationCenter = NSWorkspace.shared.notificationCenter) {
        guard !polling else { return }
        polling = true
        reconnect(after: Self.reconnectAfter)
        _ = wakes.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reconnect(after: Self.reconnectAfter) }
        }
        Task {
            while true {
                try? await Task.sleep(nanoseconds: Self.pollEvery * 1_000_000_000)
                if !refreshing, let found = await list().devices {
                    take(found)
                    let hosts = await WiFi.hosts(wifiNames)
                    if !refreshing { take(wifi: hosts) }
                    if let android = await reconnected().devices, !refreshing { take(android: android) }
                    await turnOnAndroidWiFi()
                }
            }
        }
    }

    /// The names to look for on the Wi-Fi: those of the iPhones, iPads and watches that trust this Mac.
    private var wifiNames: Set<String> {
        Set(devices.filter { $0.trusted && !$0.android }.compactMap { $0.wifiHost?.lowercased() })
    }

    /// Every device, from devicectl and adb at once; and why devicectl couldn't say, if it couldn't. Then the devices
    /// are nil, unless an Android device is connected: that one still works, with the iPhones known before away.
    private func list() async -> (devices: [Device]?, problem: String?) {
        let saved = devices
        async let android = AndroidCtl.list(saved: saved.filter(\.android))
        switch await DeviceCtl.list() {
        case .success(let found):
            return (found + (await android), nil)
        case .failure(let error):
            let android = await android
            let connected = android.contains { $0.here || !$0.trusted }
            return (connected ? saved.filter { !$0.android }.map(\.gone) + android : nil,
                    "devicectl couldn't list the devices: \(error.reason)")
        }
    }

    /// force: even when the last answer is only seconds old (the refresh button); otherwise opening the menu again
    /// right away keeps what it has.
    func refresh(force: Bool = false) async {
        guard !refreshing, !demo else { return }
        if !force, let refreshed, Date().timeIntervalSince(refreshed) < 5 { return }
        refreshing = true
        checkingLocks = true
        listed = false
        defer { refreshing = false; checkingLocks = false }
        let names = wifiNames  // from the list as saved: the check doesn't wait for the new one
        let wifi = Task { await WiFi.hosts(names) }  // a few seconds, alongside the rest
        let found = await list()
        problem = found.problem
        guard let devices = found.devices else { return }
        take(devices)
        listed = true
        locked = [:]
        let here = self.devices.filter(\.here)
        // A clipboard keeps its last answer until the new one comes (half a second), so Copy doesn't flicker.
        deviceClipboards = deviceClipboards.filter { id, _ in here.contains { $0.id == id } }
        var asking = here.count  // lock answers to come: the spinners go once they're in, whatever the clipboards do
        if asking == 0 { checkingLocks = false }
        await withTaskGroup(of: Answer.self) { group in
            group.addTask { .wifi(await wifi.value) }
            group.addTask {
                let (devices, failed) = await self.reconnected()
                return .android(devices, failed: failed)
            }
            for device in here {
                group.addTask { .locked(device.id, await device.isLocked()) }
                // A watch has no clipboard, and Android doesn't let adb see one.
                if !device.watch && !device.android {
                    group.addTask { .clipboard(device.id, await DeviceCtl.clipboardInfo(udid: device.udid)) }
                }
            }
            for await answer in group {
                switch answer {
                case .locked(let id, let value):
                    if let value { locked[id] = value }
                    asking -= 1
                    if asking == 0 { checkingLocks = false }
                case .clipboard(let id, let clip):
                    deviceClipboards[id] = clip
                case .wifi(let hosts):
                    take(wifi: hosts)
                case .android(let found, let failed):
                    // It's there but didn't answer in time: more tries, without keeping the menu waiting.
                    if failed, reconnecting == nil { reconnect(after: Array(Self.reconnectAfter.dropFirst())) }
                    guard let found else { continue }
                    let before = Set(self.devices.filter(\.here).map(\.id))
                    take(android: found)
                    for device in found where device.here && !before.contains(device.id) {
                        asking += 1
                        checkingLocks = true
                        group.addTask { .locked(device.id, await device.isLocked()) }
                    }
                }
            }
        }
        await turnOnAndroidWiFi()
        refreshed = Date()
    }

    /// The Android devices again, once one that was away has been connected to on the Wi-Fi (nil when none was); and
    /// whether one that's announcing itself didn't connect.
    private func reconnected() async -> (devices: [Device]?, failed: Bool) {
        if let connecting { return await connecting.value }
        let android = devices.filter(\.android)
        let task = Task { () -> (devices: [Device]?, failed: Bool) in
            let (connected, failed) = await AndroidCtl.connect(android)
            return (connected ? await AndroidCtl.list(saved: android) : nil, failed)
        }
        connecting = task
        defer { connecting = nil }
        return await task.value
    }

    /// Looks for the Android devices after each of these waits (seconds), connecting to those that are away. Every
    /// time, even once they're all here: adb can take a while to notice that a connection died while the Mac slept.
    private func reconnect(after waits: [Double]) {
        reconnects += 1
        let mine = reconnects
        reconnecting = Task {
            for wait in waits {
                if wait > 0 { await services.pause(wait) }
                guard mine == reconnects else { return }
                await lookForAndroid()
            }
            if mine == reconnects { reconnecting = nil }
        }
    }

    /// One look, asking adb only. A refresh does all this itself, so it's left to one that's going.
    private func lookForAndroid() async {
        let saved = devices.filter(\.android)
        guard !saved.isEmpty, !refreshing, !demo else { return }
        let found = await AndroidCtl.list(saved: saved)
        guard !refreshing else { return }
        take(android: found)
        guard let back = await reconnected().devices, !refreshing else { return }
        let before = Set(devices.filter(\.here).map(\.id))
        take(android: back)
        for device in back where device.here && !before.contains(device.id) {
            if let value = await device.isLocked() { locked[device.id] = value }
        }
    }

    private func take(android found: [Device]) { take(devices.filter { !$0.android } + found) }

    /// Gets each Android device on a cable ready to be used without it. Once on each network
    /// while it's plugged in: its owner may say no, or turn it off; and Android turns it off when it changes network.
    private func turnOnAndroidWiFi() async {
        let cabled = devices.filter { $0.android && $0.here && $0.cable }
        wifiTurnedOn = wifiTurnedOn.filter { id, _ in cabled.contains { $0.id == id } }
        for device in cabled {
            guard let network = await AndroidCtl.network(serial: device.udid), wifiTurnedOn[device.id] != network else { continue }
            if await AndroidCtl.turnOnWiFi(serial: device.udid) { wifiTurnedOn[device.id] = network }
        }
    }

    /// What a device answered while refreshing.
    private enum Answer {
        case locked(String, Bool?)
        case clipboard(String, Clip?)
        case wifi(Set<String>)
        case android([Device]?, failed: Bool)
    }

    /// A listing: the devices now, and when each one that's here was seen.
    private func take(_ found: [Device]) {
        // devicectl leaves out the model of a device that no longer trusts this Mac: the one it had before stays.
        // (Its OS version too.)
        let before = Dictionary(devices.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let found = found.map { d in
            Device(id: d.id, udid: d.udid, name: d.name, model: d.model ?? before[d.id]?.model, here: d.here,
                   cable: d.cable, lastConnection: d.lastConnection, trusted: d.trusted, kind: d.kind,
                   osVersion: d.osVersion ?? before[d.id]?.osVersion, wifiHost: d.wifiHost ?? before[d.id]?.wifiHost)
        }
        devices = found
        for device in found where device.here { lastHere[device.id] = Date() }
        save(found, "devices")
        save(lastHere, "lastHere")
    }

    /// The devices on the Wi-Fi: one Xcode can't reach that's there was seen now.
    private func take(wifi hosts: Set<String>) {
        wifiHosts = hosts
        let now = Date()
        let there = devices.filter(onWiFi)
        guard !there.isEmpty else { return }
        for device in there { lastHere[device.id] = now }
        save(lastHere, "lastHere")
    }

    /// Shows made-up devices, as if every answer were in, and stops asking devicectl: for the README's screenshots.
    /// recordingSince: one of them is being recorded, and a screenshot of another was just saved.
    func showDemo(recordingSince: Date? = nil) {
        demo = true
        let now = Date()
        func device(_ id: String, _ name: String, _ model: String, here: Bool = false, cable: Bool = false,
                    hoursAgo: Double = 0, kind: String? = nil) -> Device {
            Device(id: id, udid: id, name: name, model: model, here: here, cable: cable,
                   lastConnection: now.addingTimeInterval(-hoursAgo * 3600), kind: kind)
        }
        devices = [
            device("1", "iPhone", "iPhone 17 Pro", here: true),
            device("2", "Design iPad", "iPad Pro 13-inch (M5)", here: true, cable: true),
            device("3", "Test iPhone SE", "iPhone SE (3rd generation)", hoursAgo: 3),
            device("4", "Beta iPhone", "iPhone 16", here: true),
            device("5", "Old iPad", "iPad Air (5th generation)", hoursAgo: 24 * 6),
            device("6", "Test Pixel", "Google Pixel 9", here: true, cable: true, kind: "android"),
        ]
        nicknames = ["1": "QA iPhone"]
        locked = ["1": true, "2": true, "4": false]
        canPaste = true
        clipboardLink = URL(string: "https://www.apple.com/iphone/")
        clipboardPreview = "“https://www.apple.com/iphone/”"
        listed = true
        refreshed = now
        if let recordingSince {
            recording = ["1": .recording(since: recordingSince)]
            outcome = Outcome(path: "/tmp/" + Self.captureName(for: "Beta iPhone", at: now, ext: "png"))
        }
    }

    func rename(_ device: Device, to name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        nicknames[device.id] = name.isEmpty || name == device.name ? nil : name
        save(nicknames, "nicknames")
    }

    func setHidden(_ device: Device, _ hide: Bool) {
        if hide { hidden.insert(device.id) } else { hidden.remove(device.id) }
        save(Array(hidden), "hidden")
    }

    /// A screenshot of a device's screen, saved where macOS saves screenshots, then opened if showFiles.
    func screenshot(_ device: Device) async {
        guard !shooting.contains(device.id) else { return }
        shooting.insert(device.id)
        defer { shooting.remove(device.id) }
        let path = takePaths(for: title(device), ext: "png")[0]
        defer { releasePaths([path]) }
        if let error = await device.screenshot(to: path) {
            outcome = Outcome(error: "\(title(device))'s screenshot: \(error)")
            return
        }
        outcome = Outcome(path: path)
        if showFiles { _ = services.open(URL(fileURLWithPath: path)) }
    }

    /// Copy: the device's clipboard onto this Mac's. Paste: this Mac's clipboard onto the device's. Every item and type
    /// goes (text, links, images), replacing what the other side had.
    func clipboard(_ device: Device, _ direction: DeviceCtl.Clipboard) async {
        guard !clipping.contains(device.id) else { return }
        let name = title(device)
        readClipboard()
        if direction == .toDevice && !canPaste {
            outcome = Outcome(error: "Nothing on this Mac's clipboard can go to \(name): copy text, a link or an image first")
            return
        }
        clipping.insert(device.id)
        defer { clipping.remove(device.id) }
        switch await DeviceCtl.clipboard(direction, udid: device.udid) {
        case .failure(let error):
            let verb = direction == .fromDevice ? "copy \(name)'s clipboard" : "paste onto \(name)"
            outcome = Outcome(error: "Couldn't \(verb): \(error.reason)")
        case .success(let clip) where clip.items == 0:
            if direction == .fromDevice { deviceClipboards[device.id] = clip }
            outcome = Outcome(error: direction == .fromDevice ? "\(name)'s clipboard is empty"
                                                              : "Nothing on this Mac's clipboard could go to \(name)")
        case .success(let clip):
            deviceClipboards[device.id] = clip  // what it has now, either way
            outcome = Outcome(note: direction == .fromDevice ? "Copied \(clip.what) from \(name)'s clipboard to this Mac's"
                                                             : "Pasted \(clip.what) onto \(name)'s clipboard")
        }
    }

    /// Opens the link on this Mac's clipboard on a device: a web page in Safari, or an app's own link (myapp://…) in
    /// that app. A locked device asks for its passcode first, and the link opens once it's unlocked.
    func openLink(_ device: Device) async {
        guard !opening.contains(device.id) else { return }
        let name = title(device)
        readClipboard()
        guard let url = clipboardLink else {
            outcome = Outcome(error: "There's no link on this Mac's clipboard: copy one first")
            return
        }
        // An Android device opens it behind its lock screen, without asking for the PIN.
        let behindLock = device.android && locked[device.id] == true
        let wasLocked = !device.android && locked[device.id] == true
        outcome = wasLocked ? Outcome(note: "Unlock \(name) to open \(Self.shortLink(url))", symbol: "lock") : nil
        opening.insert(device.id)
        defer { opening.remove(device.id) }
        if let error = await device.open(url) {
            let why = wasLocked && error.hasPrefix("it's not answering") ? "it wasn't unlocked in time" : error
            outcome = Outcome(error: "Couldn't open \(Self.shortLink(url)) on \(name): \(why)")
            return
        }
        if wasLocked { locked[device.id] = false }  // it had to be unlocked to open
        outcome = Outcome(note: "Opened \(Self.shortLink(url)) on \(name)" + (behindLock ? ": unlock it to see it" : ""),
                          symbol: "link")
    }

    /// Reads this Mac's clipboard into canPaste and clipboardLink, when it has changed since the last read (cheap
    /// enough to ask every second). The demo keeps what it set.
    func readClipboard() {
        guard !demo, pasteboard.changeCount != clipboardChange else { return }
        clipboardChange = pasteboard.changeCount
        let items = (pasteboard.pasteboardItems ?? []).map { $0.types.map(\.rawValue) }
        canPaste = Self.pasteable(items)
        clipboardLink = Self.link(items, url: pasteboard.string(forType: .URL), text: pasteboard.string(forType: .string))
        clipboardPreview = canPaste ? Self.preview(items, text: pasteboard.string(forType: .string)
                                                       ?? pasteboard.string(forType: .URL),
                                                   imageData: { self.pasteboard.data(forType: NSPasteboard.PasteboardType($0)) })
                                    : nil
    }

    /// What a clipboard holding these items would paste, by the first item's first type a device takes: its text
    /// ("“hello there”", one line, cut short), "an image (PNG, 1200 × 800)", "a PDF". With several items, how many
    /// and the first. imageData reads an image type's data, for its size (read from its header, not decoded).
    nonisolated static func preview(_ items: [[String]], text: String?, imageData: (String) -> Data? = { _ in nil })
        -> String? {
        guard let first = items.first(where: { pasteable([$0]) }) else { return nil }
        let kinds = first.compactMap { type in UTType(type).map { (type, $0) } }
        guard let (type, kind) = kinds.first(where: { _, kind in
            [UTType.text, .url, .image, .pdf].contains { kind.conforms(to: $0) }
        }) else { return nil }
        let what: String
        if kind.conforms(to: .image) {
            let name = kind.preferredFilenameExtension?.uppercased() ?? "image"
            if let data = imageData(type), let size = imageSize(data) {
                what = "an image (\(name), \(size.width) × \(size.height))"
            } else {
                what = "an image (\(name))"
            }
        } else if kind.conforms(to: .pdf) {
            what = "a PDF"
        } else if let text, let quoted = quote(text) {
            what = quoted
        } else {
            what = kind.conforms(to: .url) ? "a link" : "text"
        }
        let count = items.filter { pasteable([$0]) }.count
        return count > 1 ? "\(count) items, the first: \(what)" : what
    }

    /// Some text as a tooltip shows it: quoted, on one line, at most 120 characters, with how many lines it has.
    nonisolated static func quote(_ text: String) -> String? {
        let lines = text.split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) }
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !line.isEmpty else { return nil }
        let short = line.count > 120 ? String(line.prefix(119)) + "…" : line
        return lines.count > 1 ? "“\(short)” (\(lines.count) lines)" : "“\(short)”"
    }

    /// An image's size in pixels, from its header.
    nonisolated static func imageSize(_ data: Data) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (width, height)
    }

    /// What kind of link it is, for Open URL's tooltip: what opening it on the device does.
    nonisolated static func linkKind(_ url: URL) -> String {
        switch url.scheme?.lowercased() {
        case "http", "https": return "a web page, in its browser"
        case "mailto": return "a new email, in Mail"
        case "tel": return "a call to that number (it asks first)"
        case "sms": return "a new message, in Messages"
        case "facetime", "facetime-audio": return "a FaceTime call (it asks first)"
        case let scheme?: return "a \(scheme): link, in the app that opens those"
        case nil: return "a link"
        }
    }

    /// Whether a clipboard holding these items (each one's types, as UTIs) has something a device can take: text
    /// (plain, rich, HTML), a link, an image or a PDF. Not files copied in Finder: those are references to files on
    /// this Mac (with only their names and icons as text and images), which mean nothing on the device.
    nonisolated static func pasteable(_ items: [[String]]) -> Bool {
        items.contains { types in
            let kinds = types.compactMap { UTType($0) }
            guard !kinds.contains(where: { $0.conforms(to: .fileURL) }) else { return false }
            return kinds.contains { kind in [UTType.text, .url, .image, .pdf].contains { kind.conforms(to: $0) } }
        }
    }

    /// The link on a clipboard holding these items, from its URL or else its text: nil when it holds files copied in
    /// Finder, whose text is their names ("notes.txt" isn't a web address), or when its text isn't a link.
    nonisolated static func link(_ items: [[String]], url: String?, text: String?) -> URL? {
        guard !items.isEmpty, !items.contains(where: { $0.contains(UTType.fileURL.identifier) }) else { return nil }
        return link(from: url) ?? link(from: text)
    }

    /// The link in some copied text: a URL with a scheme ("https://…", "myapp://…"), or a bare web address
    /// ("apple.com/iphone") taken as https. Nil for anything else: words, several lines, a file.
    nonisolated static func link(from text: String?) -> URL? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
              !text.contains(where: \.isWhitespace) else { return nil }
        if let url = URL(string: text), let scheme = url.scheme, scheme != "file",
           text.contains(":/") || ["mailto", "tel", "sms", "facetime"].contains(scheme.lowercased()) {
            return url
        }
        let host = text.split(separator: "/").first.map(String.init) ?? ""
        let ending = host.split(separator: ".", omittingEmptySubsequences: false).last ?? ""
        guard host.contains("."), !host.hasPrefix("."), ending.count >= 2, ending.allSatisfy(\.isLetter),
              !text.contains(":"), let url = URL(string: "https://" + text), url.host != nil else { return nil }
        return url
    }

    /// "apple.com/iphone", "myapp://settings": the link as the menu line shows it.
    nonisolated static func shortLink(_ url: URL) -> String {
        var text = url.absoluteString
        for prefix in ["https://", "http://"] where text.hasPrefix(prefix) { text.removeFirst(prefix.count) }
        if text.hasPrefix("www.") { text.removeFirst(4) }
        if text.hasSuffix("/") { text.removeLast() }
        return text.count > 50 ? String(text.prefix(49)) + "…" : text
    }

    /// The whole link, as Open URL's tooltip shows it: cut short only past 300 characters.
    nonisolated static func longLink(_ url: URL) -> String {
        let text = url.absoluteString
        return text.count > 300 ? String(text.prefix(299)) + "…" : text
    }

    /// A live view of a device's screen, with Home, Screenshot and Rotate: Xcode's Device Hub opened on it. Whether
    /// it opened. An Android device's is scrcpy, which opens in a moment.
    @discardableResult
    func mirror(_ device: Device) -> Bool {
        if device.android {
            Task { await mirrorAndroid(device) }
            return true
        }
        guard let url = Self.mirrorURL(for: device), services.canOpen(url) else {
            outcome = Outcome(error: "Mirroring needs Xcode's Device Hub, which isn't installed")
            return false
        }
        outcome = nil
        return services.open(url)
    }

    /// An Android device's mirror, until its window closes.
    func mirrorAndroid(_ device: Device) async {
        outcome = nil
        if let error = await services.mirrorAndroid(device, title(device)) {
            outcome = Outcome(error: "Couldn't mirror \(title(device)): \(error)")
        }
    }

    /// Starts recording a device's screen until stopRecording: an Android device records its own screen; else its mirror in Device Hub, since a real iPhone's screen
    /// can't be recorded directly (devicectl's screen-record and Device Hub's Record Screen are for Simulators).
    func startRecording(_ device: Device) async {
        guard recording[device.id] == nil else { return }
        var before: [CGWindowID] = []
        if !device.android {
            guard #available(macOS 15.0, *) else {
                outcome = Outcome(error: "Recording needs macOS 15 or later")
                return
            }
            before = services.deviceHubWindows()
            guard mirror(device) else { return }
        }
        recording[device.id] = .starting
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("devicesquad-\(UUID().uuidString).mp4")
        let recorder: MirrorRecording
        do {
            // The mirror window is titled with the device's own name ("Big Phone – iOS 27.2.1"), not a nickname.
            recorder = device.android ? try await services.recordAndroid(device, url)
                                      : try await services.record(device.name, before, url)
        } catch {
            recording[device.id] = nil
            outcome = Outcome(error: device.android ? "Couldn't record \(title(device)): \(error.localizedDescription)"
                                                    : error.localizedDescription)
            return
        }
        recorder.stoppedByItself = { [weak self] _ in Task { await self?.stopRecording(device) } }
        recorders[device.id] = recorder
        recording[device.id] = .recording(since: Date())
        outcome = nil
    }

    /// Stops a recording and saves it where macOS saves screenshots, then opens it if showFiles.
    func stopRecording(_ device: Device) async {
        guard case .recording(let since) = recording[device.id], let recorder = recorders[device.id] else { return }
        recording[device.id] = .saving
        defer {
            recording[device.id] = nil
            recorders[device.id] = nil
        }
        do {
            try await recorder.stop()
        } catch {
            outcome = Outcome(error: "\(title(device))'s recording didn't save: \(error.localizedDescription)")
            return
        }
        let path = takePaths(for: title(device), at: since, ext: "mp4")[0]
        defer { releasePaths([path]) }
        let saved = URL(fileURLWithPath: path)
        do {
            try FileManager.default.moveItem(at: recorder.url, to: saved)
            outcome = Outcome(path: saved.path, warning: recorder.note)
            if showFiles { _ = services.open(saved) }
        } catch {
            // The video stays where it was recorded: say where, when there is one.
            let kept = FileManager.default.fileExists(atPath: recorder.url.path)
                ? "\nThe video is at \(recorder.url.path)" : ""
            outcome = Outcome(error: "\(title(device))'s recording didn't save: \(error.localizedDescription)\(kept)")
        }
    }

    /// Most screenshots a long screenshot takes: about 30 screens of page, a third of a screen each.
    static let longShotFrames = 100
    /// Where Long Shot swipes on the mirror's window (fractions of it, top left 0, 0): up the middle of the screen,
    /// clear of the title bar above and the home indicator below. 16% of the window scrolls the page about 30% of
    /// the screen (iPhone 17; Safari can go half as far again), so each screenshot overlaps the one before by much
    /// more than half, and each adds only a band across the middle of the screen, clear of notifications and of bars
    /// at the top and bottom.
    static let swipeFrom = CGPoint(x: 0.5, y: 0.62)
    static let swipeTo = CGPoint(x: 0.5, y: 0.46)
    /// The status bar on the mirror's window, left of the Dynamic Island, by the clock: tapping it scrolls to the top.
    static let statusBar = CGPoint(x: 0.25, y: 0.1)

    /// A long screenshot of what's on a device's screen, top to bottom, with no hands on the device: its mirror in
    /// Device Hub (which lets this Mac control it), the page scrolled to the top, then a screenshot and a swipe up at
    /// a time until the page stops moving (or stopLongShot), stitched into one tall picture saved where macOS saves
    /// screenshots. Each touch moves the pointer to the mirror for a moment (Device Hub takes only events as if from
    /// the mouse), so the menu is closed first, and opening it again pauses the scrolling (to click Stop). An Android
    /// device takes its swipes from adb, with no mirror, permission or pointer; nothing takes every page to its top
    /// there, so it starts from where the page is.
    func longShot(_ device: Device) async {
        guard longShots[device.id] == nil else { return }
        let name = title(device)
        guard device.android || services.canTouch(true) else {
            outcome = Outcome(error: "To scroll \(name), DeviceSquad needs the Accessibility permission: turn it on in System Settings › Privacy & Security › Accessibility, then click Long Shot again (if it's on already, quit and reopen DeviceSquad)")
            return
        }
        longShots[device.id] = .starting
        defer { longShots[device.id] = nil }
        outcome = nil
        var mirrorWindow: CGWindowID?
        if !device.android {
            let before = services.deviceHubWindows()
            guard mirror(device) else { return }
            // The mirror window is titled with the device's own name, not a nickname.
            guard let window = await services.mirrorWindow(device.name, before) else {
                outcome = Outcome(error: "Device Hub's mirror of \(name) didn't open")
                return
            }
            mirrorWindow = window
            services.closeMenu()
            await services.pause(2)  // the mirror takes a moment to start showing the screen
            if let why = await services.tap(window, Self.statusBar) {
                outcome = Outcome(error: "Couldn't scroll \(name): \(why)")
                return
            }
            // iOS shows a "viewed remotely from Mac" banner over the top of the screen as the mirror starts: the
            // first screenshot, the top of the picture, waits for it to go.
            await services.pause(4)
        }

        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("devicesquad-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        var frames: [String] = []
        var last: Stitch.Rows?
        var stopped: String?  // why it stopped before the end of the page
        var count = 0  // screenshots taken, kept or not: each one's file name
        func shoot() async -> Result<(path: String, rows: Stitch.Rows), DeviceError> {
            let path = scratch.appendingPathComponent("\(count).png").path
            count += 1
            if let error = await device.screenshot(to: path) {
                return .failure(DeviceError(code: 1, output: error))
            }
            guard let rows = await Task.detached(operation: { Stitch.rows(at: path) }).value else {
                return .failure(DeviceError(code: 1, output: "its screenshot couldn't be read"))
            }
            screenSize = CGSize(width: rows.width, height: rows.height)
            return .success((path, rows))
        }
        var screenSize = CGSize.zero  // the last screenshot's
        func swipe() async -> String? {
            if let mirrorWindow { return await services.swipe(mirrorWindow, Self.swipeFrom, Self.swipeTo) }
            return await AndroidCtl.swipe(from: Self.swipeFrom, to: Self.swipeTo, size: screenSize, serial: device.udid)
        }
        // The next swipe, once the menu's closed (it's open to click Stop, and in the way of a mirror's swipe): false
        // when it's stopped, or can't swipe.
        func advance() async -> Bool {
            while mirrorWindow != nil, services.menuOpen(), case .scrolling = longShots[device.id] { await services.pause(0.3) }
            guard case .scrolling = longShots[device.id] else { return false }
            if let why = await swipe() {
                stopped = why
                return false
            }
            await services.pause(0.8)  // the page settles (its scroll bar may still show: the stitching takes it out)
            return true
        }
        var kept: [Stitch.Rows] = []  // every screenshot kept, to spot the page going back up
        // The page went back up (it reloaded, say): the screenshots taken since, swiping on until one lines up below
        // the last one kept.
        var catchingUp: [Stitch.Rows]?
        longShots[device.id] = .scrolling(frames: 0)
        scrolling: while case .scrolling = longShots[device.id], frames.count < Self.longShotFrames {
            var shot: (path: String, rows: Stitch.Rows)
            switch await shoot() {
            case .failure(let error):
                if frames.isEmpty {
                    outcome = Outcome(error: "\(name)'s long screenshot: \(error.output)")
                    return
                }
                stopped = error.output
                break scrolling  // stitch what it has
            case .success(let taken):
                shot = taken
            }
            if let last, var since = catchingUp {
                if Stitch.linesUp(last, shot.rows) {
                    longShotLog.notice("screenshot \(count - 1, privacy: .public): back where it was")
                    catchingUp = nil
                } else {
                    let stuck = since.last.map { Stitch.same($0, shot.rows) } ?? false
                    guard !stuck, since.count < kept.count * 3 + 5 else {
                        stopped = "the page went back to the top and didn't come back to where it was"
                        break
                    }
                    since.append(shot.rows)
                    catchingUp = since
                    guard await advance() else { break }
                    continue
                }
            } else if let last {
                if Stitch.same(last, shot.rows) { break }  // the swipe didn't scroll it: the end of the page
                Self.logMatch("screenshot \(count - 1)", last, shot.rows)
                if !Stitch.linesUp(last, shot.rows) {
                    // Something in the way, like a notification sliding in: look again in a moment. (Not from further
                    // back up: in Safari that brings its toolbars back, and the next screenshot is further off still.)
                    await services.pause(1.5)
                    if case .success(let again) = await shoot() {
                        Self.logMatch("screenshot \(count - 1), taken again", last, again.rows)
                        if Stitch.linesUp(last, again.rows) { shot = again }
                    }
                }
                if !Stitch.linesUp(last, shot.rows) {
                    let seen = kept, rows = shot.rows
                    if await Task.detached(operation: { Self.wentBack(rows, seen: seen) }).value {
                        // The page is back above what's been taken already (some pages reload every few minutes,
                        // which takes them back to the top): swipe on, keeping nothing, until it's back where it
                        // was. Failing that, it's joined with a gap.
                        longShotLog.notice("screenshot \(count - 1, privacy: .public): the page went back up")
                        catchingUp = [rows]
                        guard await advance() else { break }
                        continue
                    }
                }
            }
            frames.append(shot.path)
            kept.append(shot.rows)
            last = shot.rows
            guard case .scrolling = longShots[device.id] else { break }
            longShots[device.id] = .scrolling(frames: frames.count)
            guard await advance() else { break }
        }
        longShots[device.id] = .saving
        // Two pictures: the page in one tall column, and the same cut into screen-sized pages side by side.
        let paths = takePaths(for: name, suffixes: ["-tall", "-wide"], ext: "png")
        defer { releasePaths(paths) }
        let (tallPath, widePath) = (paths[0], paths[1])
        let (shots, screen) = (frames, last?.height ?? 0)
        let made = await Task.detached { () -> (plan: Stitch.Plan, wide: Bool)? in
            guard let (tall, plan) = Stitch.tall(shots), Stitch.write(tall, to: tallPath) else { return nil }
            let wide = Repage.wide(tall, screen: screen).map { Stitch.write($0, to: widePath) } ?? false
            return (plan, wide)
        }.value
        guard let made else {
            outcome = Outcome(error: "\(name)'s long screenshot couldn't be put together")
            return
        }
        if defaults.bool(forKey: "keepLongShotFrames") {
            // A hidden setting, for looking into a long screenshot that came out wrong: every screenshot it took,
            // in order (`defaults write local.devicesquad keepLongShotFrames -bool true`).
            let kept = tallPath.dropLast("-tall.png".count) + "-frames"
            try? FileManager.default.copyItem(atPath: scratch.path, toPath: String(kept))
        }
        let saved = [tallPath] + (made.wide ? [widePath] : [])
        outcome = Outcome(path: tallPath, others: Array(saved.dropFirst()),
                          warning: Self.longShotNote(frames: frames.count, gaps: made.plan.gaps, name: name,
                                                     stopped: stopped))
        if showFiles { saved.forEach { _ = services.open(URL(fileURLWithPath: $0)) } }
    }

    /// Whether a screenshot shows a part of the page above the last one kept (`seen`, in order): the same as, or
    /// below, one kept before it, or above the last.
    nonisolated static func wentBack(_ rows: Stitch.Rows, seen: [Stitch.Rows]) -> Bool {
        guard let last = seen.last else { return false }
        if Stitch.linesUp(rows, last) { return true }
        return seen.dropLast().contains { Stitch.same($0, rows) || Stitch.linesUp($0, rows) }
    }

    /// Logs how a screenshot lined up with the one before.
    nonisolated static func logMatch(_ what: String, _ last: Stitch.Rows, _ rows: Stitch.Rows) {
        if let (shift, missed) = Stitch.bestMatch(last, rows) {
            longShotLog.notice("\(what, privacy: .public): best \(shift) rows down, \(Int(missed * 100))% of rows differ\(missed <= Stitch.misses ? "" : ": doesn't line up", privacy: .public)")
        } else {
            longShotLog.notice("\(what, privacy: .public): no overlap at all")
        }
    }

    /// Stops a long screenshot and stitches what it has.
    func stopLongShot(_ device: Device) {
        if case .scrolling = longShots[device.id] { longShots[device.id] = .saving }
    }

    /// What the menu says under a long screenshot that went wrong in part: nil when it's whole.
    nonisolated static func longShotNote(frames: Int, gaps: Int, name: String, stopped: String? = nil) -> String? {
        if let stopped { return "It stopped before the end of the page: \(stopped)" }
        if frames == 1 { return "\(name) didn't scroll, so it's one screen: is the page longer than the screen?" }
        if gaps > 0 { return "Saved with \(gaps == 1 ? "a gap" : "\(gaps) gaps"): part of the page changed as it scrolled" }
        return nil
    }

    /// Saves every recording going (when the app quits).
    func stopAllRecordings() async {
        for device in devices where recording[device.id] != nil {
            await stopRecording(device)
        }
    }

    /// Records the mirror window in Device Hub with ScreenCaptureKit: the real Services.record.
    nonisolated static func recordMirror(of deviceName: String, before: [CGWindowID],
                                         to url: URL) async throws -> MirrorRecording {
        guard #available(macOS 15.0, *) else { throw CocoaError(.featureUnsupported) }
        let recorder = MirrorRecorder(url: url)
        try await recorder.start(window: MirrorRecorder.window(of: deviceName, before: before))
        return recorder
    }

    nonisolated static func mirrorURL(for device: Device) -> URL? { URL(string: "devices://device/open?id=\(device.id)") }

    /// "<folder>/<Name> 2026-12-01 at 13.04.05<suffix>.<ext>". Screenshots and recordings both go there.
    nonisolated static func capturePath(for name: String, at date: Date = Date(), suffix: String = "", ext: String,
                                        in folder: String) -> String {
        folder + "/" + captureName(for: name, at: date, suffix: suffix, ext: ext)
    }

    /// Where to save one capture's files (one for each suffix: a long screenshot has two): their usual names, or, when
    /// any of those is there already or another capture under way is going to write it, all with the same counter, as
    /// macOS numbers its screenshots ("… 13.04.05 (2).png"). They're this capture's until releasePaths.
    func takePaths(for name: String, at date: Date = Date(), suffixes: [String] = [""], ext: String) -> [String] {
        let place = folder ?? Self.captureFolder()
        var number = 1
        while true {
            let counter = number == 1 ? "" : " (\(number))"
            let paths = suffixes.map {
                Self.capturePath(for: name, at: date, suffix: counter + $0, ext: ext, in: place)
            }
            if paths.allSatisfy({ !takenPaths.contains($0.lowercased()) && !FileManager.default.fileExists(atPath: $0) }) {
                takenPaths.formUnion(paths.map { $0.lowercased() })
                return paths
            }
            number += 1
        }
    }

    func releasePaths(_ paths: [String]) {
        takenPaths.subtract(paths.map { $0.lowercased() })
    }

    /// "Saved QA iPhone 2026-12-01 at 13.04.05.png"; for files saved together, the first's name and what each of the
    /// others ends with instead: "Saved QA iPhone 2026-12-01 at 13.04.05-tall.png and -wide.png".
    nonisolated static func savedText(_ paths: [String]) -> String {
        savedParts(paths).map(\.text).joined()
    }

    /// savedText in pieces: each file's name (or ending) with its path, and the words between with none.
    nonisolated static func savedParts(_ paths: [String]) -> [(text: String, path: String?)] {
        let names = paths.map { URL(fileURLWithPath: $0).lastPathComponent }
        guard let first = names.first else { return [] }
        var parts: [(text: String, path: String?)] = [("Saved ", nil), (first, paths[0])]
        var shared = names.dropFirst().reduce(first) { String($0.commonPrefix(with: $1)) }
        // Back to the last "-" or space, so each ending is a whole word ("-wide.png", not "ide.png").
        if let stop = shared.lastIndex(where: { $0 == "-" || $0 == " " }) { shared = String(shared[..<stop]) }
        for (name, path) in zip(names, paths).dropFirst() {
            parts += [(" and ", nil), (String(name.dropFirst(shared.count)), path)]
        }
        return parts
    }

    /// Opens a saved file: a picture in Preview, anything else (a recording) in the app that opens it.
    nonisolated static func openSaved(_ url: URL) {
        let isImage = UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) ?? false
        guard isImage, let preview = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Preview")
        else { NSWorkspace.shared.open(url); return }
        NSWorkspace.shared.open([url], withApplicationAt: preview, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Where macOS saves screenshots: its screencapture location when that's set and is a folder, else the Desktop.
    nonisolated static func captureFolder(
        setting: String? = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location")
    ) -> String {
        var isDirectory: ObjCBool = false
        return setting.map { NSString(string: $0).expandingTildeInPath }.flatMap {
            FileManager.default.fileExists(atPath: $0, isDirectory: &isDirectory) && isDirectory.boolValue ? $0 : nil
        } ?? NSString(string: "~/Desktop").expandingTildeInPath
    }

    nonisolated static func captureName(for name: String, at date: Date, suffix: String = "", ext: String) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return "\(safe) \(format.string(from: date))\(suffix).\(ext)"
    }

    private func load<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }
}
