import Foundation

/// An iPhone, iPad or Apple Watch paired with this Mac, as `devicectl list devices` describes it (the same list Xcode's Device Hub
/// shows). Listing asks the devices nothing, so it takes a fraction of a second.
struct Device: Codable, Hashable, Identifiable {
    /// CoreDevice's identifier: Device Hub opens a device by it.
    let id: String
    /// What devicectl's device commands take.
    let udid: String
    /// The device's own name ("Sam's phone").
    let name: String
    /// "iPhone 17".
    let model: String?
    /// On the network or a cable now, and Xcode can reach it.
    let here: Bool
    /// On a cable to this Mac, not the Wi-Fi.
    let cable: Bool
    /// When CoreDevice last connected to it.
    let lastConnection: Date?
    /// It still trusts this Mac. A device that has dropped its pairing (after an update, or a reset of its privacy
    /// settings) stops announcing itself on the Wi-Fi; plugged in, devicectl lists it as unpaired until it's paired
    /// again.
    var trusted = true
    /// devicectl's deviceType: "iPhone", "iPad" or "appleWatch"; "android" for one adb lists (AndroidCtl). Nil for a device saved before it was kept.
    var kind: String?
    /// Its iOS or watchOS version ("26.6"). Nil for a device saved before it was kept.
    var osVersion: String?
    /// Its name on this Mac's Wi-Fi ("stellas-phone.local"), from its own name as CoreDevice looks for it: what it
    /// announces itself as for syncing, which it goes on doing while Xcode can't reach it. Nil when devicectl doesn't
    /// say (a device it has only seen over a cable).
    var wifiHost: String?

    /// An Apple Watch: devicectl takes its screenshots, but it has no clipboard, and Device Hub mirrors it only on
    /// watchOS 27 or later.
    var watch: Bool { kind == "appleWatch" }

    /// Device Hub can show its screen: any iPhone or iPad, but only a watch on watchOS 27 or later (an older one says
    /// "Screen Sharing Unavailable").
    var mirrors: Bool { !watch || (osVersion.flatMap { Int($0.prefix { $0 != "." }) } ?? 0) >= 27 }
}

extension Device {
    private enum CodingKeys: String, CodingKey {
        case id, udid, name, model, here, cable, lastConnection, trusted, kind, osVersion, wifiHost
    }

    /// A device saved before `trusted` was: trusted.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(String.self, forKey: .id), udid: try c.decode(String.self, forKey: .udid),
                  name: try c.decode(String.self, forKey: .name), model: try c.decodeIfPresent(String.self, forKey: .model),
                  here: try c.decode(Bool.self, forKey: .here), cable: try c.decode(Bool.self, forKey: .cable),
                  lastConnection: try c.decodeIfPresent(Date.self, forKey: .lastConnection),
                  trusted: try c.decodeIfPresent(Bool.self, forKey: .trusted) ?? true,
                  kind: try c.decodeIfPresent(String.self, forKey: .kind),
                  osVersion: try c.decodeIfPresent(String.self, forKey: .osVersion),
                  wifiHost: try c.decodeIfPresent(String.self, forKey: .wifiHost))
    }
}

/// devicectl, from Xcode: `xcrun devicectl …` with its JSON output.
enum DeviceCtl {
    /// The kinds of device the menu lists: TVs answer few of its questions (and watches only some).
    static let kinds: Set<String> = ["iPhone", "iPad", "appleWatch"]

    /// The paired iPhones, iPads and Apple Watches, by name; or why devicectl couldn't say.
    static func list() async -> Result<[Device], DeviceError> {
        let (code, out, json) = await run(["list", "devices"], timeout: 60)
        guard code == 0, let json else { return .failure(DeviceError(code: code, output: out)) }
        return .success(parseList(json))
    }

    static func parseList(_ json: [String: Any]) -> [Device] {
        let devices = ((json["result"] as? [String: Any])?["devices"] as? [[String: Any]]) ?? []
        return devices.compactMap { d -> Device? in
            let hardware = d["hardwareProperties"] as? [String: Any] ?? [:]
            let connection = d["connectionProperties"] as? [String: Any] ?? [:]
            let properties = d["deviceProperties"] as? [String: Any] ?? [:]
            // An unpaired device (one that no longer trusts this Mac, plugged in) comes without its reality or
            // marketing name; Simulators always say they're simulated.
            let trusted = connection["pairingState"] as? String != "unpaired"
            guard (hardware["reality"] as? String ?? (trusted ? nil : "physical")) == "physical",
                  let kind = hardware["deviceType"] as? String, kinds.contains(kind),
                  let udid = hardware["udid"] as? String,
                  let id = d["identifier"] as? String else { return nil }
            // Connecting: the tunnel is coming up, as it does each time a device is asked something after a while.
            let state = connection["tunnelState"] as? String
            return Device(id: id, udid: udid, name: properties["name"] as? String ?? (kind == "appleWatch" ? "Apple Watch" : kind),
                          model: hardware["marketingName"] as? String,
                          here: trusted && ["connected", "disconnected", "connecting"].contains(state),
                          cable: connection["transportType"] as? String == "wired",
                          lastConnection: date(connection["lastConnectionDate"] as? String),
                          trusted: trusted, kind: kind, osVersion: properties["osVersionNumber"] as? String,
                          wifiHost: wifiHost(connection["potentialHostnames"] as? [String] ?? [], id: id, udid: udid))
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// The device's name on the Wi-Fi: CoreDevice looks for "Stellas-phone.coredevice.local" (and the same by its
    /// identifier and udid), and the phone announces itself for syncing as "Stellas-phone.local".
    static func wifiHost(_ hostnames: [String], id: String, udid: String) -> String? {
        let suffix = ".coredevice.local"
        return hostnames.lazy.map { $0.lowercased() }
            .first { $0.hasSuffix(suffix) && ![id.lowercased(), udid.lowercased()].contains(String($0.dropLast(suffix.count))) }
            .map { String($0.dropLast(suffix.count)) + ".local" }
    }

    /// devicectl's "2026-12-01T20:42:00.000Z".
    static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    /// Whether a device's screen is locked now (it would need its passcode); nil when it doesn't answer. Asked twice
    /// if need be: the first ask after the device's tunnel has been idle often fails while the tunnel comes up. A
    /// device that answers does so in a second or two, so each ask gets 8 seconds: under half a minute in all for one
    /// that doesn't, while its spinner shows.
    static func locked(udid: String) async -> Bool? {
        for _ in 0..<2 {
            let (code, _, json) = await run(["device", "info", "lockState", "--device", udid, "--timeout", "8"],
                                            timeout: 12)
            if code == 0, let value = (json?["result"] as? [String: Any])?["passcodeRequired"] as? Bool {
                return value
            }
        }
        return nil
    }

    /// A screenshot of a device's screen, saved at path; nil when it worked, else why not. Taken again (three tries
    /// in all, while under a minute has gone) when the connection drops: a watch's often does while it comes up, and
    /// works a moment later. A drop can take 45 seconds to come, so the minute keeps the spinner from going for long.
    static func screenshot(udid: String, to path: String) async -> String? {
        let start = Date()
        var error: DeviceError?
        for attempt in 0..<3 {
            if attempt > 0 {
                guard Date().timeIntervalSince(start) < 60 else { break }
                try? await Task.sleep(nanoseconds: UInt64(retryPause * 1_000_000_000))
            }
            let (code, out, _) = await run(["device", "capture", "screenshot", "--device", udid, "--destination", path,
                                            "--timeout", "60"], timeout: 120)
            if code == 0 && FileManager.default.fileExists(atPath: path) { return nil }
            error = DeviceError(code: code, output: out)
            if error?.dropped != true { break }
        }
        return error?.reason
    }

    /// How long to wait before trying again after the connection dropped (none in the tests).
    static var retryPause: TimeInterval = 2

    /// Which way a clipboard goes: from the device to this Mac (Copy) or from this Mac to the device (Paste).
    enum Clipboard: String {
        case fromDevice = "from"
        case toDevice = "to"
    }

    /// Moves the whole clipboard, every item and type, between this Mac and a device: what it moved, or why not.
    /// all-resolved sends the data itself, not promises of it, so devicectl exits at once (with promises, `from`
    /// stays running to hand the data over when something pastes).
    static func clipboard(_ direction: Clipboard, udid: String) async -> Result<Clip, DeviceError> {
        let (code, out, json) = await run(["device", "pasteboard", "transfer", direction.rawValue, "--device", udid,
                                           "--data-policy", "all-resolved", "--timeout", "30"], timeout: 60)
        guard code == 0, let json else { return .failure(DeviceError(code: code, output: out)) }
        return .success(parseClip(json))
    }

    static func parseClip(_ json: [String: Any]) -> Clip {
        let result = json["result"] as? [String: Any] ?? [:]
        return Clip(items: result["itemCount"] as? Int ?? 0, types: result["types"] as? [String] ?? [])
    }

    /// What's on a device's clipboard now, without moving it: how many items and the first one's types (half a
    /// second; no data comes across). Nil when the device doesn't answer.
    static func clipboardInfo(udid: String) async -> Clip? {
        let (code, _, json) = await run(["device", "pasteboard", "info", "--device", udid, "--timeout", "20"],
                                        timeout: 40)
        guard code == 0, let json else { return nil }
        return parseClipboardInfo(json)
    }

    /// `pasteboard info`'s answer: {"result": {"items": [{"flavors": [{"type": "public.utf8-plain-text"}, …]}, …]}}.
    static func parseClipboardInfo(_ json: [String: Any]) -> Clip? {
        guard let items = (json["result"] as? [String: Any])?["items"] as? [[String: Any]] else { return nil }
        let flavors = items.first?["flavors"] as? [[String: Any]] ?? []
        return Clip(items: items.count, types: flavors.compactMap { $0["type"] as? String })
    }

    /// Opens a URL on a device, in whatever app handles it (Safari for web links, an app for its own scheme); nil when
    /// it opened, else why not. A locked device asks for its passcode first and devicectl waits for that, so this
    /// waits up to a minute.
    static func open(_ url: URL, udid: String) async -> String? {
        let (code, out, _) = await run(["device", "process", "openURL", url.absoluteString, "--device", udid,
                                        "--timeout", "60"], timeout: 90)
        return code == 0 ? nil : DeviceError(code: code, output: out).reason
    }

    /// What every devicectl command goes through: (args, timeout) → (exit status, its output, the JSON or nil). The
    /// real devicectl, unless the tests put a fake one here.
    typealias Runner = ([String], TimeInterval) async -> (Int32, String, [String: Any]?)
    static var runner: Runner = devicectl

    static func run(_ args: [String], timeout: TimeInterval) async -> (Int32, String, [String: Any]?) {
        await runner(args, timeout)
    }

    /// devicectl with --json-output: (exit status, its output, the JSON or nil).
    static func devicectl(_ args: [String], timeout: TimeInterval) async -> (Int32, String, [String: Any]?) {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("devicesquad-\(UUID().uuidString).json").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        let (code, out) = await Shell.run("/usr/bin/xcrun", ["devicectl"] + args + ["--json-output", path],
                                          timeout: timeout)
        let json = FileManager.default.contents(atPath: path)
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        return (code, out, json)
    }
}

/// Which devices are on this Mac's Wi-Fi, whether or not Xcode can reach them. An iPhone or iPad announces itself
/// there for syncing (Bonjour's _apple-mobdev2._tcp) even after it stops announcing itself to Xcode
/// (_remotepairing._tcp), which one sometimes does for hours: so one Xcode can't reach that's still announcing is on
/// the Wi-Fi. Unlocking it didn't bring one back; plugging it in for a moment did, and it stayed on the Wi-Fi after.
enum WiFi {
    /// Which of the wanted names are announcing themselves on the Wi-Fi. The real browse, unless the tests put a fake
    /// one here.
    static var browser: (Set<String>) async -> Set<String> = browse

    /// The wanted devices that are on the Wi-Fi, by their names there ("stellas-phone.local"), lowercased. Nothing is
    /// asked of the network when none are wanted.
    static func hosts(_ wanted: Set<String>) async -> Set<String> {
        wanted.isEmpty ? [] : await browser(wanted)
    }

    /// Listens for the announcements for a few seconds (they come within a second): `dns-sd -Z` gives each one's
    /// SRV record, which names its host. Only the hosts still on the Wi-Fi count: the answers come from this Mac's
    /// Bonjour cache, which keeps a phone's announcements for a while after it has left.
    static func browse(_ wanted: Set<String>) async -> Set<String> {
        let (_, out) = await Shell.run("/usr/bin/dns-sd", ["-Z", "_apple-mobdev2._tcp", "local."], timeout: 3)
        return await present(parseHosts(out), of: wanted)
    }

    /// The wanted hosts still on the Wi-Fi, all asked at once. The others on the network, someone else's say, are
    /// never pinged.
    static func present(_ hosts: Set<String>, of wanted: Set<String>,
                        isHere: @escaping @Sendable (String) async -> Bool = { await isHere($0) }) async -> Set<String> {
        await withTaskGroup(of: String?.self) { group in
            for host in hosts.intersection(wanted) { group.addTask { await isHere(host) ? host : nil } }
            return await group.reduce(into: []) { found, host in if let host { found.insert(host) } }
        }
    }

    /// Whether the host is still on the Wi-Fi: pings it for a few seconds, stopping at the first answer.
    static func isHere(_ host: String) async -> Bool {
        let (status, out) = await Shell.run("/sbin/ping", ["-c", "5", "-i", "1", "-t", "5", "-o", host], timeout: 7)
        return pingFound(status: status, output: out)
    }

    /// A phone asleep on the Wi-Fi often doesn't answer a ping, but this Mac still finds it there, so the pings just go
    /// unanswered (exit 2). One that has left can't be found: "Host is down" or "No route to host". Nor can a name
    /// that no longer resolves (exit 68).
    static func pingFound(status: Int32, output: String) -> Bool {
        if status == 0 { return true }
        return status == 2 && !output.contains("Host is down") && !output.contains("No route to host")
    }

    /// `… SRV     0 0 32498 Stellas-phone.local. ; Replace with …`: the host after the port.
    static func parseHosts(_ text: String) -> Set<String> {
        Set(text.split(separator: "\n").compactMap { line -> String? in
            let words = line.split(separator: ";", maxSplits: 1).first?.split(separator: " ") ?? []
            guard let srv = words.firstIndex(of: "SRV"), srv + 4 < words.count else { return nil }
            let host = words[srv + 4].lowercased()
            return host.hasSuffix(".") ? String(host.dropLast()) : host
        })
    }
}

/// What a clipboard transfer moved: how many items, and their types (UTIs, the first item's first).
struct Clip: Equatable {
    let items: Int
    let types: [String]

    /// "text", "an image", "a link", "3 items", "nothing": by the first type, which is what pastes.
    var what: String {
        if items == 0 { return "nothing" }
        if items > 1 { return "\(items) items" }
        guard let type = types.first else { return "1 item" }
        if type.contains("url") { return "a link" }
        if ["png", "jpeg", "tiff", "heic", "gif", "image"].contains(where: type.contains) { return "an image" }
        if ["text", "rtf", "html"].contains(where: type.contains) { return "text" }
        return "1 item"
    }
}

/// A devicectl run that failed, and why, in a few words.
struct DeviceError: Error, Equatable {
    let code: Int32
    let output: String

    /// The connection to the device dropped, or came up and went again: trying again often works.
    var dropped: Bool {
        output.range(of: "reset by peer|interrupted|NWError|tunnel|could not be established|disconnected immediately",
                     options: [.regularExpression, .caseInsensitive]) != nil
    }

    var reason: String {
        let text = output
        func has(_ pattern: String) -> Bool { text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
        if code == -1 || code == 127 || has("unable to find utility|xcrun: error") {
            return "devicectl isn't available: install Xcode"
        }
        if has("locked|10003") { return "it's locked: unlock it" }
        if has("10007|default application") { return "no app on it opens that kind of link" }
        if has("4016|unavailable|not (be )?found|no device|timed out|timeout") {
            return "it's not answering: wake it, same Wi-Fi, or a cable"
        }
        if dropped { return "the connection dropped: try again" }
        let lines = text.split(separator: "\n").map(String.init)
        let line = lines.first { $0.range(of: "error|failed", options: [.regularExpression, .caseInsensitive]) != nil }
            ?? lines.last ?? "exit \(code)"
        return String(line.trimmingCharacters(in: .whitespaces).prefix(120))
    }
}

enum Shell {
    /// Runs a command off the main thread, killed after timeout: (exit status, stdout and stderr). Its output goes to a
    /// file, not a pipe: reading a pipe waits until every process holding it has closed it, and devicectl can leave
    /// one behind that does neither, so a pipe could keep this waiting long after devicectl was gone (and the menu's
    /// spinners with it). A command that ignores being asked to stop is killed outright a few seconds later.
    static func run(_ path: String, _ args: [String], timeout: TimeInterval) async -> (Int32, String) {
        let (code, data) = await data(path, args, timeout: timeout)
        return (code, String(decoding: data, as: UTF8.self))
    }

    /// The same, with the output as it came: a picture, say.
    static func data(_ path: String, _ args: [String], timeout: TimeInterval) async -> (Int32, Data) {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .utility).async {
                let file = FileManager.default.temporaryDirectory
                    .appendingPathComponent("devicesquad-\(UUID().uuidString).out")
                defer { try? FileManager.default.removeItem(at: file) }
                guard FileManager.default.createFile(atPath: file.path, contents: nil),
                      let output = try? FileHandle(forWritingTo: file) else {
                    done.resume(returning: (-1, Data("couldn't make a file for the output".utf8)))
                    return
                }
                let process = Process()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = args
                process.standardOutput = output
                process.standardError = output
                process.standardInput = FileHandle.nullDevice
                do { try process.run() } catch {
                    try? output.close()
                    done.resume(returning: (-1, Data(error.localizedDescription.utf8)))
                    return
                }
                try? output.close()  // the command has its own copy
                let stop = DispatchWorkItem { if process.isRunning { process.terminate() } }
                let kill = DispatchWorkItem { if process.isRunning { Darwin.kill(process.processIdentifier, SIGKILL) } }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: stop)
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout + 3, execute: kill)
                process.waitUntilExit()
                stop.cancel()
                kill.cancel()
                let data = (try? Data(contentsOf: file)) ?? Data()
                done.resume(returning: (process.terminationStatus, data))
            }
        }
    }

    /// A command left running until it ends by itself or is stopped, its output (stdout and stderr) kept for then.
    final class Running: @unchecked Sendable {
        private let process = Process()
        private let lock = NSLock()
        private var result: (Int32, String)?
        private var waiting: [CheckedContinuation<(Int32, String), Never>] = []

        /// environment: added to this app's own.
        init(_ path: String, _ args: [String], environment: [String: String] = [:]) throws {
            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent("devicesquad-\(UUID().uuidString).out")
            try Data().write(to: file)
            let output = try FileHandle(forWritingTo: file)
            defer { try? output.close() }  // the command has its own copy
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = args
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
            process.standardOutput = output
            process.standardError = output
            process.standardInput = FileHandle.nullDevice
            process.terminationHandler = { [self] process in  // holds on to this until the command ends
                let data = (try? Data(contentsOf: file)) ?? Data()
                try? FileManager.default.removeItem(at: file)
                let result = (process.terminationStatus, String(decoding: data, as: UTF8.self))
                let waiters = lock.withLock { () -> [CheckedContinuation<(Int32, String), Never>] in
                    self.result = result
                    defer { waiting = [] }
                    return waiting
                }
                process.terminationHandler = nil
                waiters.forEach { $0.resume(returning: result) }
            }
            do { try process.run() } catch {
                process.terminationHandler = nil
                try? FileManager.default.removeItem(at: file)
                throw error
            }
        }

        var pid: pid_t { process.processIdentifier }

        /// Its exit status and output, once it has ended.
        var finished: (Int32, String)? { lock.withLock { result } }

        /// Waits for it to end.
        func exit() async -> (Int32, String) {
            await withCheckedContinuation { done in
                let result = lock.withLock { () -> (Int32, String)? in
                    if self.result == nil { waiting.append(done) }
                    return self.result
                }
                if let result { done.resume(returning: result) }
            }
        }

        func stop() { if process.isRunning { process.terminate() } }
    }
}
