#!/bin/bash
# Builds Penda (Release), signs it ad hoc with the hardened runtime and its entitlements, and makes
# dist/Penda-<version>.dmg with dmgbuild: the app on the left, Applications on the right, over a
# generated background. No Finder, no AppleScript. Not notarised (no Developer ID).
set -euo pipefail
source "$(dirname "$0")/sparkle-common.sh"
SCRIPTS="$ROOT/scripts"

# dmgbuild (and Pillow for the background), installed for this user if missing.
export PATH="$(python3 -m site --user-base)/bin:$PATH"
python3 -c "import PIL" 2>/dev/null || python3 -m pip install --user --quiet Pillow
python3 -c "import dmgbuild" 2>/dev/null || python3 -m pip install --user --quiet dmgbuild

echo "Building Penda (Release)…"
(cd "$APP_DIR" && xcodegen generate >/dev/null && \
    xcodebuild -project Penda.xcodeproj -scheme Penda -configuration Release -destination 'platform=macOS' \
        -derivedDataPath build build -quiet)
APP="$APP_DIR/build/Build/Products/Release/Penda.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
STAGED="$WORK/Penda.app"
ditto --noextattr --noqtn "$APP" "$STAGED"
# No extended attributes anywhere in the bundle: a strict signature check refuses them.
xattr -cr "$STAGED"

echo "Signing ad hoc…"
# Step RP1: the public app is signed without the development-only hand-sessions entitlement (it
# lets a local build write ~/Desktop/Penda/debug/sessions). Local Release builds keep it.
RECORDING_KEY="com.apple.security.temporary-exception.files.home-relative-path.read-write"
ENTITLEMENTS="$WORK/public.entitlements"
codesign -d --entitlements - --xml "$STAGED" > "$ENTITLEMENTS" 2>/dev/null
[ -s "$ENTITLEMENTS" ] || { echo "make-dmg.sh: no entitlements in the built app" >&2; exit 1; }
/usr/libexec/PlistBuddy -c "Delete :$RECORDING_KEY" "$ENTITLEMENTS" >/dev/null 2>&1 || true
# The entitlements as signed by the app, without the recording key.
has_recording_key() {
    codesign -d --entitlements - --xml "$1" 2>/dev/null | grep -q "$RECORDING_KEY"
}
# Step SG1: the same signing every Xcode build runs (Sparkle's helpers, Sparkle, the app).
"$SCRIPTS/sign-app.sh" "$STAGED" "$ENTITLEMENTS"
if has_recording_key "$STAGED"; then
    echo "make-dmg.sh: the staged app still carries $RECORDING_KEY" >&2
    exit 1
fi
echo "Hand-session recording entitlement: removed"
"$SCRIPTS/verify-signing.sh" "$STAGED" >/dev/null
# Step SG2: dyld loads the staged app's Sparkle (Penda itself never runs).
"$SCRIPTS/verify-load.sh" "$STAGED"

echo "Drawing the background…"
python3 "$SCRIPTS/dmg-background.py" "$WORK/background.png" "$WORK/background@2x.png"
tiffutil -cathidpicheck "$WORK/background.png" "$WORK/background@2x.png" -out "$WORK/background.tiff" >/dev/null

mkdir -p "$DIST"
DMG="$DIST/Penda-$VERSION.dmg"
rm -f "$DMG"
echo "Making $DMG…"
python3 -m dmgbuild -s "$SCRIPTS/dmg-settings.py" -D app="$STAGED" -D background="$WORK/background.tiff" "Penda" "$DMG"

# The app as it lands from the DMG must pass a strict signature check.
MOUNT="$WORK/mount"
mkdir -p "$MOUNT"
hdiutil attach -nobrowse -readonly -noautoopen -mountpoint "$MOUNT" "$DMG" >/dev/null 2>&1
checks=0
codesign --verify --deep --strict "$MOUNT/Penda.app" && echo "Signature in the DMG: valid" || checks=1
"$SCRIPTS/verify-signing.sh" "$MOUNT/Penda.app" >/dev/null && echo "Team IDs in the DMG: consistent" || checks=1
"$SCRIPTS/verify-load.sh" "$MOUNT/Penda.app" && echo "Sparkle loads from the DMG's app" || checks=1
# Step RP1: no hand-session recording in the public app.
if has_recording_key "$MOUNT/Penda.app"; then
    echo "make-dmg.sh: the DMG's app carries $RECORDING_KEY" >&2
    checks=1
else
    echo "Recording entitlement in the DMG's app: absent"
fi
hdiutil detach "$MOUNT" >/dev/null 2>&1
[ "$checks" -eq 0 ] || { echo "make-dmg.sh: the app in the DMG failed a check" >&2; exit 1; }

echo
echo "DMG: $DMG"
echo "Size: $(stat -f %z "$DMG") bytes"
echo "SHA-256: $(shasum -a 256 "$DMG" | cut -d ' ' -f 1)"
