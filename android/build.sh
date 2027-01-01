#!/bin/bash
# Builds Debug Keeper, the phone app that keeps Wireless debugging on, as build/DebugKeeper.apk. It needs Java and
# Android's build tools, not Android Studio or Gradle.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
version=1

sdk=
for d in "${ANDROID_HOME:-}" "$HOME/Library/Android/sdk" /opt/homebrew/share/android-commandlinetools; do
    if [ -n "$d" ] && [ -d "$d/build-tools" ] && [ -d "$d/platforms" ]; then sdk=$d; break; fi
done
if [ -z "$sdk" ]; then
    echo "No Android SDK. Install one with: brew install --cask android-commandlinetools &&" \
         "sdkmanager 'build-tools;35.0.0' 'platforms;android-35'" >&2
    exit 1
fi
tools=$(ls -d "$sdk"/build-tools/* | sort -V | tail -1)
platform=$(ls -d "$sdk"/platforms/android-* | sort -V | tail -1)/android.jar

if ! java -version >/dev/null 2>&1; then
    for d in /opt/homebrew/opt/openjdk /opt/homebrew/opt/openjdk@*; do
        if [ -x "$d/bin/javac" ]; then export JAVA_HOME=$d PATH="$d/bin:$PATH"; break; fi
    done
fi
java -version >/dev/null 2>&1 || { echo "No Java. Install it with: brew install openjdk@17" >&2; exit 1; }

out="$here/build"
rm -rf "$out"
mkdir -p "$out/gen" "$out/classes" "$out/test"

"$tools/aapt2" compile --dir "$here/res" -o "$out/res.zip"
"$tools/aapt2" link -I "$platform" --manifest "$here/AndroidManifest.xml" --java "$out/gen" \
    --version-code "$version" --version-name "$version" -o "$out/unsigned.apk" "$out/res.zip"
find "$here/src" "$out/gen" -name '*.java' -print0 |
    xargs -0 javac --release 11 -classpath "$platform" -d "$out/classes"
javac --release 11 -classpath "$out/classes" -d "$out/test" "$here/test/PolicyTest.java"
java -classpath "$out/classes:$out/test" local.devicesquad.keeper.PolicyTest

(cd "$out/classes" && find . -name '*.class' -print0 | xargs -0 "$tools/d8" --min-api 30 --lib "$platform" --output "$out")
(cd "$out" && zip -q unsigned.apk classes.dex)
"$tools/zipalign" -f 4 "$out/unsigned.apk" "$out/aligned.apk"

# Android's usual debug key, so a later build installs over this one.
key="$HOME/.android/debug.keystore"
if [ ! -f "$key" ]; then
    mkdir -p "$(dirname "$key")"
    keytool -genkeypair -keystore "$key" -storepass android -keypass android -alias androiddebugkey \
        -dname "CN=Android Debug,O=Android,C=US" -keyalg RSA -keysize 2048 -validity 10000 >/dev/null 2>&1
fi
"$tools/apksigner" sign --ks "$key" --ks-pass pass:android --out "$out/DebugKeeper.apk" "$out/aligned.apk"
echo "Built $out/DebugKeeper.apk"
