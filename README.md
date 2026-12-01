# DeviceSquad

A macOS menubar app (13 or later) over the iPhones and iPads paired with this Mac: the same devices Xcode's Device Hub
shows, from `xcrun devicectl`. Nothing to set up: pair a device with Xcode once, and it's in the menu.

For each device:

- **The dot**: green when it's on the network (this Mac's Wi-Fi, or a cable: the dot's tooltip says which), grey when
  not.
- **A lock** by its name when its screen is locked.
- **Last seen**: "Now" when it's here; otherwise the later of when CoreDevice last connected to it and when DeviceSquad
  last saw it on the network (it lists the devices every 5 minutes in the background: listing wakes no device).
- **Mirror**: its screen live in Xcode's Device Hub, with Home, Screenshot and Rotate. Device Hub shows a device's
  screen only while it's locked, so Mirror and Record are greyed out while it's unlocked (they stay on when it
  hasn't said whether it's locked).
- **Record**, then **Stop** (with how long it's been going): a video of its screen, saved as `<Name> <date> at
  <time>.mp4` next to the screenshots, then opened. A real iPhone's screen can't be recorded directly (`devicectl`'s
  screen-record and Device Hub's Record Screen are for Simulators only), so it opens the device's mirror in Device
  Hub and records that window with ScreenCaptureKit. Needs macOS 15 and the Screen Recording permission, which the
  first Record asks for. The menubar icon gets a red dot while recording, and quitting saves a recording first.
- **Screenshot**: its screen, saved as `<Name> <date> at <time>.png` where macOS saves screenshots (the Desktop unless
  you changed it), then opened. The first one asks for access to the Desktop.

Right-click a device to **rename** it (its own name shows under the new one) or **hide** it; "Show hidden" in the
footer brings hidden ones back. Watches, TVs and Simulators aren't listed.

The menu shows the devices the moment it opens (as last listed), then fills in: where each one is from `devicectl
list devices` (a fraction of a second), then the lock state, asked of each device that's here (a few seconds). It asks
again each time it opens, unless it asked in the last 5 seconds.

```bash
./build.sh --install   # builds DeviceSquad.app into ~/Applications and opens it ("Open at login" is in its menu)
swift test
```

Needs Xcode (for `devicectl`, and Device Hub for Mirror and Record). Battery and charging aren't shown: `devicectl`
doesn't report them.

`build.sh` signs the app with the Mac's Apple Development certificate when there is one, so macOS keeps the Screen
Recording permission across rebuilds (an ad hoc signature is a new app to it each time). If Record says it needs the
permission while it's on, remove DeviceSquad in System Settings › Privacy & Security › Screen & System Audio
Recording and turn it on again.

`DeviceSquad.app/Contents/MacOS/DeviceSquad --snapshot <dir>` draws the menu with the real devices to `loading.png` (the
moment it opens), `menu.png` and `menu-dark.png`, then opens the real menu for a moment and draws it to
`menu-live.png`, and quits: a way to check the layout without clicking.

**State**: the last listing, the last-seen times, nicknames and hidden devices, in the app's user defaults
(`local.devicesquad`).

## How it asks

| What | Command |
|---|---|
| The devices | `xcrun devicectl list devices --json-output <file>`: physical iPhones and iPads; on the network when the tunnel is `connected` or `disconnected` (not `unavailable`), on a cable when the transport is `wired` |
| Locked | `xcrun devicectl device info lockState --device <udid>`: `passcodeRequired`, asked twice if the first fails while the tunnel comes up |
| Screenshot | `xcrun devicectl device capture screenshot --device <udid> --destination <path>` |
| Mirror | opens `devices://device/open?id=<CoreDevice identifier>` (devicectl's `screenViewingURL`), which Device Hub handles |
| Record | opens the mirror, finds its window (titled with the device's name when the window server says so, else the Device Hub window that opened, else the one the mirror URL brought to the front) and records it with ScreenCaptureKit's `SCRecordingOutput` |
