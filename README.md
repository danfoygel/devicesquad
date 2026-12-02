# DeviceSquad

**All your iPhones and iPads, one click away in the menubar.**

If you build iOS apps, you probably have a pile of test devices: your own phone, an older iPhone for testing, an iPad,
a beta device. DeviceSquad answers the questions you keep picking them up to check: *which ones are around? Which ones
are locked? When did I last see that old iPad?* And it lets you grab a screenshot or a screen recording from any of
them without touching the device, AirDropping files or opening Xcode's windows yourself.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/demo-dark.png">
    <img src="docs/demo.png" width="800" alt="The DeviceSquad menu: five devices, each with when it was last seen and Screenshot, Record, Mirror, Copy, Paste and Open URL buttons">
  </picture>
</p>

## Why it's useful

- **See every device at once.** A green dot means it's on your Wi-Fi or plugged in and ready to use. Grey means it's
  away, with when it was last seen ("3h ago", "Nov 25"), so you know where to look for it.
- **Know before you reach for it.** A lock by the name means the screen is locked, so you'll need to unlock it before
  you can test anything.
- **Screenshots in one click.** Click **Screenshot** and the picture is saved on your Mac right away,
  next to your other screenshots (`Beta iPhone 2026-12-01 at 14.17.41.png`). No AirDrop, no Photos sync. Tick
  **Show files** at the bottom of the menu to have each screenshot and recording open once it's saved.
- **Screen recordings of real devices.** Click **Record**, use the app on the phone, click **Stop**: you get an
  `.mp4` on your Mac. Good for bug reports, demos and App Store previews. (Xcode can only record Simulators.)
- **Move the clipboard both ways.** **Copy** puts the device's clipboard on your Mac's; **Paste** puts your Mac's
  clipboard on the device's. Text, links and images all go across in about half a second, and a line under the list
  says what went. It works with any paired device, whatever Apple ID it's signed in to: no Universal Clipboard needed.
  **Copy** is greyed out while the device's clipboard is empty (it checks each time the menu opens), and **Paste** until
  your Mac's clipboard has something a device can take (not files copied in Finder).
- **Open a link on the phone.** Copy a link on your Mac, click **Open URL** (greyed out until there's a link on your
  clipboard), and it opens on that device: a web page in Safari, or an app's own link (`myapp://settings`) in that
  app. Handy for testing deep links. If the device is locked it asks for the passcode first, then opens the link.
- **A live mirror.** Click **Mirror** to see the device's screen on your Mac in Xcode's Device Hub, locked or not,
  with Home, Screenshot and Rotate buttons. Click and drag on it to tap and swipe on the device. Handy for demos,
  pairing or a screen share. (How it differs from macOS's iPhone Mirroring is [below](#mirror-vs-iphone-mirroring).)
- **Battery at a glance (optional).** Tick **Battery** at the bottom of the menu to add a Battery column: how full
  each device's battery is, and whether it's charging (green) or in Low Power Mode (yellow). devicectl can't ask a
  device for its battery, so each time the menu opens DeviceSquad takes a screenshot, reads the battery from the top
  of it, and deletes it: nothing else on the screen is kept. With Battery Percentage turned on in the device's
  Settings it shows the exact number; otherwise it measures the icon (`~67%`, good to a few percent). A device that's
  away, or whose status bar wasn't showing (an app hides it, or the screen is off), shows its last reading, faded.
  Off by default.
- **Names that make sense.** Right-click a device to rename it ("QA iPhone" instead of "iPhone"), or hide one you
  don't use.
- **Nothing to set up.** Any iPhone or iPad you've paired with Xcode is already in the list. No accounts, no app on
  the phone, no cables required.

<p align="center">
  <img src="docs/demo-recording.png" width="800" alt="Recording the QA iPhone's screen (Stop 0:43), with a line saying a screenshot of the Beta iPhone was just saved">
</p>

## Install

You need a Mac with macOS 13 or later and Xcode installed. Then:

```bash
./build.sh --install
```

This builds DeviceSquad, puts it in `~/Applications` and opens it. Look for the iPhone icon in your menubar. Tick
**Open at login** in its menu to keep it there.

If a device isn't listed, pair it with Xcode once (Window › Devices and Simulators, or Device Hub). It shows up in
DeviceSquad from then on.

### Mirror vs. iPhone Mirroring

**Mirror** opens Xcode's Device Hub, which isn't the same as macOS's iPhone Mirroring app:

| | Mirror (Device Hub) | macOS iPhone Mirroring |
| --- | --- | --- |
| Device locked? | Either: someone can hold and use it while you watch | Must be locked; unlocking it ends the session |
| Which devices | Any iPhone or iPad paired with Xcode, whoever's Apple ID it's on | Your own iPhone, on the same Apple ID as the Mac |
| How many at once | Several, each in its own window | One |
| Control from the Mac | Click and drag to tap and swipe | Full use: trackpad, keyboard, the phone's sound |
| Needs | Xcode, Developer Mode, a paired device | Nothing to install: it comes with macOS |
| Won't show | While the camera or microphone is in use; on older iOS versions and some models | — |

So Mirror is for *watching* devices, especially other people's or several at once; iPhone Mirroring is for *using*
your own phone when it's out of reach.

### Screen recording

Recording needs macOS 15 or later and the Screen Recording permission, which DeviceSquad asks for the first time you
click **Record**. The menubar icon gets a red dot while a recording is going, and quitting DeviceSquad saves it first.

If Record keeps saying it needs the permission even though it's turned on, remove DeviceSquad in System Settings ›
Privacy & Security › Screen & System Audio Recording and turn it on again.

## Good to know

- Screenshots and recordings are saved where macOS saves your screenshots (the Desktop, unless you changed it). The
  first screenshot asks for access to that folder.
- The list appears the moment you open the menu, then updates in a second or two. DeviceSquad also checks quietly
  every 5 minutes so "last seen" stays accurate. Checking never wakes a device.
- Hiding a device only takes it out of the menu: it stays paired with your Mac, and nothing changes on the device.
  To get it back, tick **Show hidden** at the bottom of the menu, then right-click it and choose **Show in the list**.
- Tick **Compact** at the bottom of the menu for a narrower menu: the buttons show only their icons (hover over one
  to see what it does).
- Apple Watches, Apple TVs and Simulators aren't listed.

## For developers

```bash
./build.sh            # builds build/DeviceSquad.app
./build.sh --install  # also installs it into ~/Applications and opens it
swift test
```

`build.sh` signs the app with your Apple Development certificate when you have one, so macOS keeps the Screen
Recording permission across rebuilds (an ad hoc signature looks like a new app each time).

To check the layout without clicking, `DeviceSquad.app/Contents/MacOS/DeviceSquad --snapshot <dir>` draws the menu
with your real devices to `loading.png`, `menu.png`, `menu-dark.png` and `menu-live.png`, then quits. Add `--demo` to
draw made-up devices instead (`demo.png`, `demo-dark.png`, `demo-recording.png`, `demo-compact.png`): that's how the screenshots in
`docs/` are made.

DeviceSquad keeps its state (the last list, last-seen times, nicknames, hidden devices, whether the menu is compact,
and with Battery ticked each device's last battery reading) in its user defaults
(`local.devicesquad`).

### How it works

Everything comes from `xcrun devicectl`, the same source as Xcode's Device Hub.

| What | How |
|---|---|
| The devices | `xcrun devicectl list devices --json-output <file>`: physical iPhones and iPads; on the network when the tunnel is `connected` or `disconnected` (not `unavailable`), on a cable when the transport is `wired` |
| Locked | `xcrun devicectl device info lockState --device <udid>`: `passcodeRequired`, asked twice if the first fails while the tunnel comes up |
| Screenshot | `xcrun devicectl device capture screenshot --device <udid> --destination <path>` |
| Copy, Paste | `xcrun devicectl device pasteboard transfer from` (Copy) or `to` (Paste) `--device <udid> --data-policy all-resolved`: all-resolved sends the data itself rather than promises of it, so devicectl exits at once instead of staying to hand it over later |
| Open URL | `xcrun devicectl device process openURL <url> --device <udid>`, with the link on the Mac's clipboard (a bare `apple.com/…` is taken as https). On a locked device iOS asks for the passcode and devicectl waits, so it waits up to a minute |
| Battery | `xcrun devicectl device capture screenshot` to a temporary file, deleted once read. Only the top of it is looked at: the battery is the rounded bar at the right end of the status bar, its solid fill (white or black; green while charging, yellow in Low Power Mode, red when low) as long as the level, the rest see-through. The percentage in or beside it, when shown, is read with Vision and used when it agrees with the fill |
| Mirror | opens `devices://device/open?id=<CoreDevice identifier>` (devicectl's `screenViewingURL`), which Device Hub handles |
| Record | a real iPhone's screen can't be recorded directly (`devicectl`'s screen-record and Device Hub's Record Screen are for Simulators only), so it opens the mirror, finds its window (titled with the device's name when the window server says so, else the Device Hub window that opened, else the one the mirror URL brought to the front) and records it with ScreenCaptureKit's `SCRecordingOutput` |

## License

MIT: see [LICENSE](LICENSE).
