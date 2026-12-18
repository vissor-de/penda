#!/bin/bash
# Step SG1: checks that every Mach-O in Penda.app (main binary, frameworks, dylibs, XPC services,
# helper apps) is signed with the main binary's Team ID, and that the bundle passes a strict deep
# signature check. Library validation refuses to load code from another team.
#
#   scripts/verify-signing.sh <path to Penda.app>
set -uo pipefail

APP="${1:?usage: verify-signing.sh <path to Penda.app>}"
[ -d "$APP" ] || { echo "verify-signing.sh: no app at $APP" >&2; exit 1; }

team() { codesign -dv "$1" 2>&1 | sed -n 's/^TeamIdentifier=//p'; }

MAIN="$APP/Contents/MacOS/$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$APP/Contents/Info.plist")"
EXPECTED="$(team "$MAIN")"
[ -n "$EXPECTED" ] || { echo "UNSIGNED  $MAIN"; exit 1; }

failed=0
count=0
while IFS= read -r -d '' file; do
    file -b "$file" | grep -q "Mach-O" || continue
    count=$((count + 1))
    id="$(team "$file")"
    relative="${file#"$APP"/}"
    if [ -z "$id" ]; then
        echo "UNSIGNED  $relative"
        failed=1
    elif [ "$id" != "$EXPECTED" ]; then
        echo "MISMATCH  TeamIdentifier=$id  $relative"
        failed=1
    else
        echo "ok        TeamIdentifier=$id  $relative"
    fi
done < <(find "$APP" -type f -print0)

if codesign --verify --deep --strict "$APP" 2>"${TMPDIR:-/tmp}/verify-signing.$$"; then
    echo "codesign --verify --deep --strict: valid"
else
    cat "${TMPDIR:-/tmp}/verify-signing.$$"
    echo "codesign --verify --deep --strict: FAILED"
    failed=1
fi
rm -f "${TMPDIR:-/tmp}/verify-signing.$$"

echo "$count Mach-O files; main binary TeamIdentifier=$EXPECTED"
[ "$failed" -eq 0 ] && echo "verify-signing.sh: PASS" || echo "verify-signing.sh: FAIL"
exit "$failed"
