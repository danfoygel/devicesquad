import AppKit
import SwiftUI

/// The menubar window: every paired iPhone and iPad at once, then, as the answers come, whether it's on the network
/// (the dot), whether its screen is locked (a lock), when it was last seen, and for each one that's here a screenshot,
/// a recording of its mirror, a live mirror of its screen, its clipboard copied to or from this Mac's, or the link on
/// this Mac's clipboard opened on it (Paste and Open URL are greyed out until this Mac's clipboard has something for
/// them).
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

    private var emptyText: String {
        if store.refreshing && store.devices.isEmpty { return "Looking for devices…" }
        if !store.devices.isEmpty { return "Every device is hidden." }
        return "No iPhone or iPad is paired with this Mac. Pair one in Xcode (its Devices window, or Device Hub)."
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
        .font(.callout)
        .padding(.horizontal, 14).padding(.vertical, 8)
    }
}

private extension View {
    /// Takes whatever width the menu has without asking for any, so a long message wraps instead of widening the menu.
    func wrapsToMenuWidth() -> some View {
        frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .leading)
    }
}

private struct DeviceRow: View {
    @EnvironmentObject var store: Store
    let device: Device
    let now: Date
    @State private var renaming = false
    @State private var newName = ""
    @FocusState private var nameFocused: Bool

    private var isHidden: Bool { store.hidden.contains(device.id) }
    private var here: Bool { store.listed && device.here }
    /// Known to be unlocked: Device Hub mirrors a device only while its screen is locked, so Mirror and Record wait.
    /// Not when the lock state is unknown (still asking, or it didn't answer): that blocks nothing.
    private var unlocked: Bool { store.locked[device.id] == false }

    var body: some View {
        GridRow(alignment: .firstTextBaseline) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                dot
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
                            Text(store.title(device)).font(.callout.weight(.semibold))
                        }
                        ZStack { lock }.frame(width: 10)  // always there, even empty: the menu keeps its width as answers come
                    }
                    Text(caption).font(.caption).foregroundStyle(.secondary).fixedSize()
                }
            }
            .opacity(isHidden ? 0.5 : 1)
            Text(store.seen(device, now: now).map { Format.seen($0, here: here, now: now) } ?? "Never")
                .help(store.seen(device, now: now).map { Format.day.string(from: $0) } ?? "")
                .frame(minWidth: 60, alignment: .leading)  // "Just now", "12m ago" and "Now" all fit: the width holds
            HStack(spacing: 6) {
                ScreenshotButton(device: device, here: here)
                RecordButton(device: device, here: here, unlocked: unlocked)
                Button {
                    store.mirror(device)
                } label: {
                    Face(icon: "rectangle.on.rectangle", title: "Mirror")
                }
                .disabled(!here || unlocked)
                .help(!here ? "\(store.title(device)) isn't on the network"
                      : unlocked ? "Lock \(store.title(device)) first: Device Hub shows its screen only while it's locked"
                      : "Show \(store.title(device))'s screen live in Xcode's Device Hub, with Home, Screenshot and Rotate")
                ClipboardButton(device: device, here: here, direction: .fromDevice)
                ClipboardButton(device: device, here: here, direction: .toDevice)
                OpenLinkButton(device: device, here: here)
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
            Button(isHidden ? "Show in the list" : "Hide") { store.setHidden(device, !isHidden) }
        }
    }

    /// The model, and the device's own name when the owner has given it another.
    private var caption: String {
        let parts = [device.model, store.nicknames[device.id] != nil ? device.name : nil].compactMap { $0 }
        return parts.isEmpty ? " " : parts.joined(separator: " · ")
    }

    /// Green when it's on the network (this Mac's Wi-Fi or a cable), grey when not, a hollow ring until devicectl has
    /// answered.
    private var dot: some View {
        Group {
            if store.listed {
                Circle().fill(device.here ? Color.green : Color.secondary.opacity(0.4))
            } else {
                Circle().strokeBorder(Color.secondary.opacity(0.5), lineWidth: 1)
            }
        }
        .frame(width: 7, height: 7)
        .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
        .help(!store.listed ? "Looking…" : device.cable ? "On a cable to this Mac" : device.here ? "On this Mac's Wi-Fi"
              : "Not on the network")
    }

    /// A lock when its screen is locked; a spinner while that's being asked of a device that's here.
    @ViewBuilder private var lock: some View {
        if store.locked[device.id] == true {
            Image(systemName: "lock.fill")
                .font(.caption)
                .foregroundStyle(.secondary)
                .help("Screen locked")
        } else if store.checkingLocks && (!store.listed || device.here) && store.locked[device.id] == nil {
            ProgressView()
                .controlSize(.mini)
                .scaleEffect(0.7)
                .frame(width: 10, height: 10)
                .help("Asking whether it's locked")
        }
    }
}

/// Record, then Stop with how long it's been going: records the device's mirror window in Device Hub.
private struct RecordButton: View {
    @EnvironmentObject var store: Store
    let device: Device
    let here: Bool
    let unlocked: Bool

    var body: some View {
        let state = store.recording[device.id]
        Button {
            Task {
                if case .recording = state {
                    await store.stopRecording(device)
                } else {
                    await store.startRecording(device)
                }
            }
        } label: {
            // As wide as its widest state ("Stop 00:00"), so it lines up with the other rows' Record while it records.
            Face(icon: recording ? "stop.circle.fill" : "record.circle", tint: recording ? .red : nil,
                 busy: state == .starting || state == .saving, icons: ["record.circle", "stop.circle.fill"],
                 titles: ["Record", "Starting", "Saving", "Stop 00:00"], name: recording ? "Stop" : "Record") {
                switch state {
                case .recording(let since)?:
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text("Stop \(Self.clock(context.date.timeIntervalSince(since)))")
                    }
                case .starting?: Text("Starting")
                case .saving?: Text("Saving")
                case nil: Text("Record")
                }
            }
        }
        .disabled(state == .starting || state == .saving || (state == nil && (!here || unlocked)))
        .help(help(state))
    }

    private var recording: Bool {
        if case .recording = store.recording[device.id] { return true }
        return false
    }

    private func help(_ state: Store.Recording?) -> String {
        switch state {
        case .recording?: return "Stop and save the recording where macOS saves screenshots, then open it"
        case nil where !here: return "\(store.title(device)) isn't on the network"
        case nil where unlocked: return "Lock \(store.title(device)) first: Device Hub shows its screen only while it's locked"
        default: return "Record \(store.title(device))'s screen: its mirror in Xcode's Device Hub, until you stop it (DeviceSquad needs the Screen Recording permission)"
        }
    }

    /// "0:07", "12:30".
    static func clock(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        return "\(s / 60):" + String(format: "%02d", s % 60)
    }
}

private struct ScreenshotButton: View {
    @EnvironmentObject var store: Store
    let device: Device
    let here: Bool

    var body: some View {
        let busy = store.shooting.contains(device.id)
        Button {
            Task { await store.screenshot(device) }
        } label: {
            Face(icon: "camera", busy: busy, title: "Screenshot")
        }
        .disabled(busy || !here)
        .help(here ? "Take a screenshot of \(store.title(device))'s screen and open it (saved where macOS saves screenshots)"
                   : "\(store.title(device)) isn't on the network")
    }
}

/// Copy (the device's clipboard to this Mac's) or Paste (this Mac's clipboard to the device's). Paste is greyed out
/// while this Mac's clipboard has nothing a device can take.
private struct ClipboardButton: View {
    @EnvironmentObject var store: Store
    let device: Device
    let here: Bool
    let direction: DeviceCtl.Clipboard

    var body: some View {
        let busy = store.clipping.contains(device.id)
        let copy = direction == .fromDevice
        Button {
            Task { await store.clipboard(device, direction) }
        } label: {
            Face(icon: copy ? "doc.on.doc" : "doc.on.clipboard", busy: busy, title: copy ? "Copy" : "Paste")
        }
        .disabled(busy || !here || (!copy && !store.canPaste))
        .help(!here ? "\(store.title(device)) isn't on the network"
              : copy ? "Copy \(store.title(device))'s clipboard to this Mac's clipboard"
              : !store.canPaste ? "Nothing on this Mac's clipboard can go to \(store.title(device)): copy text, a link or an image"
                     : "Paste this Mac's clipboard onto \(store.title(device))'s clipboard")
    }
}

/// Open URL: the link on this Mac's clipboard, opened on the device (after it's unlocked, if it's locked). Greyed
/// out while there's no link there.
private struct OpenLinkButton: View {
    @EnvironmentObject var store: Store
    let device: Device
    let here: Bool

    var body: some View {
        let busy = store.opening.contains(device.id)
        Button {
            Task { await store.openLink(device) }
        } label: {
            Face(icon: "link", busy: busy, title: "Open URL")
        }
        .disabled(busy || !here || store.clipboardLink == nil)
        .help(!here ? "\(store.title(device)) isn't on the network"
              : store.clipboardLink.map { "Open \(Store.shortLink($0)) (the link on this Mac's clipboard) on \(store.title(device)): a web page in Safari, or an app's own link in that app (if it's locked, it asks for the passcode first)" }
              ?? "There's no link on this Mac's clipboard: copy one to open it on \(store.title(device))")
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
                Text("Saved \(URL(fileURLWithPath: path).lastPathComponent)").font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                }
                .buttonStyle(.link)
                .font(.caption)
            } else {
                Text(error ?? "").font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
        }
    }
}
