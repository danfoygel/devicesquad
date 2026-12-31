# DeviceSquad's notes for bugflow

bugflow (github.com/danfoygel/bugflow) triages bug reports, fixes approved ones and reviews PRs. Each `##` section
below goes into one of its prompts, read from main; `.github/bugflow.json` has the values. There's no CLAUDE.md:
README.md is the source for how the app works ("How it works" has every command it runs), and ANDROID.md for why
Android works as it does. These notes only say what each step should look at.

## About

DeviceSquad is a macOS menubar app (Swift, SwiftUI, no dependencies) that lists the iPhones, iPads, Apple Watches and
Android phones paired with a Mac, and takes screenshots, long screenshots and recordings of them, moves the clipboard,
opens links and mirrors them. It drives `xcrun devicectl`, Xcode's Device Hub, `adb` and `scrcpy`. Reports are this
public repo's issues labeled `bug`: ones Dan files or labels, and the weekly audit's. Dan and the fixer write the PRs;
low-risk fixes can merge by themselves.

## Triage

- The list, here or away, locked, last seen: `DeviceCtl.swift` (iPhones, iPads, watches; `WiFi`), `Android.swift`, and
  `Store.swift`'s refresh and reconnect.
- Screenshot, Copy, Paste, Open URL: `Store.swift`, then `DeviceCtl.swift` or `Android.swift`.
- Record: `Recorder.swift` (the mirror's window) or `Android.swift` (on the phone).
- Long Shot: `longShot` in `Store.swift`, `Stitch.swift` (joining), `Repage.swift` (`-wide.png`), `MirrorControl.swift`
  (swipes). A wrong picture is best settled by its frames: README's "For developers" says how to keep them, and the log.
- The menu's layout: `DevicesMenu.swift`, `App.swift`.
- The README lists limits that aren't bugs: no Copy or Paste on Android, no sound in an Android recording, black
  pictures of protected screens, Wireless debugging going off when a phone restarts or changes network, watches
  sleeping, Apple TVs and Simulators not listed.
- Ask for the macOS, Xcode and iOS or Android versions and the phone's maker when they'd matter: devicectl's and
  `dumpsys`' output differ between them.

## Review

- A new `devicectl` or `adb` call in a refresh must be answered by the fakes in `Tests/DeviceSquadTests/Fixtures.swift`;
  one that isn't hangs the tests.
- Every command needs a time limit, and a refresh must never wake a device or keep the menu waiting.
- Text from outside (a clipboard link, a device's name) that goes into `adb shell` must go through `AndroidCtl.quoted`:
  adb joins its arguments into one shell command on the phone.
- Never restart or kill the shared `adb` server (port 5037): others use it. DeviceSquad's own is on 5039.
- Parsing of tool output fails soft: an unknown format means "don't know", not a crash or a wrong lock.
- A change in behavior comes with a test and, where the README describes it, the README.

## Risk

Read closely: `Android.swift` (commands run in a phone's shell, `turnOnWiFi`), `DeviceCtl.swift` (`Shell`, clipboard
transfers), `MirrorControl.swift` (mouse events sent to the Mac), `Store.swift`'s saved state (nicknames, hidden and
remembered devices: Android phones exist only there) and where captures are written, and `build.sh` (signing, install).

Sensitive areas, which always wait for Dan even when the change looks right: a new or changed command that changes
something on a real device (`settings put`, `input`, paste, opening a link, deleting a file), since the fixer can't try
it on one.

## Fix

- Never run `./build.sh --install`, and never quit or replace the DeviceSquad that's running: it's Dan's, and may be
  recording. Don't run the app without `--demo`: it would use the real devices and turn on phones' Wireless debugging.
- To screenshot the menu, build and draw it with made-up devices (about 5 seconds, no clicking; it quits by itself):

  ```bash
  swift build -c release
  mkdir -p <scratch>/after
  "$(swift build -c release --show-bin-path)/DeviceSquad" --snapshot <scratch>/after --demo
  ```

  It writes `demo.png`, `demo-dark.png`, `demo-recording.png` and `demo-compact.png`. For before, do the same in a
  worktree at `origin/main`. When the demo doesn't show the case, add to `showDemo` in `Store.swift` or `runDemo` in
  `Snapshot.swift`, with made-up names. Never put a picture of the real menu in a PR: it has real devices' names.
- What only a real device can show (a swipe, a recording, a reconnect) stays untested: test the parsing and logic with
  the fakes, say in the PR what wasn't tried, and put the steps to try it on a device in **To try it**, after
  `./build.sh --install`.

## Devices

Real devices are Dan's and in use. Only these commands may be run against them, and nothing else:

```bash
xcrun devicectl list devices --json-output <scratch>/devices.json
xcrun devicectl device info lockState --device <udid>
adb devices -l
adb -s <serial> shell dumpsys trust
```

- They answer reports about what's listed, on a cable or the Wi-Fi, trusted or locked. For anything else, say what Dan
  should collect.
- Never take a screenshot or recording, read or set a clipboard, open a link, tap, swipe, install, launch, wake or
  restart a device, change its settings, or pair it. Never run `adb connect`, `adb kill-server` or `adb start-server`.
- A device that's away, asleep or doesn't trust this Mac counts as not reached: say so, don't wait or poll.
- Delete the output when the finding is written up. The issue is public: describe a device by its kind and OS version,
  never its name, UDID, serial or address.

## Audit

For the weekly audit (`.github/workflows/audit.yml`), whose issues are public in this repo. File only what's real,
specific and worth fixing.

- Worst for this app: text from a clipboard, a device or the network running as a command on the Mac or a phone; a
  clipboard, screenshot or recording going to the wrong device or place; a lost recording; swipes landing in another
  app's window; a phone's settings changed when they shouldn't be.
- Go through: running commands (`Shell`, `AndroidCtl.quoted`); parsing devicectl, adb and dns-sd output; the refresh,
  reconnects and timers (battery, overlapping work, hangs); capture files; Long Shot's memory and stitching; the mirror's
  window and mouse events; the menu; `build.sh` and `.github/workflows/`. Nothing builds on Linux: reason from the code.
- Not bugs: the limits the README and ANDROID.md describe, undocumented `dumpsys` and Device Hub formats as such, and
  needing Developer Mode, USB debugging or macOS permissions.
- High: any of the worst cases above. Medium: a wrong state, a failed action or a broken picture a user would notice,
  or a real battery cost. Low: minor but real.
- Name a weakness only as far as fixing it needs, and keep to the Privacy section.

## Privacy

This repo and its issues are public. Never put a device's name (it often holds a person's), UDID, serial number, IP
address, host name or Wi-Fi network, clipboard text, links, file paths from a Mac, or screenshots and log lines from a
report into code, tests, commits, PRs or comments. Use made-up devices like the demo's ("Beta iPhone").
