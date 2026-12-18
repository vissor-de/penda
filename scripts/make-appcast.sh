#!/bin/bash
# Usage: scripts/make-appcast.sh dist/Penda-1.0.0.dmg
# Writes dist/appcast.xml for the DMG with Sparkle's generate_appcast, signing the update with the
# private key in the login Keychain (scripts/sparkle-keys.sh). Upload appcast.xml with the DMG to
# the GitHub release: the app reads releases/latest/download/appcast.xml.
set -euo pipefail
source "$(dirname "$0")/sparkle-common.sh"

DMG="${1:?Usage: make-appcast.sh <dmg>}"
[ -f "$DMG" ] || { echo "No DMG at $DMG" >&2; exit 1; }
mkdir -p "$DIST"
DMG="$(cd "$(dirname "$DMG")" && pwd)/$(basename "$DMG")"
if [ "$(dirname "$DMG")" != "$DIST" ]; then cp "$DMG" "$DIST/"; fi

# Penda-1.0.0.dmg: version 1.0.0, released as tag v1.0.0.
VERSION="$(basename "$DMG" .dmg)"; VERSION="${VERSION#Penda-}"
PREFIX="https://github.com/vissor-de/penda/releases/download/v$VERSION/"

GENERATE_APPCAST="$(sparkle_tool generate_appcast)"
# Step RP3: SPARKLE_KEY_FILE=<exported private key> signs with that file instead of the Keychain
# (the Keychain may ask to allow generate_appcast, a prompt a script run cannot answer).
KEY_ARGS=()
if [ -n "${SPARKLE_KEY_FILE:-}" ]; then KEY_ARGS=(--ed-key-file "$SPARKLE_KEY_FILE"); fi
"$GENERATE_APPCAST" ${KEY_ARGS[@]+"${KEY_ARGS[@]}"} --download-url-prefix "$PREFIX" --link "https://github.com/vissor-de/penda" \
    -o "$DIST/appcast.xml" "$DIST"
grep -q 'sparkle:edSignature=' "$DIST/appcast.xml" || { echo "make-appcast.sh: the appcast has no EdDSA signature" >&2; exit 1; }
echo "Wrote $DIST/appcast.xml"
