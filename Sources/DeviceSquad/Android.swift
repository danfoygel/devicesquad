import AppKit
import Foundation

extension Device {
    /// An Android phone or tablet, reached with adb rather than devicectl.
    var android: Bool { kind == "android" }

    /// The same device, but not here now.
    var gone: Device {
        Device(id: id, udid: udid, name: name, model: model, here: false, cable: false, lastConnection: lastConnection,
               trusted: true, kind: kind, osVersion: osVersion, wifiHost: wifiHost)
    }

    // What the store asks of a device, by devicectl or adb.

    func isLocked() async -> Bool? {
        android ? await AndroidCtl.locked(serial: udid) : await DeviceCtl.locked(udid: udid)
    }

    func screenshot(to path: String) async -> String? {
        android ? await AndroidCtl.screenshot(serial: udid, to: path) : await DeviceCtl.screenshot(udid: udid, to: path)
    }

    func open(_ url: URL) async -> String? {
        android ? await AndroidCtl.open(url, serial: udid) : await DeviceCtl.open(url, udid: udid)
    }
}

/// adb, from Google's platform-tools: what devicectl is to iPhones, for Android phones and tablets. An Android
/// device's `udid` is its adb serial now (what `adb -s` takes): its own serial number on a cable, an address on the
/// Wi-Fi. Its `id` is its own serial number either way, so it's one row however it's connected.
enum AndroidCtl {
    /// Where a tool is: an app opened from Finder doesn't get the shell's PATH. Android Studio's own adb comes first:
    /// two versions of adb keep stopping each other's server.
    static func find(_ tool: String) -> String? {
        let env = ProcessInfo.processInfo.environment
        let sdks = [env["ANDROID_HOME"], env["ANDROID_SDK_ROOT"], NSHomeDirectory() + "/Library/Android/sdk"]
        let folders = sdks.compactMap { $0.map { $0 + "/platform-tools" } } + ["/opt/homebrew/bin", "/usr/local/bin"]
        return folders.map { $0 + "/" + tool }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// What every adb command goes through: (args, timeout) → (exit status, its output). The real adb, unless the
    /// tests put a fake one here.
    typealias Runner = ([String], TimeInterval) async -> (Int32, Data)
    static var runner: Runner = adb

    static func adb(_ args: [String], timeout: TimeInterval) async -> (Int32, Data) {
        guard let adb = find("adb") else { return missing }
        // Its own server leaves alone what the shared one has: no emulators, no phones paired with `adb pair`.
        if args.last == "start-server" {
            return await Shell.data("/usr/bin/env", ["ADB_LOCAL_TRANSPORT_MAX_PORT=5000", "ADB_MDNS_AUTO_CONNECT=0", adb] + args,
                                    timeout: timeout)
        }
        return await Shell.data(adb, args, timeout: timeout)
    }

    /// DeviceSquad's own adb server, for the phones it connects to on the Wi-Fi. macOS lets a server onto the local
    /// network only if the app that started it has permission, and the shared one (port 5037) may have been started by
    /// any app: then it says "No route to host" for a phone that's right there. Restarting that one would cut off
    /// whoever is using it.
    static let ownPort = "5039"

    /// Marks the serial of a device that DeviceSquad's own server has: the shared one may have the same address.
    private static let ownMark = "own:"
    static func own(_ serial: String) -> Bool { serial.hasPrefix(ownMark) }

    /// A device's serial as adb knows it, without that mark.
    static func plain(_ serial: String) -> String { own(serial) ? String(serial.dropFirst(ownMark.count)) : serial }

    /// What starts an adb command for a device: which server has it, and which device.
    static func target(_ serial: String) -> [String] { (own(serial) ? ["-P", ownPort] : []) + ["-s", plain(serial)] }

    /// Starts DeviceSquad's own server, unless it's running. It leaves USB alone too: two servers can't share a phone.
    private static func startOwnServer() async -> Bool {
        await run(["-P", ownPort, "--one-device", "none", "start-server"], timeout: 15).0 == 0
    }

    /// Starts DeviceSquad's own server afresh, unless it's connected to a phone; whether it did. A server outlives the
    /// app that started it, and macOS stops letting it onto the local network once that app has quit.
    private static func restartOwnServer() async -> Bool {
        let (code, out) = await run(["-P", ownPort, "devices", "-l"], timeout: 15)
        guard code == 0, !parseDevices(out).contains(where: { $0.state == "device" }) else { return false }
        _ = await run(["-P", ownPort, "kill-server"], timeout: 10)
        return await startOwnServer()
    }

    /// The answer when there's no adb on this Mac.
    static let missing: (Int32, Data) = (127, Data("adb isn't installed".utf8))

    private static func run(_ args: [String], timeout: TimeInterval) async -> (Int32, String) {
        let (code, data) = await runner(args, timeout)
        return (code, String(decoding: data, as: UTF8.self))
    }

    /// Runs a command line in the device's shell.
    static func shell(_ command: String, serial: String, timeout: TimeInterval) async -> (Int32, String) {
        await run(target(serial) + ["shell", command], timeout: timeout)
    }

    // MARK: The list

    /// A line of `adb devices -l`.
    struct Line: Equatable {
        let serial: String
        /// "device" (ready), "unauthorized" (it hasn't allowed this Mac), "offline", …
        let state: String
        let cable: Bool
        let model: String?
    }

    static func parseDevices(_ text: String) -> [Line] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let words = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard words.count >= 2, ["device", "unauthorized", "offline", "authorizing", "connecting"].contains(words[1])
            else { return nil }
            let model = words.first { $0.hasPrefix("model:") }.map { $0.dropFirst(6).replacingOccurrences(of: "_", with: " ") }
            return Line(serial: words[0], state: words[1], cable: words.contains { $0.hasPrefix("usb:") }, model: model)
        }
    }

    /// The Android devices adb reaches now, and the ones it reached before (`saved`), which adb doesn't remember: those
    /// are away. Without adb, or when it doesn't answer, just those. Emulators aren't listed, as Simulators aren't.
    static func list(saved: [Device]) async -> [Device] {
        let (code, out) = await run(["devices", "-l"], timeout: 15)
        var lines = code == 0 ? parseDevices(out).filter { !$0.serial.hasPrefix("emulator-") } : []
        if code == 0, !saved.isEmpty, await startOwnServer() {
            lines += parseDevices(await run(["-P", ownPort, "devices", "-l"], timeout: 15).1).map {
                Line(serial: ownMark + $0.serial, state: $0.state, cable: $0.cable, model: $0.model)
            }
        }
        let found = await withTaskGroup(of: Device?.self) { group in
            for line in lines { group.addTask { await describe(line, saved: saved) } }
            return await group.reduce(into: [Device]()) { all, device in if let device { all.append(device) } }
        }
        return merge(found, saved: saved)
    }

    /// One row for each device: on a cable rather than the Wi-Fi when it's on both, and one that's allowed this Mac
    /// rather than not. By name.
    static func merge(_ found: [Device], saved: [Device]) -> [Device] {
        var devices = Dictionary(saved.map { ($0.id, $0.gone) }, uniquingKeysWith: { a, _ in a })
        func rank(_ d: Device) -> Int { (d.here ? 2 : 0) + (d.cable ? 1 : 0) }
        for device in found where rank(device) > devices[device.id].map(rank) ?? -1 { devices[device.id] = device }
        return devices.values.sorted {
            let order = $0.name.localizedCaseInsensitiveCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    static func id(_ serialNumber: String) -> String { "android:" + serialNumber }

    /// What it asks a device about itself, a line for each.
    static let describing = [
        "serial=$(getprop ro.serialno)", "maker=$(getprop ro.product.manufacturer)",
        "market=$(getprop ro.product.marketname)", "model=$(getprop ro.product.model)",
        "os=$(getprop ro.build.version.release)", "qemu=$(getprop ro.boot.qemu)",
        "name=$(settings get global device_name)",
    ].map { "echo \"\($0)\"" }.joined(separator: "; ")

    private static func describe(_ line: Line, saved: [Device]) async -> Device? {
        // On a cable the adb serial is the device's own; on the Wi-Fi it's an address, last known to be a saved one's.
        let before = saved.first { $0.id == id(line.serial) || $0.udid == line.serial }
        func device(here: Bool) -> Device? {
            guard line.cable || before != nil else { return nil }
            return Device(id: before?.id ?? id(line.serial), udid: line.serial,
                          name: before?.name ?? line.model ?? "Android phone", model: before?.model, here: here,
                          cable: line.cable, lastConnection: nil, trusted: here, kind: "android",
                          osVersion: before?.osVersion)
        }
        switch line.state {
        case "device":
            let (code, out) = await shell(describing, serial: line.serial, timeout: 15)
            if code == 0, let described = parseDescription(out, line: line) { return described.emulator ? nil : described.device }
            return device(here: true)
        case "unauthorized", "authorizing": return device(here: false)
        default: return nil  // offline: it's away
        }
    }

    static func parseDescription(_ text: String, line: Line) -> (device: Device, emulator: Bool)? {
        var values: [String: String] = [:]
        for row in text.split(whereSeparator: \.isNewline) {
            guard let equals = row.firstIndex(of: "=") else { continue }
            let value = row[row.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if !value.isEmpty && value != "null" { values[String(row[..<equals])] = value }
        }
        guard let serial = values["serial"] ?? (line.cable ? line.serial : nil) else { return nil }
        // "Google Pixel 9", "Motorola moto g - 2025": the maker, unless the model starts with it already.
        let product = values["market"] ?? values["model"]
        let maker = values["maker"].map { $0.prefix(1).uppercased() + $0.dropFirst() }
        let model = product.map { p in
            maker.map { p.lowercased().hasPrefix($0.lowercased()) ? p : "\($0) \(p)" } ?? p
        }
        let device = Device(id: id(serial), udid: line.serial, name: values["name"] ?? product ?? "Android phone",
                            model: model, here: true, cable: line.cable, lastConnection: nil, kind: "android",
                            osVersion: values["os"])
        return (device, values["qemu"] == "1")
    }

    // MARK: On the Wi-Fi

    /// A device announcing Wireless debugging on the Wi-Fi: "adb-ZT42-Ab3dEf" (its serial number is in it), at
    /// "android.local:37123". The port is a new one each time Wireless debugging is turned on.
    struct Announcement: Equatable {
        let name: String
        let address: String
    }

    /// The devices announcing themselves. The real browse, unless the tests put a fake one here.
    static var browser: () async -> [Announcement] = browse

    /// By dns-sd, as for iPhones (WiFi.browse). It runs until it's stopped; the answers come within a second.
    static func browse() async -> [Announcement] {
        parseAnnouncements(await Shell.run("/usr/bin/dns-sd", ["-Z", "_adb-tls-connect._tcp", "local."], timeout: 3).1)
    }

    /// `adb-ZT42-Ab3dEf._adb-tls-connect._tcp SRV 0 0 37123 android.local. ; Replace with …`
    static func parseAnnouncements(_ text: String) -> [Announcement] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let words = line.split(separator: ";", maxSplits: 1).first?.split(whereSeparator: \.isWhitespace) ?? []
            guard words.count >= 6, words[1] == "SRV", let end = words[0].range(of: "._adb-tls-connect.") else { return nil }
            let host = words[5].hasSuffix(".") ? words[5].dropLast() : words[5]
            return Announcement(name: String(words[0][..<end.lowerBound]), address: "\(host):\(words[4])")
        }
    }

    /// The IPv4 address of a name on the local network; nil when it has none. The real lookup, unless the tests put a
    /// fake one here.
    static var resolver: (String) async -> String? = resolve

    static func resolve(_ host: String) async -> String? {
        await withCheckedContinuation { done in
            DispatchQueue.global().async {  // it waits for the answer
                var hints = addrinfo()
                hints.ai_family = AF_INET
                hints.ai_socktype = SOCK_STREAM
                var found: UnsafeMutablePointer<addrinfo>?
                guard getaddrinfo(host, nil, &hints, &found) == 0, let first = found else { return done.resume(returning: nil) }
                defer { freeaddrinfo(first) }
                var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let failed = getnameinfo(first.pointee.ai_addr, first.pointee.ai_addrlen, &text, socklen_t(text.count),
                                         nil, 0, NI_NUMERICHOST) != 0
                done.resume(returning: failed ? nil : String(cString: text))
            }
        }
    }

    /// Where to connect to an announced address: by IPv4, when it has one. By name adb tries the phone's IPv6 addresses
    /// first, and on some networks those don't get through: it waits so long for them that it never gets to the one
    /// that does.
    private static func reachable(_ address: String) async -> String {
        guard let colon = address.lastIndex(of: ":"), let ip = await resolver(String(address[..<colon])) else { return address }
        return ip + address[colon...]
    }

    /// The Wi-Fi network a device is on, by its address there ("192.168.1.20/24"); nil when it's on none.
    static func network(serial: String) async -> String? {
        let (code, out) = await shell("ip -4 -o addr show | grep wlan", serial: serial, timeout: 15)
        let words = out.split(whereSeparator: \.isWhitespace)
        guard code == 0, let inet = words.firstIndex(of: "inet"), inet + 1 < words.count else { return nil }
        return String(words[inet + 1])
    }

    /// Turns on a device's Wireless debugging (Android 11 and later), over its cable; whether it answered. The first
    /// time on each Wi-Fi network, the phone asks its owner to allow it. It goes off again when the phone restarts or
    /// changes network.
    static func turnOnWiFi(serial: String) async -> Bool {
        await shell("[ $(getprop ro.build.version.sdk) -lt 30 ] || [ \"$(settings get global adb_wifi_enabled)\" = 1 ]"
                    + " || settings put global adb_wifi_enabled 1", serial: serial, timeout: 15).0 == 0
    }

    /// Connects to the devices that are away but announcing themselves on the Wi-Fi: whether any connected, and whether
    /// any didn't (a phone that's slow to answer, or a busy Mac), so is worth another try. adb does
    /// this by itself only for a phone paired with `adb pair`: one that allowed this Mac on a cable takes the same key
    /// on the Wi-Fi, but has to be asked.
    static func connect(_ devices: [Device]) async -> (connected: Bool, failed: Bool) {
        let away = devices.filter { $0.android && !$0.here && $0.trusted }
        guard !away.isEmpty else { return (false, false) }
        let found = await browser().filter { a in away.contains { a.name.hasPrefix("adb-\($0.id.dropFirst(id("").count))-") } }
        guard !found.isEmpty else { return (false, false) }
        guard await startOwnServer() else { return (false, true) }
        var (connected, failed) = (false, false)
        for announcement in found {
            if await connect(reachable(announcement.address)) { connected = true } else { failed = true }
        }
        return (connected, failed)
    }

    /// `adb connect` exits 0 even when it fails, so it goes by what it says. "already": adb still has a connection from
    /// before the phone went away, which is dead, or the phone would be listed as here.
    private static func connect(_ address: String) async -> Bool {
        var (_, out) = await run(["-P", ownPort, "connect", address], timeout: 10)
        if out.contains("already connected") {
            _ = await run(["-P", ownPort, "disconnect", address], timeout: 10)
            (_, out) = await run(["-P", ownPort, "connect", address], timeout: 10)
        }
        // The phone is announcing itself, so there is a route: it's macOS keeping the server off the network.
        if out.contains("No route to host"), await restartOwnServer() {
            (_, out) = await run(["-P", ownPort, "connect", address], timeout: 10)
        }
        return out.hasPrefix("connected to")
    }

    // MARK: What the buttons do

    /// Whether it needs its PIN (or pattern, or fingerprint) now; nil when it doesn't say.
    static func locked(serial: String) async -> Bool? {
        let (code, out) = await shell("dumpsys trust; dumpsys window | grep isKeyguardShowing", serial: serial, timeout: 15)
        return code == 0 || !out.isEmpty ? parseLocked(out) : nil
    }

    /// The user using it now, in `dumpsys trust`: `User "Owner" (id=0, …) (current): …, deviceLocked=0, …`. Failing
    /// that, whether the lock screen is showing, in `dumpsys window`. Neither is a documented format.
    static func parseLocked(_ text: String) -> Bool? {
        let lines = text.split(whereSeparator: \.isNewline)
        if let user = lines.first(where: { $0.contains("(current)") && $0.contains("deviceLocked=") }) {
            return user.contains("deviceLocked=1")
        }
        return lines.first { $0.contains("isKeyguardShowing=") }.map { $0.contains("isKeyguardShowing=true") }
    }

    /// Turns its screen on if it's off, without unlocking it: a screenshot would come out black, and screenrecord refuses.
    static let waking = "dumpsys power | grep -q mWakefulness=Awake || { input keyevent KEYCODE_WAKEUP; sleep 1; }"

    /// A screenshot, saved at path; nil when it worked, else why not. exec-out, not shell: it passes the picture
    /// through untouched. Without screencap's own warnings (a foldable's two displays), which would land in the file.
    static func screenshot(serial: String, to path: String) async -> String? {
        let (code, data) = await runner(target(serial) + ["exec-out", "{ \(waking); } >/dev/null 2>&1; screencap -p 2>/dev/null"], 60)
        guard data.starts(with: [0x89, 0x50, 0x4E, 0x47]) else {
            return code == 0 ? "it wouldn't take one" : reason(code, String(decoding: data, as: UTF8.self))
        }
        do { try data.write(to: URL(fileURLWithPath: path)) } catch { return error.localizedDescription }
        return nil
    }

    /// Opens a URL, in whatever app handles it; nil when it opened, else why not. On a locked phone it opens behind the
    /// lock screen.
    static func open(_ url: URL, serial: String) async -> String? {
        let (code, out) = await shell("am start -a android.intent.action.VIEW -d \(quoted(url.absoluteString))",
                                      serial: serial, timeout: 30)
        return code == 0 && !out.contains("Error:") ? nil : reason(code, out)
    }

    /// A slow swipe from one point of the screen to another (fractions of it); size: the screen's, in pixels, the way
    /// round it's held now, as its screenshots are. Nil when it swiped, else why not.
    static func swipe(from: CGPoint, to: CGPoint, size: CGSize, serial: String) async -> String? {
        let points = [from.x * size.width, from.y * size.height, to.x * size.width, to.y * size.height]
        let (code, out) = await shell("input swipe " + points.map { String(Int($0)) }.joined(separator: " ") + " 1000",
                                      serial: serial, timeout: 30)
        return code == 0 ? nil : reason(code, out)
    }

    /// Text as one word of a command for the device's shell: a link's & would end the command there otherwise.
    static func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    /// Why an adb command failed, in a few words.
    static func reason(_ code: Int32, _ output: String) -> String {
        func has(_ pattern: String) -> Bool {
            output.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
        if code == 127 && has("adb isn't installed") { return "adb isn't installed: brew install --cask android-platform-tools" }
        if has("unauthorized") { return "it hasn't allowed this Mac: unlock it and tap Allow" }
        if has("unable to resolve Intent|No Activity found") { return "no app on it opens that kind of link" }
        // 15: it took too long, and was stopped.
        if code == SIGTERM || has("device .*(not found|offline)|no devices|error: closed|protocol fault|cannot connect") {
            return "it's not answering: check its cable or Wi-Fi"
        }
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let line = lines.first { $0.range(of: "error|failed", options: [.regularExpression, .caseInsensitive]) != nil }
            ?? lines.last ?? "exit \(code)"
        return String(line.prefix(120))
    }
}

/// A recording of an Android device's screen, made on the device by its own screenrecord, then brought over.
final class AndroidRecorder: MirrorRecording {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    let url: URL
    var stoppedByItself: ((Error?) -> Void)?
    private(set) var note: String?
    private let serial: String
    private let file: String
    private var recording: Shell.Running?
    private let lock = NSLock()
    private var stopping = false

    /// The longest recording, in seconds: Android 15 or so and earlier allow only three minutes. Later ones have no
    /// limit; three hours keeps one that DeviceSquad never got to stop (it crashed) from filling the phone.
    static func limit(help: String) -> Int { help.contains("remove the time limit") ? 3 * 3600 : 180 }

    init(serial: String, url: URL) {
        self.serial = serial
        self.url = url
        file = "/data/local/tmp/devicesquad-\(UUID().uuidString).mp4"
    }

    /// Starts it, and waits until it's really recording: a slow phone can take several seconds to start.
    func start() async throws {
        guard let adb = AndroidCtl.find("adb") else {
            throw Failure(errorDescription: AndroidCtl.reason(127, "adb isn't installed"))
        }
        let limit = Self.limit(help: await AndroidCtl.shell("\(AndroidCtl.waking); screenrecord --help 2>&1", serial: serial, timeout: 15).1)
        let running = try Shell.Running(adb, AndroidCtl.target(serial) + ["shell", "screenrecord --time-limit \(limit) \(file)"])
        recording = running
        let asked = Date()
        while await AndroidCtl.shell("[ -s \(file) ] && echo yes", serial: serial, timeout: 15).1 != "yes\n" {
            if let (code, out) = running.finished {
                _ = await AndroidCtl.shell("rm -f \(file)", serial: serial, timeout: 15)
                throw Failure(errorDescription: "it wouldn't record: \(AndroidCtl.reason(code, out))")
            }
            if Date().timeIntervalSince(asked) > 20 {
                await interrupt()
                running.stop()
                _ = await AndroidCtl.shell("rm -f \(file)", serial: serial, timeout: 15)
                throw Failure(errorDescription: "it didn't start recording")
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        let started = Date()
        Task { [weak self] in
            _ = await running.exit()
            guard let self, !self.lock.withLock({ self.stopping }) else { return }
            if Date().timeIntervalSince(started) > Double(limit) - 5 {
                self.note = "It stopped after \(limit < 3600 ? "3 minutes" : "3 hours"), the longest it can record"
            }
            await MainActor.run { self.stoppedByItself?(nil) }
        }
    }

    /// Asks screenrecord to finish the video, as Ctrl-C would: stopping adb instead would leave a broken file. The
    /// brackets keep pkill from finding its own command line.
    private func interrupt() async {
        let name = URL(fileURLWithPath: file).lastPathComponent
        _ = await AndroidCtl.shell("pkill -INT -f '[s]creenrecord .*\(name)'", serial: serial, timeout: 15)
    }

    func stop() async throws {
        lock.withLock { stopping = true }
        if let recording, recording.finished == nil {
            await interrupt()
            let giveUp = Task {
                try await Task.sleep(nanoseconds: 20_000_000_000)
                recording.stop()
            }
            _ = await recording.exit()
            giveUp.cancel()
        }
        let (code, data) = await AndroidCtl.runner(AndroidCtl.target(serial) + ["pull", file, url.path], 600)
        guard code == 0 else {
            throw Failure(errorDescription: AndroidCtl.reason(code, String(decoding: data, as: UTF8.self))
                + " (the video may still be on it, at \(file))")
        }
        _ = await AndroidCtl.shell("rm -f \(file)", serial: serial, timeout: 15)
    }
}

/// Live, controllable mirrors of Android devices: scrcpy's windows, one for each device.
@MainActor
enum AndroidMirror {
    private static var open: [String: Shell.Running] = [:]

    /// Opens a device's mirror, or brings the one that's open to the front. Returns once the window closes (or was open
    /// already): nil, or why it didn't open.
    static func show(_ device: Device, title: String) async -> String? {
        if let running = open[device.id], running.finished == nil {
            NSRunningApplication(processIdentifier: running.pid)?.activate(options: .activateIgnoringOtherApps)
            return nil
        }
        guard let scrcpy = AndroidCtl.find("scrcpy") else { return "mirroring an Android phone needs scrcpy: brew install scrcpy" }
        guard let adb = AndroidCtl.find("adb") else { return AndroidCtl.reason(127, "adb isn't installed") }
        let started = Date()
        do {
            // No audio: with it, the sound would leave the phone. ADB: the same adb as DeviceSquad's.
            let running = try Shell.Running(scrcpy, ["-s", AndroidCtl.plain(device.udid), "--window-title=\(title)", "--no-audio"],
                                            environment: ["ADB": adb].merging(
                                                AndroidCtl.own(device.udid) ? ["ANDROID_ADB_SERVER_PORT": AndroidCtl.ownPort] : [:]) { a, _ in a })
            open[device.id] = running
            let (code, out) = await running.exit()
            if open[device.id] === running { open[device.id] = nil }
            // Later than that, it was open and the phone was disconnected: its window going says so.
            return code != 0 && Date().timeIntervalSince(started) < 20 ? AndroidCtl.reason(code, out) : nil
        } catch {
            return error.localizedDescription
        }
    }
}
