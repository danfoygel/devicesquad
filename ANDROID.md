# Android support: what would carry over

The investigation behind DeviceSquad's Android support, kept for its reasoning and sources. It was written from Android's
docs and source before any of it was built: the device list, Screenshot, Open URL, Record, Mirror, Long Shot and the
locked indicator now work ([Android.swift](Sources/DeviceSquad/Android.swift), and the README says how). Copy and Paste
don't.

What a moto g (2025) on Android 16 settled:

- `screenrecord` takes a `--time-limit` over 180 s: its help says 0 removes the limit, which is how DeviceSquad tells.
- `adb shell cmd clipboard` still says "No shell command implementation".
- `dumpsys trust` says `deviceLocked` for each user, and it was right with the phone locked and unlocked. Other makers'
  phones haven't been tried.
- With the screen off, `screencap` gives a black picture and `screenrecord` fails with `INVALID_LAYER_STACK`.

Every iPhone feature runs `xcrun devicectl` ([DeviceCtl.swift](Sources/DeviceSquad/DeviceCtl.swift)). On Android, `adb`
from Google's platform-tools covers most of the same ground, and the open-source mirroring tool
[scrcpy](https://github.com/Genymobile/scrcpy) covers the rest.

## Feature by feature

| Feature | Works on Android? | How | Catch |
|---|---|---|---|
| **Screenshot** | ✅ Easy | `adb -s <serial> exec-out screencap -p > file.png` | Screens that block capture (banking apps, DRM video) come out black. |
| **Open URL** | ✅ Easy | `adb shell am start -a android.intent.action.VIEW -d '<url>'` opens web links and app links (`myapp://…`). | `adb shell` joins its arguments into one remote shell string, so the URL needs quoting or a `&` in it breaks the command. On a locked phone the page opens behind the lock screen; Android doesn't ask for the PIN the way iOS does. "No Activity found" maps onto the existing "no app on it opens that kind of link" message. |
| **Record** | ✅ Simpler than on iOS | `adb shell screenrecord /sdcard/x.mp4`. To stop, `adb shell pkill -INT screenrecord`, then `adb pull` the file. There's no mirror window to find, no ScreenCaptureKit, and no Mac Screen Recording permission, so it would work on macOS 13. | AOSP still caps a recording at 180 s, so a long one would need several clips stitched together. There's no audio. Killing the Mac-side `adb` process leaves a broken file, which is why stopping goes through `pkill -INT`. `scrcpy --record x.mp4 --no-playback` has no time limit and records audio (Android 11+), but it's a separate install. |
| **Mirror** | ⚠️ Needs scrcpy | Android has no equivalent of Device Hub's `devices://` link. Android Studio can mirror devices but nothing outside it can open that view. `scrcpy -s <serial> --window-title …` gives a live window you can control, with Home and Back. | It's a separate tool (`brew install scrcpy`, Apache-2.0, small enough to ship inside the app). There's no "lock it first" rule: it works locked or unlocked. |
| **Copy / Paste (clipboard)** | ⚠️ Hard, text only | Since Android 10 only the app in front or the keyboard can read the clipboard. There's no documented shell command, and `cmd clipboard` reports "No shell command implementation" on API 35. The options: copy scrcpy's approach (push a small helper and run it as the shell user), or install a helper app such as [Clipper](https://github.com/pwlin/clipper). | Images won't go across, only text. The "any device, no app on the phone" promise breaks unless we take the scrcpy-style approach, which leans on hidden Android APIs that change between versions. Typing with `adb shell input text` is a fallback for Paste only, ASCII text only. |
| **Locked indicator** | ⚠️ Guesswork | Parse `adb shell dumpsys window` (`isKeyguardShowing` / `mDreamingLockscreen`) or `dumpsys power` (`mWakefulness`). | Not a stable interface: the output differs between Android versions and phone makers. It's also less useful, because nothing on Android needs the phone locked or unlocked except Open URL. |
| **Device list, here / away** | ✅ With some differences | `adb devices -l` gives a serial, a state and the model. Wired vs Wi-Fi shows in the serial format (`ip:port` or `adb-…._adb-tls-connect._tcp` means Wi-Fi). The name comes from `adb shell settings get global device_name`. | See [The device list](#the-device-list). |
| **Last seen** | ✅ Already handled | `adb` keeps no "last connected" date like devicectl's `lastConnectionDate`, but the app already records its own `lastHere`. | A phone the app has never seen won't show up as "away". |
| **Rename, hide, Compact, Show files, Open at login** | ✅ Unchanged | These live only in the app. | None. |

## The device list

- **No list of paired phones.** devicectl lists every phone paired with Xcode, including ones that aren't around. `adb`
  lists only the ones connected right now. The app would have to remember Android phones itself.
- **Wi-Fi addresses change.** A phone's Wi-Fi serial changes with each connection, and the same phone on a cable has a
  different serial. Using `adb shell getprop ro.serialno` as the ID would merge them into one row.
- **Wi-Fi reconnects mostly by itself.** By default `adb` reconnects over mDNS to phones already paired for Wi-Fi
  debugging (Android 11+; `ADB_MDNS_AUTO_CONNECT` defaults to `adb-tls-connect`). The phone's Wireless debugging switch
  still has to be on, and it can turn off when the phone changes network or restarts.
- **The phone needs setup.** Developer options, USB debugging and an "Allow USB debugging?" tap on the phone. The menu
  would need an `unauthorized` state ("Tap Allow on the phone"). The README's "Nothing to set up" wouldn't hold for
  Android.
- **Background checks don't wake the phone.** `adb devices` doesn't wake it, so the 5-minute check stays quiet.

## Finding and running `adb`

- **Finding it.** An app started from Finder doesn't get your shell's PATH, so the app would look in
  `$ANDROID_HOME/platform-tools`, `~/Library/Android/sdk/platform-tools` and `/opt/homebrew/bin` itself.
- **Matching Android Studio.** `adb` runs a background server on port 5037. If its version differs from Android
  Studio's, each one kills the other's server, so the app should prefer Android Studio's copy.
- **Error messages.** `DeviceError.reason` matches devicectl's error codes; Android needs its own mapping
  (`unauthorized`, `offline`, `no devices/emulators found`, "No Activity found").

## Where to start

1. **Easy wins:** the device list, Screenshot, Open URL and Record. These need nothing beyond `adb`, and Android
   Record is simpler than the iOS version.
2. **Next:** Mirror, with scrcpy found on the Mac or shipped inside the app.
3. **Optional:** the locked indicator, as a best guess, or drop it for Android.
4. **Last, if at all:** clipboard. It's text only and needs a helper.

A natural first step for the code would be to put the device commands behind a protocol (an iOS version and an
Android version), so the menu and store work with either kind of device.

## Sources

- [Android Debug Bridge (adb)](https://developer.android.com/tools/help/adb)
- [adb_mdns.cpp (AOSP, Android 14)](https://android.googlesource.com/platform/packages/modules/adb/+/refs/heads/android14-qpr3-d1-release/adb_mdns.cpp)
- [adb(1) man page](https://man.archlinux.org/man/adb.1)
- [screenrecord.cpp (AOSP main)](https://android.googlesource.com/platform/frameworks/av/+/main/cmds/screenrecord/screenrecord.cpp)
- [Issue tracker: lifting the 3-minute screenrecord limit](https://issuetracker.google.com/issues/152628934)
- [Maestro: fixing Android's 3-minute recording limit](https://maestro.dev/blog/fixing-androids-3-minute-screen-recording-limitation)
- [AutoMobile: Android clipboard design notes](https://kaeawc.github.io/auto-mobile/design-docs/plat/android/clipboard)
- [Clipper helper app](https://github.com/pwlin/clipper)
- [Android copy and paste guide](https://developer.android.com/guide/topics/text/copy-paste)
