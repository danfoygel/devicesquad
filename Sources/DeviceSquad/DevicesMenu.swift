import AppKit
import SwiftUI

/// The menubar window: every paired iPhone, iPad and Apple Watch at once, then, as the answers come, how Xcode reaches it (Wi-Fi or
/// a cable) or that it can't, whether its screen is locked (a lock), when it was last seen, and for each one that's
/// here a screenshot, a recording of its mirror, a live mirror of its screen, its clipboard copied to or from this
/// Mac's, or the link on this Mac's clipboard opened on it (Copy is greyed out while the device's clipboard is empty,
/// and Paste and Open URL until this Mac's clipboard has something for them). A watch has no Copy or Paste, and only
/// Screenshot works on it, with Mirror and Record too on watchOS 27 or later.
/// Right-click a device to rename or hide it. Compact (at the bottom) shows the buttons' icons without their titles. It
/// asks again each time it opens.
struct DevicesMenu: View {
    @EnvironmentObject var store: Store

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if store.shown.isEmpty {
                // With no table, the title has a row of its own; otherwise it's the table's header row.
                header
                Divider()
                if store.problem != nil {
                    problemText
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .wrapsToMenuWidth()
                }
                Text(emptyText)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: 392, alignment: .leading)  // with no table, this sets the menu's width
                    .padding(14)
            } else {
                // At its natural width: the menubar window takes the content's narrowest width, so a table that
                // could shrink would be squeezed, its names and buttons cut short.
                table.fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 14).padding(.vertical, 10)
            }
            if let outcome = store.outcome {
                OutcomeLine(outcome: outcome)
                    .padding(.horizontal, 14).padding(.bottom, 10)
                    .wrapsToMenuWidth()
            }
            Divider()
            footer
        }
        // No set width: as wide as the table (or the empty message) needs, so no column takes spare width, and the
        // other messages wrap to that.
        .task { store.readClipboard(); await store.refresh() }  // the first opening, before the watcher below is in its window
        .background(MenuOpened { store.readClipboard(); Task { await store.refresh() } })
        // Paste and Open URL follow what's on this Mac's clipboard (a Copy from a device changes it too).
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in store.readClipboard() }
        .background(WindowAnchor())
        .background(ClosesOnOutsideClick())
    }

    private var emptyText: String { Self.emptyText(store) }

    /// What the menu says when it lists no device.
    static func emptyText(_ store: Store) -> String {
        if store.refreshing && store.devices.isEmpty { return "Looking for devices…" }
        if !store.devices.isEmpty { return "Every device is hidden." }
        return "No iPhone, iPad or Apple Watch is paired with this Mac. Pair one in Xcode (its Devices window, or Device Hub). For an Android phone, turn on USB debugging and plug it in (this Mac needs adb)."
    }

    private var header: some View {
        HStack {
            Text("Devices").font(.headline)
            Spacer()
            refreshControls
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    @ViewBuilder private var problemText: some View {
        if let problem = store.problem {
            Text(problem)
                .font(.callout)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// When the devices were last asked, and a button to ask them again.
    private var refreshControls: some View {
        HStack {
            if store.refreshing {
                ProgressView().controlSize(.small)
            } else if store.refreshed != nil {
                Text("Updated \(Format.ago(store.refreshed))").font(.caption).foregroundStyle(.secondary)
            }
            Button {
                Task { await store.refresh(force: true) }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .disabled(store.refreshing)
            .help("Ask the devices again (it asks each time the menu opens)")
        }
    }

    private var table: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                // The title, the column header and the refresh button, all in one row.
                GridRow(alignment: .firstTextBaseline) {
                    Group {
                        Text("Devices")
                        Text("Last seen")
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    refreshControls.frame(maxWidth: .infinity, alignment: .trailing)
                }
                Divider().gridCellUnsizedAxes(.horizontal)
                if store.problem != nil {
                    // Across the whole table, wrapping to its width rather than widening it.
                    problemText
                        .gridCellColumns(3)
                        .gridCellUnsizedAxes(.horizontal)
                }
                ForEach(store.shown) { device in
                    DeviceRow(device: device, now: context.date)
                }
            }
        }
    }

    private var footer: some View {
        HStack {
            LoginToggle()
            Toggle("Show files", isOn: $store.showFiles)
                .toggleStyle(.checkbox)
                .help("Open each screenshot and recording once it's saved")
            Toggle("Compact", isOn: $store.compact)
                .toggleStyle(.checkbox)
                .help("Show the buttons' icons without their titles")
            if !store.hidden.isEmpty {
                Toggle("Show hidden (\(store.hidden.count))", isOn: $store.showHidden)
                    .toggleStyle(.checkbox)
            }
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
        // The same size as the table's column header.
        .font(.caption)
        .controlSize(.small)
        .padding(.horizontal, 14).padding(.vertical, 8)
    }
}

private extension View {
    /// Takes whatever width the menu has without asking for any, so a long message wraps instead of widening the menu.
    func wrapsToMenuWidth() -> some View {
        frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .leading)
    }
}

/// A device's row apart from its looks: whether it's here, whether it's locked, and for each button whether it can be
/// clicked now and what hovering over it says. The menu's rules, where the tests can reach them.
@MainActor
struct DeviceRowState {
    /// A button: whether it can be clicked, whether it's busy (a spinner instead of its icon), and its help.
    struct Control: Equatable {
        var enabled: Bool
        var busy = false
        var help: String
    }

    /// What shows by the name: a lock while its screen is locked, a spinner while that's being asked.
    enum Lock {
        case locked, asking, none
    }

    let store: Store
    let device: Device

    var title: String { store.title(device) }
    var hidden: Bool { store.hidden.contains(device.id) }
    var here: Bool { store.listed && device.here }
    /// On this Mac's Wi-Fi, but Xcode can't reach it until it's plugged in for a moment.
    var onWiFi: Bool { store.onWiFi(device) }

    /// The model, and the device's own name when the owner has given it another.
    var caption: String {
        let parts = [device.model, store.nicknames[device.id] != nil ? device.name : nil].compactMap { $0 }
        return parts.isEmpty ? " " : parts.joined(separator: " · ")
    }

    /// "Now", "12m ago", "Never": the Last seen column.
    func seen(now: Date) -> String {
        store.seen(device, now: now).map { Format.seen($0, here: here || onWiFi, now: now) } ?? "Never"
    }

    /// Under the model, in orange: why Xcode can't reach a device that's otherwise right there.
    var warning: String? {
        if !device.trusted && device.android { return "Tap Allow on it" }
        if !device.trusted { return "Doesn't trust this Mac" }
        return onWiFi ? "On the Wi-Fi: plug it in once" : nil
    }

    var connectionHelp: String {
        if !store.listed { return "Looking…" }
        if !device.trusted { return device.android ? "Hasn't allowed this Mac to use USB debugging" : "Doesn't trust this Mac" }
        if onWiFi { return "On this Mac's Wi-Fi, but Xcode can't reach it: plugging it in for a moment brings it back" }
        return device.cable ? "On a cable to this Mac" : device.here ? "On this Mac's Wi-Fi" : device.android ? "Not connected. If it's on this Mac's Wi-Fi, plug it in and open this menu to turn its Wireless debugging back on" : "Xcode can't reach it"
    }

    var lock: Lock {
        if store.locked[device.id] == true { return .locked }
        if store.checkingLocks && device.trusted && (!store.listed || device.here) && store.locked[device.id] == nil {
            return .asking
        }
        return .none
    }

    /// Why a device's buttons don't work. Xcode reaches a device over this Mac's Wi-Fi only while it announces
    /// itself there, which a device that's asleep, or no longer trusts this Mac, doesn't do: being on the same
    /// network isn't enough.
    private var away: String {
        if !store.listed { return "Still looking for \(title)" }
        if device.android {
            return device.trusted
                ? "\(title) isn't connected: plug it in with USB debugging on, or turn on Wireless debugging if it's paired with adb"
                : "\(title) hasn't allowed this Mac: unlock it and tap Allow under “Allow USB debugging?” (nothing there? Unplug it and plug it in again)"
        }
        if !device.trusted {
            return "\(title) doesn't trust this Mac: plug it in, unlock it, and pair it again in Xcode's Devices window"
        }
        if onWiFi {
            return "\(title) is on this Mac's Wi-Fi, but Xcode can't reach it: plug it in for a moment, then it works over the Wi-Fi again"
        }
        return "Xcode can't reach \(title): wake it and unlock it, check it's on this Mac's Wi-Fi, or plug it in"
    }

    /// Why Long Shot and Open URL are greyed out on a watch.
    private func watchCant(_ what: String) -> Control {
        Control(enabled: false, help: "\(title) is an Apple Watch: DeviceSquad can't \(what)")
    }

    /// Why Mirror and Record (which records the mirror) are greyed out on a watch before watchOS 27.
    private var cantMirror: Control {
        let has = device.osVersion.map { "\(title) has watchOS \($0)" } ?? "update \(title)"
        return Control(enabled: false, help: "Device Hub can only mirror an Apple Watch on watchOS 27 or later: \(has)")
    }

    var screenshot: Control {
        let busy = store.shooting.contains(device.id)
        return Control(enabled: !busy && here, busy: busy,
                       help: here ? "Take a screenshot of \(title)'s screen and open it (saved where macOS saves screenshots)"
                                  : away)
    }

    /// Long Shot works through the mirror, locked or not.
    var longShot: Control {
        if device.watch { return watchCant("scroll a watch's page for a long screenshot") }
        switch store.longShots[device.id] {
        case .scrolling?:
            return Control(enabled: true, help: "Stop scrolling and save what it has so far")
        case .starting?, .saving?:
            return Control(enabled: false, busy: true, help: "Taking a long screenshot of \(title)")
        case nil:
            return Control(enabled: here,
                           help: !here ? away
                               : device.android ? "Take a screenshot of the whole page on \(title)'s screen, from where it is now to the bottom: it scrolls the page itself, so scroll it to the top first"
                               : "Take a screenshot of the whole page on \(title)'s screen, top to bottom: it scrolls the page through its mirror in Xcode's Device Hub (DeviceSquad needs the Accessibility permission)")
        }
    }

    var record: Control {
        let state = store.recording[device.id]
        if !device.mirrors && state == nil { return cantMirror }
        let busy = state == .starting || state == .saving
        let help: String
        switch state {
        case .recording?: help = "Stop and save the recording where macOS saves screenshots, then open it"
        case nil where !here: help = away
        case nil where device.android: help = "Record \(title)'s screen until you stop it: the phone records it, without sound"
        default: help = "Record \(title)'s screen: its mirror in Xcode's Device Hub, until you stop it (DeviceSquad needs the Screen Recording permission)"
        }
        return Control(enabled: !busy && (state != nil || here), busy: busy, help: help)
    }

    /// Device Hub mirrors a device whether it's locked or not (unlike macOS's iPhone Mirroring, which needs it locked).
    var mirror: Control {
        if !device.mirrors { return cantMirror }
        if device.android {
            return Control(enabled: here, help: here ? "Show \(title)'s screen live in scrcpy: click, drag and type on it to use it. Text you copy on \(title) goes to this Mac's clipboard, and ⌘V in the mirror pastes from it" : away)
        }
        return Control(enabled: here,
                help: here ? "Show \(title)'s screen live in Xcode's Device Hub, locked or not: click and drag on it to use it"
                           : away)
    }

    /// Whether the row has Copy and Paste: a watch has no clipboard and Android keeps its own from other tools (Mirror
    /// shares it, for text), so they have neither.
    var showsClipboard: Bool { !device.watch && !device.android }

    /// Copy also needs something on the device's clipboard (unknown blocks nothing); Paste, something on this Mac's
    /// clipboard a device can take.
    func clipboard(_ direction: DeviceCtl.Clipboard) -> Control {
        if !showsClipboard { return Control(enabled: false, help: "") }  // not shown
        let busy = store.clipping.contains(device.id)
        if direction == .fromDevice {
            let clip = store.deviceClipboards[device.id]
            let empty = clip?.items == 0
            return Control(enabled: !busy && here && !empty, busy: busy,
                           help: !here ? away
                               : empty ? "\(title)'s clipboard is empty: copy something on it first"
                               : "Copy \(title)'s clipboard to this Mac's clipboard" + (clip.map { ":\n" + $0.what } ?? ""))
        }
        return Control(enabled: !busy && here && store.canPaste, busy: busy,
                       help: !here ? away
                           : store.canPaste ? "Paste this Mac's clipboard onto \(title)'s clipboard:\n"
                               + (store.clipboardPreview ?? "text, a link or an image")
                           : "Nothing on this Mac's clipboard can go to \(title): copy text, a link or an image")
    }

    /// Open URL also needs a link on this Mac's clipboard.
    var openLink: Control {
        if device.watch { return watchCant("open links on a watch") }
        let busy = store.opening.contains(device.id)
        guard here else { return Control(enabled: false, busy: busy, help: away) }
        guard let link = store.clipboardLink else {
            return Control(enabled: false, busy: busy,
                           help: "There's no link on this Mac's clipboard: copy one to open it on \(title)")
        }
        return Control(enabled: !busy, busy: busy,
                       help: "Open the link on this Mac's clipboard on \(title): \(Store.linkKind(link))\n"
                           + Store.longLink(link)
                           + (store.locked[device.id] == true ? "\nIt's locked: " + (device.android ? "unlock it to see the page" : "it asks for the passcode first") : ""))
    }
}

private struct DeviceRow: View {
    @EnvironmentObject var store: Store
    let device: Device
    let now: Date
    @State private var renaming = false
    @State private var newName = ""
    @FocusState private var nameFocused: Bool

    var body: some View {
        let row = DeviceRowState(store: store, device: device)
        GridRow(alignment: .firstTextBaseline) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                connection(row)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        if renaming {
                            TextField(device.name, text: $newName)
                                .textFieldStyle(.roundedBorder)
                                .font(.callout)
                                .frame(width: 150)
                                .focused($nameFocused)
                                .onSubmit { store.rename(device, to: newName); renaming = false }
                                .onExitCommand { renaming = false }
                        } else {
                            Text(row.title).font(.callout.weight(.semibold))
                        }
                        ZStack { lock(row) }.frame(width: 10)  // always there, even empty: the menu keeps its width as answers come
                    }
                    HStack(spacing: 0) {
                        Text(row.caption).foregroundStyle(.secondary)
                        if let warning = row.warning {
                            Text(row.caption.trimmingCharacters(in: .whitespaces).isEmpty ? warning : " · \(warning)")
                                .foregroundStyle(.orange)
                        }
                    }
                    .font(.caption).fixedSize()
                }
            }
            .opacity(row.hidden ? 0.5 : 1)
            Text(row.seen(now: now))
                .help(store.seen(device, now: now).map { Format.day.string(from: $0) } ?? "")
                .frame(minWidth: 60, alignment: .leading)  // "Just now", "12m ago" and "Now" all fit: the width holds
            HStack(spacing: 6) {
                ScreenshotButton(device: device)
                LongShotButton(device: device)
                RecordButton(device: device)
                Button {
                    store.mirror(device)
                } label: {
                    Face(icon: "rectangle.on.rectangle", title: "Mirror")
                }
                .disabled(!row.mirror.enabled)
                .help(row.mirror.help)
                // A watch or an Android phone has no Copy or Paste, but their space stays so the columns line up.
                let clipboard = Group {
                    ClipboardButton(device: device, direction: .fromDevice)
                    ClipboardButton(device: device, direction: .toDevice)
                }
                if row.showsClipboard { clipboard } else { clipboard.hidden() }
                OpenLinkButton(device: device)
            }
            .controlSize(.small)
            .fixedSize()  // the buttons keep their full titles; the device column gives way
        }
        .font(.callout)
        .contextMenu {
            Button("Rename…") {
                newName = store.title(device)
                renaming = true
                DispatchQueue.main.async { nameFocused = true }
            }
            if store.nicknames[device.id] != nil {
                Button("Use “\(device.name)”") { store.rename(device, to: "") }
            }
            Button(row.hidden ? "Show in the list" : "Hide") { store.setHidden(device, !row.hidden) }
        }
    }

    /// How Xcode reaches it: green Wi-Fi over this Mac's Wi-Fi, a green plug over a cable. Orange Wi-Fi when it's on
    /// the Wi-Fi but Xcode can't reach it until it's plugged in for a moment. Grey when Xcode can't reach it: a plug
    /// when it's plugged in all the same (it doesn't trust this Mac), else Wi-Fi struck through. A hollow ring until
    /// devicectl has answered.
    private func connection(_ row: DeviceRowState) -> some View {
        ZStack {
            if !store.listed {
                Circle().strokeBorder(Color.secondary.opacity(0.5), lineWidth: 1)
                    .frame(width: 7, height: 7)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
            } else {
                Image(systemName: device.cable ? "cable.connector" : device.here || row.onWiFi ? "wifi" : "wifi.slash")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(device.here ? Color.green : row.onWiFi ? Color.orange : Color.secondary.opacity(0.4))
            }
        }
        .frame(width: 12)  // the same width whichever it shows, so the names line up
        .help(row.connectionHelp)
    }

    /// A lock when its screen is locked; a spinner while that's being asked of a device that's here.
    @ViewBuilder private func lock(_ row: DeviceRowState) -> some View {
        switch row.lock {
        case .locked:
            Image(systemName: "lock.fill")
                .font(.caption)
                .foregroundStyle(.secondary)
                .help("Screen locked")
        case .asking:
            ProgressView()
                .controlSize(.mini)
                .scaleEffect(0.7)
                .frame(width: 10, height: 10)
                .help("Asking whether it's locked")
        case .none:
            EmptyView()
        }
    }
}

/// Record, then a red Stop with how long it's been going: records the device's mirror window in Device Hub.
private struct RecordButton: View {
    @EnvironmentObject var store: Store
    let device: Device

    var body: some View {
        let state = store.recording[device.id]
        let control = DeviceRowState(store: store, device: device).record
        Button {
            Task {
                if case .recording = state {
                    await store.stopRecording(device)
                } else {
                    await store.startRecording(device)
                }
            }
        } label: {
            // While it records, the red stop icon says Stop and the title is only the clock; while it starts or saves,
            // the spinner says so and the title stays Record. So it's no wider than Record, and still lines up.
            Face(icon: recording ? "stop.circle.fill" : "record.circle", tint: recording ? .red : nil,
                 busy: control.busy, icons: ["record.circle", "stop.circle.fill"],
                 titles: ["Record", "00:00"], name: recording ? "Stop" : "Record") {
                if case .recording(let since)? = state {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(Format.clock(context.date.timeIntervalSince(since)))
                    }
                } else {
                    Text("Record")
                }
            }
        }
        .disabled(!control.enabled)
        .help(control.help)
    }

    private var recording: Bool {
        if case .recording = store.recording[device.id] { return true }
        return false
    }
}

/// Long Shot, then Stop with how many screenshots it has while it scrolls.
private struct LongShotButton: View {
    @EnvironmentObject var store: Store
    let device: Device

    var body: some View {
        let state = store.longShots[device.id]
        let control = DeviceRowState(store: store, device: device).longShot
        let frames: Int? = { if case .scrolling(let n) = state { return n } else { return nil } }()
        Button {
            if frames != nil {
                store.stopLongShot(device)
            } else {
                Task { await store.longShot(device) }
            }
        } label: {
            // As wide as its widest state, so it lines up with the other rows' Long Shot while it scrolls.
            Face(icon: frames != nil ? "stop.circle.fill" : "scroll", tint: frames != nil ? .red : nil,
                 busy: control.busy, icons: ["scroll", "stop.circle.fill"],
                 titles: ["Long Shot", "Stop · 00"], name: frames != nil ? "Stop" : "Long Shot") {
                Text(frames.map { "Stop · \($0)" } ?? "Long Shot")
            }
        }
        .disabled(!control.enabled)
        .help(control.help)
    }
}

private struct ScreenshotButton: View {
    @EnvironmentObject var store: Store
    let device: Device

    var body: some View {
        let control = DeviceRowState(store: store, device: device).screenshot
        Button {
            Task { await store.screenshot(device) }
        } label: {
            Face(icon: "camera", busy: control.busy, title: "Screenshot")
        }
        .disabled(!control.enabled)
        .help(control.help)
    }
}

/// Copy (the device's clipboard to this Mac's) or Paste (this Mac's clipboard to the device's). Copy is greyed out
/// while the device's clipboard is empty, Paste while this Mac's has nothing a device can take.
private struct ClipboardButton: View {
    @EnvironmentObject var store: Store
    let device: Device
    let direction: DeviceCtl.Clipboard

    var body: some View {
        let control = DeviceRowState(store: store, device: device).clipboard(direction)
        let copy = direction == .fromDevice
        Button {
            Task { await store.clipboard(device, direction) }
        } label: {
            Face(icon: copy ? "doc.on.doc" : "doc.on.clipboard", busy: control.busy, title: copy ? "Copy" : "Paste")
        }
        .disabled(!control.enabled)
        .help(control.help)
    }
}

/// Open URL: the link on this Mac's clipboard, opened on the device (after it's unlocked, if it's locked). Greyed
/// out while there's no link there.
private struct OpenLinkButton: View {
    @EnvironmentObject var store: Store
    let device: Device

    var body: some View {
        let control = DeviceRowState(store: store, device: device).openLink
        Button {
            Task { await store.openLink(device) }
        } label: {
            Face(icon: "link", busy: control.busy, title: "Open URL")
        }
        .disabled(!control.enabled)
        .help(control.help)
    }
}

/// A button's icon and title, or only its icon in compact mode. It keeps the size of its widest state (each of its
/// icons, a spinner while busy, each of its titles), so the buttons line up in columns down the table whatever state
/// each row's is in, and the menu keeps its width as they change.
private struct Face<Title: View>: View {
    @EnvironmentObject var store: Store
    let icon: String
    var tint: Color?
    var busy = false
    /// Every icon and title this button can show, for its size.
    var icons: [String] = []
    var titles: [String] = []
    /// What VoiceOver says for it in compact mode, with no title showing.
    let name: String
    @ViewBuilder let title: Title

    var body: some View {
        HStack(spacing: 4) {
            ZStack {
                ForEach(icons, id: \.self) { Image(systemName: $0).hidden() }
                if busy {
                    ProgressView().controlSize(.mini)
                } else if let tint {
                    Image(systemName: icon).foregroundStyle(tint)
                } else {
                    Image(systemName: icon)
                }
            }
            if !store.compact {
                ZStack {
                    ForEach(titles, id: \.self) { Text($0).hidden() }
                    title
                }
                .monospacedDigit()  // a running clock keeps its width
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
    }
}

extension Face where Title == Text {
    /// One icon and one title: the icon's place is kept while a spinner shows instead.
    init(icon: String, busy: Bool = false, title: String) {
        self.init(icon: icon, busy: busy, icons: [icon], titles: [title], name: title) { Text(title) }
    }
}

/// Where the last screenshot or recording went, what the last Copy, Paste or Open URL did, or why the last of them
/// (or a mirror) didn't work.
private struct OutcomeLine: View {
    let outcome: Store.Outcome

    var body: some View {
        let (path, error) = (outcome.path, outcome.error)
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: error != nil ? "exclamationmark.triangle" : path != nil ? "camera" : outcome.symbol)
                .font(.caption)
                .foregroundStyle(error == nil ? Color.secondary : Color.orange)
            if let note = outcome.note {
                Text(note).font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            } else if let path {
                VStack(alignment: .leading, spacing: 2) {
                    Text(savedLinks([path] + outcome.others)).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                        .environment(\.openURL, OpenURLAction { url in
                            Store.openSaved(url)
                            return .handled
                        })
                    if let warning = outcome.warning {
                        Text(warning).font(.caption).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting(([path] + outcome.others).map { URL(fileURLWithPath: $0) })
                }
                .buttonStyle(.link)
                .font(.caption)
            } else {
                Text(error ?? "").font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)  // to copy a path, as of a recording that couldn't be moved
                Spacer(minLength: 0)
            }
        }
    }

    /// The saved line with each file's name a link that opens it.
    private func savedLinks(_ paths: [String]) -> AttributedString {
        Store.savedParts(paths).reduce(into: AttributedString()) { line, part in
            var piece = AttributedString(part.text)
            if let path = part.path { piece.link = URL(fileURLWithPath: path) }
            line += piece
        }
    }
}
