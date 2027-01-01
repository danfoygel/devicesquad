#!/bin/bash
# Builds Debug Keeper and puts it on the Android phone that's plugged in, with the permissions it needs. With more than
# one, say which: ./install.sh <serial> (`adb devices` lists them).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
app=local.devicesquad.keeper

adb=$(command -v adb || true)
[ -n "$adb" ] || adb="$HOME/Library/Android/sdk/platform-tools/adb"
[ -x "$adb" ] || { echo "No adb. Install it with: brew install --cask android-platform-tools" >&2; exit 1; }

serial=${1:-}
if [ -z "$serial" ]; then
    phones=$("$adb" devices | awk '$2 == "device" && $1 !~ /^emulator-/ { print $1 }')
    case $(printf '%s' "$phones" | grep -c .) in
        1) serial=$phones ;;
        0) echo "No phone. Plug it in, unlock it, and tap Allow if it asks about USB debugging." >&2; exit 1 ;;
        *) printf 'More than one phone. Run %s with one of these:\n%s\n' "$0" "$phones" >&2; exit 1 ;;
    esac
fi

"$here/build.sh"
phone() { "$adb" -s "$serial" "$@" </dev/null; }
phone install -r "$here/build/DebugKeeper.apk"
phone shell pm grant $app android.permission.WRITE_SECURE_SETTINGS
phone shell pm grant $app android.permission.POST_NOTIFICATIONS 2>/dev/null || true  # Android 12 and earlier don't ask
phone shell cmd deviceidle whitelist +$app >/dev/null
phone shell am start -n $app/.MainActivity >/dev/null
echo "Debug Keeper is running. If the phone asks about wireless debugging, tick Always allow on this network, then Allow."
