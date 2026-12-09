#!/bin/zsh
# Builds Tuner with SwiftPM, assembles build/Tuner.app, signs it, installs it in /Applications
# (replacing the copy there) and launches it.
#   scripts/build-app.sh               build, sign, install, relaunch
#   NO_INSTALL=1 scripts/build-app.sh  only build/Tuner.app
#   UNIVERSAL=1 ...                    Apple Silicon + Intel binary
#
# Signing uses the local identity in signing/ (scripts/setup-signing.sh creates it), so macOS
# keeps the Microphone permission across rebuilds. ADHOC=1 signs ad hoc instead
# (macOS then asks for the permission again after each build).
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ ! -f Resources/AppIcon.icns ]]; then
    WORK=$(mktemp -d)
    swift scripts/make-icon.swift "$WORK"
    iconutil -c icns "$WORK/AppIcon.iconset" -o Resources/AppIcon.icns
    cp "$WORK/icon-preview.png" Resources/icon-preview.png
    rm -rf "$WORK"
fi

if [[ "${UNIVERSAL:-0}" == "1" ]]; then
    swift build -c release --triple arm64-apple-macosx15.0
    swift build -c release --triple x86_64-apple-macosx15.0
    mkdir -p build
    lipo -create -output build/Tuner-bin \
        .build/arm64-apple-macosx/release/Tuner \
        .build/x86_64-apple-macosx/release/Tuner
    BIN="build/Tuner-bin"
else
    swift build -c release
    BIN=".build/release/Tuner"
fi

APP="build/Tuner.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Tuner"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"

ID="local.tuner.Tuner"
ENT="Resources/Tuner.entitlements"   # hardened runtime + microphone
KC="$PWD/signing/tuner.keychain-db"
if [[ "${ADHOC:-0}" == "1" ]]; then
    codesign --force --options runtime --entitlements "$ENT" --sign - --identifier "$ID" "$APP"
elif [[ -f "$KC" ]]; then
    security unlock-keychain -p tuner "$KC"
    # codesign only finds identities in keychains on the search list: add ours for the duration.
    OLD=("${(@f)$(security list-keychains -d user | sed 's/^ *"//; s/"$//')}")
    security list-keychains -d user -s "${OLD[@]}" "$KC"
    codesign --force --options runtime --entitlements "$ENT" --keychain "$KC" --sign "Tuner Local Signing" --identifier "$ID" "$APP" || STATUS=$?
    security list-keychains -d user -s "${OLD[@]}"
    [[ -z "${STATUS:-}" ]] || exit $STATUS
else
    echo "error: signing/tuner.keychain-db not found. Run scripts/setup-signing.sh, or ADHOC=1." >&2
    exit 1
fi
codesign --verify --strict "$APP"
codesign -d -r- "$APP" 2>&1 | grep designated

if [[ "${NO_INSTALL:-0}" != "1" ]]; then
    osascript -e 'tell application id "local.tuner.Tuner" to quit' 2>/dev/null || true
    pkill -x Tuner 2>/dev/null || true
    sleep 0.5
    rm -rf "/Applications/Tuner.app"
    ditto "$APP" "/Applications/Tuner.app"
    open "/Applications/Tuner.app"
    echo "Installed and launched /Applications/Tuner.app"
else
    echo "Built $PWD/$APP"
fi
