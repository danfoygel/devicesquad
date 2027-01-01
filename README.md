# DeviceSquad

**All your iPhones, iPads and Android phones, one click away in the menubar.**

If you build iOS apps, you probably have a pile of test devices: your own phone, an older iPhone for testing, an iPad,
a beta device. DeviceSquad answers the questions you keep picking them up to check: *which ones are around? Which ones
are locked? When did I last see that old iPad?* And it lets you grab a screenshot or a screen recording from any of
them without touching the device, AirDropping files or opening Xcode's windows yourself.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/demo-dark.png">
    <img src="docs/demo.png" width="800" alt="The DeviceSquad menu: six devices, one of them an Android phone, each with when it was last seen and Screenshot, Long Shot, Record, Mirror, Copy, Paste and Open URL buttons">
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
- **Long screenshots, hands-off.** Click **Long Shot** and DeviceSquad scrolls the page on the device itself, from
  the top to the bottom, taking a screenshot every swipe, then stitches them into one tall picture: a whole settings
  screen, chat or web page, in any app. The status bar and any bars at the top and bottom of the screen appear
  once. It saves the page twice: `…-tall.png`, one long column, and `…-wide.png`, the same cut into screen-sized
  pages side by side, each cut in a blank gap (between lines, paragraphs or pictures) so no text is sliced in half.
  Click **Stop** to save what it has so far.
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
- **Names that make sense.** Right-click a device to rename it ("QA iPhone" instead of "iPhone"), or hide one you
  don't use.
- **Nothing to set up.** Any iPhone or iPad you've paired with Xcode is already in the list (new device? See
  [Pairing a device](#pairing-a-device)). No accounts, no app on the phone, no cables required.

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

If a device isn't listed, pair it with your Mac once: see [Pairing a device](#pairing-a-device).

### Pairing a device

DeviceSquad lists every iPhone and iPad that Xcode has paired with this Mac, and its buttons work on the ones with
Developer Mode turned on. To set up a new one, you connect it once with a cable:

1. **Plug the device into your Mac** with a USB cable, and unlock it.
2. **Trust the Mac.** The device asks *Trust This Computer?*: tap **Trust** and enter its passcode. (No prompt? Unplug
   it and plug it in again while it's unlocked.)
3. **Open Xcode's Devices window**: in Xcode, Window › Devices and Simulators (or Device Hub), and click the device in
   the list on the left. A device that hasn't been used with Xcode before says **Enable Developer Mode**: that's the
   next step. (If Xcode starts "Preparing iPhone for development…" instead, Developer Mode is already on: skip to
   step 5.)
4. **Turn on Developer Mode** on the device: open **Settings › Privacy & Security**, scroll to the bottom, tap
   **Developer Mode**, turn it on and tap **Restart**. When it has restarted, unlock it, tap **Turn On** and enter the
   passcode. (The setting only appears once the device has been plugged into a Mac with Xcode, which is why it comes
   after step 3.)
5. **Let Xcode get it ready.** Back in the Devices window, Xcode spends a few minutes preparing the device for
   development. Leave it plugged in until that's done.
6. **Open DeviceSquad's menu.** The device is in the list within a second or two.

Without Developer Mode the device is still listed, and DeviceSquad can tell whether it's locked, but **Screenshot**,
**Long Shot**, **Record**, **Mirror**, **Copy**, **Paste** and **Open URL** don't work: iOS only lets Xcode's
developer tools onto a device with Developer Mode on. If you turn it off later, the device stays paired, but those
buttons stop working until you turn it on again.

That's it: you can unplug it now. Whenever it's on the same Wi-Fi as your Mac it has a green dot and every button
works, no cable needed. (If the Devices window shows a **Connect via network** box for it, make sure it's ticked.)

To check from Terminal, `xcrun devicectl list devices` lists what's paired: if the device is there, it's in DeviceSquad
too.

A device can lose its pairing, after some iOS updates or a reset of its Location & Privacy settings. DeviceSquad still
lists it but says **Doesn't trust this Mac** under its name, and its buttons are greyed out. Do the steps above again
to pair it back.

### Android phones

Android phones and tablets are in the same list, with the same buttons. They need Google's `adb` on the Mac (Android
Studio's is used if you have it), and [scrcpy](https://github.com/Genymobile/scrcpy) for **Mirror**:

```bash
brew install --cask android-platform-tools
brew install scrcpy
```

Then, once for each phone:

1. **Turn on Developer options**: in **Settings › About phone**, tap **Build number** seven times.
2. **Turn on USB debugging** in **Settings › System › Developer options**. (Some makers put these elsewhere.)
3. **Plug it in**, unlock it, and tap **Allow** when it asks *Allow USB debugging?* Until you do, DeviceSquad says **Tap
   Allow on it** under its name.

   Tick **Always allow from this computer**: the Wi-Fi needs it.

To use it without the cable (Android 11 or later), open DeviceSquad's menu while it's plugged in and on the same Wi-Fi as
your Mac (a guest network usually can't reach it). DeviceSquad turns on the phone's **Wireless debugging**; the first time on each network the phone asks, so tick
**Always allow on this network** and tap **Allow**. Then unplug it. If the Mac asks whether DeviceSquad can find
devices on your local network, click **Allow**, then open the menu again. It's the same row in the menu either way, and takes a
few seconds to turn green when you open the menu. DeviceSquad also connects to it again by itself when it opens and when
your Mac wakes, trying for a couple of minutes if the phone is slow to answer. Android turns Wireless debugging off when the phone restarts or changes
network: plug it in and open the menu again.

#### Keeping Wireless debugging on

Android also turns Wireless debugging off each time the phone moves to another Wi-Fi access point, even on the same
network, so on a mesh Wi-Fi it can go off when you walk to another room. **Debug Keeper** ([android/](android)) is a small
app for the phone that turns it back on. Plug the phone in and run:

```bash
android/install.sh
```

It needs Java and Android's build tools, and tells you how to get them if they're missing.

- **Allow each access point once.** Android asks the first time on each one, and no app can answer for you: tick
  **Always allow on this network** and tap **Allow**. If you tap no, Debug Keeper leaves it at least half an hour before
  trying again, unless you open the app or the phone rejoins the Wi-Fi.
- **To let it stay off**, turn off the switch in the app, or Developer options. While the switch is on, it also turns
  Wireless debugging back on when you turn it off yourself in Settings.
- **It's for a test phone on Wi-Fi you trust.** Only computers the phone has allowed can use it, but it's listening
  whenever it's on a network you've allowed.
- It shows a silent notification, which Android requires of an app that keeps running. After a restart it starts once
  you've unlocked the phone, which can take a minute or two, and turns Wireless debugging off and on once so that your
  Mac can find the phone.

What's different from an iPhone:

- **Screenshot** and **Record** turn the screen on if it's off. Screens an app protects (a banking app, a film) come out
  black.
- **Record** is made by the phone itself: no mirror and no Screen Recording permission. It has no sound, and a stretch
  at the end where nothing on the screen moves is left out. Older versions of Android stop after 3 minutes, and the
  menu says so; newer ones can go on for 3 hours.
- **Long Shot** needs no mirror or Accessibility permission, and leaves your pointer alone. It starts from where the page
  is, so scroll it to the top first.
- There's no **Copy** or **Paste**: Android keeps its clipboard from other tools. **Mirror** shares it, for text: what you
  copy on the phone goes to your Mac, and ⌘V in the mirror pastes from your Mac.
- **Open URL** on a locked phone opens the link behind the lock screen: unlock it to see it.
- `adb` only knows the phones connected now, so DeviceSquad remembers the others itself. Hide one you no longer have.
  Emulators aren't listed.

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
click **Record**. The menubar icon gets a red dot while a recording is going (and while a screenshot or long screenshot is being taken), and quitting DeviceSquad saves a recording first.

If Record keeps saying it needs the permission even though it's turned on, remove DeviceSquad in System Settings ›
Privacy & Security › Screen & System Audio Recording and turn it on again.

### Long screenshots

Long Shot scrolls the device through its mirror in Device Hub, which lets a paired Mac control the device, so
DeviceSquad needs the Accessibility permission to send the mirror its swipes. It asks the first time you click
**Long Shot**: turn DeviceSquad on in System Settings › Privacy & Security › Accessibility, then click it again.

Device Hub only takes swipes that come as if from the mouse, so while it scrolls the mirror comes to the front and the
pointer jumps to it for each swipe (half a second), then back to where it was. Leave the mouse alone until it's done,
or open DeviceSquad's menu: that pauses the scrolling, so you can click **Stop**. If another window covers the mirror,
it stops and saves what it has.

It starts by tapping the status bar, which takes most pages to the top, and stops when a swipe no longer moves the
page (or after 100 screenshots). Each swipe scrolls about a third of a screen, and a screenshot takes about 2½
seconds, so a long web page takes a minute or two; the first screenshot waits for iOS's "viewed remotely" banner to
go. A screenshot that doesn't line up with the one before (a notification slid over it) is taken again a moment
later. If something on the page changes while it scrolls (an ad, a video, a carousel), the screenshot is joined where
the swipes before it lined up, and the menu says the picture may have a gap. Some pages reload every few minutes, which
takes them back to the top: Long Shot notices, scrolls back down to where it was without keeping anything, and
carries on.

## Good to know

- Screenshots and recordings are saved where macOS saves your screenshots (the Desktop, unless you changed it). The
  first screenshot asks for access to that folder.
- The list appears the moment you open the menu, then updates in a second or two. DeviceSquad also checks quietly
  every 5 minutes so "last seen" stays accurate. Checking never wakes a device.
- Hiding a device only takes it out of the menu: it stays paired with your Mac, and nothing changes on the device.
  To get it back, tick **Show hidden** at the bottom of the menu, then right-click it and choose **Show in the list**.
- Tick **Compact** at the bottom of the menu for a narrower menu: the buttons show only their icons (hover over one
  to see what it does).
- Apple Watches paired with Xcode are listed too, with whether they're locked and when they were last seen. A watch
  has no clipboard, so it has no **Copy** or **Paste**, and **Long Shot** and **Open URL** are greyed out. Device
  Hub can only mirror a watch on watchOS 27 or later, so on an older watch **Mirror** and **Record** are greyed out
  too. A watch turns its Wi-Fi off soon after its screen goes dark, so wake it first: a screenshot can take 15 seconds
  or so while it connects. Apple TVs and Simulators aren't listed.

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

To look into a long screenshot that came out wrong, `log stream --predicate 'subsystem == "local.devicesquad"'` shows
how each screenshot lined up with the one before, and `defaults write local.devicesquad keepLongShotFrames -bool true`
keeps every screenshot a long shot takes in a `…-frames` folder next to the picture.

`swift test` checks Long Shot on made-up screenshots. To check it against real iOS rendering (a large title that
collapses, a floating tab bar, the scroll bar, a notification banner, an ad that changes, a page that jumps back to
the top), there's a test that runs it in the iOS Simulator, skipped unless you ask for it (it takes a couple of
minutes):

```bash
DEVICESQUAD_SIMULATOR_TESTS=1 swift test --filter SimulatorTests
```

It builds a small test app (`Tests/SimulatorApp`, a long page that scrolls when told to), opens it on a booted iPhone
simulator (or boots one; `DEVICESQUAD_SIMULATOR=<name or udid>` picks it; two-screen iPhones aren't supported), and runs Long Shot's real capture loop with
the simulator standing in for the device: `simctl io screenshot` for devicectl's screenshots, and a Darwin
notification that scrolls the app for each swipe. The stitched picture has to be the page itself, row for row. Each
run scrolls by different amounts; it prints its seed, and `DEVICESQUAD_SIMULATOR_SEED=<n>` repeats it. What it made
is left in `.build/simulator-test`.

DeviceSquad keeps its state (the last list, last-seen times, nicknames, hidden devices and whether the menu is compact) in its user defaults
(`local.devicesquad`).

### How it works

For iPhones, iPads and Apple Watches everything comes from `xcrun devicectl`, the same source as Xcode's Device Hub.

| What | How |
|---|---|
| The devices | `xcrun devicectl list devices --json-output <file>`: physical iPhones, iPads and Apple Watches; on the network when the tunnel is `connected` or `disconnected` (not `unavailable`), on a cable when the transport is `wired` |
| Locked | `xcrun devicectl device info lockState --device <udid>`: `passcodeRequired`, asked twice if the first fails while the tunnel comes up |
| Screenshot | `xcrun devicectl device capture screenshot --device <udid> --destination <path>` |
| Copy, Paste | `xcrun devicectl device pasteboard transfer from` (Copy) or `to` (Paste) `--device <udid> --data-policy all-resolved`: all-resolved sends the data itself rather than promises of it, so devicectl exits at once instead of staying to hand it over later |
| Open URL | `xcrun devicectl device process openURL <url> --device <udid>`, with the link on the Mac's clipboard (a bare `apple.com/…` is taken as https). On a locked device iOS asks for the passcode and devicectl waits, so it waits up to a minute |
| Mirror | opens `devices://device/open?id=<CoreDevice identifier>` (devicectl's `screenViewingURL`), which Device Hub handles |
| Long Shot | opens the mirror, taps its status bar (to the top), then takes turns: `devicectl device capture screenshot` (the full-resolution screen) and a slow swipe up the mirror window (mouse events through the login session, with the mirror brought to the front through accessibility and the pointer put back after; holding still before letting go so the page doesn't fling), until a screenshot matches the one before; one that doesn't line up with the one before is taken again a moment later, and if it still doesn't, joined at the distance the other swipes scrolled. The screenshots are lined up by where their rows match and joined halfway down each overlap, so bars floating over the page don't repeat; each row's right edge comes from whichever overlapping screenshot has no scroll bar there. `-wide.png` cuts the tall picture into pages no taller than the screen, choosing the cuts together: each in a row that's blank all the way across (as far from text as the gap allows), each page as full as it can be from the top down, and through something only when a whole screen's height has no gap; shorter pages are filled out with their own background |
| Record | a real iPhone's screen can't be recorded directly (`devicectl`'s screen-record and Device Hub's Record Screen are for Simulators only), so it opens the mirror, finds its window (titled with the device's name when the window server says so, else the Device Hub window that opened, else the one the mirror URL brought to the front) and records it with ScreenCaptureKit's `SCRecordingOutput` |

For Android devices it comes from `adb` (`Sources/DeviceSquad/Android.swift`):

| What | How |
|---|---|
| The devices | `adb devices -l`, then each one's `getprop` and its `device_name` setting; one row for each `ro.serialno`, on a cable or the Wi-Fi |
| On the Wi-Fi | on a cable, `settings put global adb_wifi_enabled 1`; off it, `dns-sd -Z _adb-tls-connect._tcp` for where the phone is, then `adb connect` to its IPv4 address (by name adb tries IPv6 first, which can hang), on an `adb` server of DeviceSquad's own (port 5039): macOS may keep the shared one off the local network, depending on which app started it (and once that app has quit, so a server that gets "No route to host" is restarted). Tried at launch and on waking, then again after 5, 15, 30 and 60 seconds; the menu's own try is followed up the same way if a phone that's announcing itself doesn't connect |
| Locked | `dumpsys trust`: `deviceLocked` for the current user, else `isKeyguardShowing` in `dumpsys window`. Neither is a documented format |
| Screenshot | `adb exec-out screencap -p`, after waking the screen if it's off |
| Open URL | `adb shell am start -a android.intent.action.VIEW -d '<url>'` |
| Record | `adb shell screenrecord`, stopped with `pkill -INT` so it finishes the file, then `adb pull` |
| Long Shot | the same screenshots and stitching, scrolled with `adb shell input swipe` |
| Mirror | `scrcpy --no-audio` |

## License

MIT: see [LICENSE](LICENSE).
