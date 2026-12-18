#!/bin/bash
# Step SG1: signs Penda.app ad hoc with the hardened runtime, inside out, so every Mach-O in the
# bundle shares the app's (absent) Team ID and library validation loads Sparkle.
#
#   scripts/sign-app.sh <path to Penda.app> [entitlements.plist]
#
# The app's entitlements come from the plist given (Xcode's expanded .xcent, for the post-build
# phase of a clean build), else from the app's current signature. Run by every Xcode build
# (project.yml's "Sign Sparkle and the app" phase) and by make-dmg.sh.
set -euo pipefail

APP="${1:?usage: sign-app.sh <path to Penda.app> [entitlements.plist]}"
ENTITLEMENTS="${2:-}"
[ -d "$APP" ] || { echo "sign-app.sh: no app at $APP" >&2; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# The entitlements Xcode signed with, build settings already expanded (camera, sandbox, Sparkle's
# services).
if [ -z "$ENTITLEMENTS" ] || [ ! -s "$ENTITLEMENTS" ]; then
    ENTITLEMENTS="$WORK/Penda.entitlements"
    codesign -d --entitlements - --xml "$APP" > "$ENTITLEMENTS" 2>/dev/null || true
fi
[ -s "$ENTITLEMENTS" ] || { echo "sign-app.sh: no entitlements for $APP" >&2; exit 1; }

FRAMEWORKS="$APP/Contents/Frameworks"
# Sparkle's nested helpers first, each with its own (no) entitlements, inside out: one --deep
# signature with the app's entitlements would hand the sandbox and camera to Sparkle's installer.
SPARKLE="$FRAMEWORKS/Sparkle.framework/Versions/B"
# Downloader.xpc keeps Sparkle's own entitlements (it is sandboxed itself).
for item in "$SPARKLE/XPCServices/Installer.xpc" "$SPARKLE/XPCServices/Downloader.xpc" \
            "$SPARKLE/Autoupdate" "$SPARKLE/Updater.app" "$FRAMEWORKS/Sparkle.framework"; do
    [ -e "$item" ] || continue
    if [ "$(basename "$item")" = "Downloader.xpc" ]; then
        codesign --force --options runtime --sign - --preserve-metadata=entitlements "$item"
    else
        codesign --force --options runtime --sign - "$item"
    fi
done

# Any other embedded framework or dylib.
if [ -d "$FRAMEWORKS" ]; then
    find "$FRAMEWORKS" -maxdepth 1 \( -name '*.framework' -o -name '*.dylib' \) ! -name Sparkle.framework -print0 |
        while IFS= read -r -d '' item; do
            codesign --force --options runtime --sign - "$item"
        done
fi

codesign --force --options runtime --sign - --entitlements "$ENTITLEMENTS" "$APP"
codesign --verify --deep --strict "$APP"
echo "sign-app.sh: signed $APP"
