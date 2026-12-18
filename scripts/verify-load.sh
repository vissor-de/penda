#!/bin/bash
# Step SG2: a real dyld test of Penda.app's Sparkle that never launches Penda.
#
#   scripts/verify-load.sh <path to Penda.app>
#
# Under the hardened runtime, library validation refuses an ad hoc framework (no Team ID), even
# in an ad hoc process. A tiny C program dlopen()s the app's Sparkle twice:
#   A: signed ad hoc, hardened runtime, only com.apple.security.cs.disable-library-validation;
#      it must print LOADED.
#   B (the control): signed ad hoc, hardened runtime, no entitlements; it must fail with a
#      library validation or Team ID error, else the test could not detect the launch crash.
# It also checks that the app's own signature carries disable-library-validation. No sandbox
# entitlement on the test program (it would abort a command-line tool).
set -uo pipefail

APP="${1:?usage: verify-load.sh <path to Penda.app>}"
[ -d "$APP" ] || { echo "verify-load.sh: no app at $APP" >&2; exit 1; }
# Absolute: a hardened program may not dlopen a relative path.
APP="$(cd "$APP" && pwd)"
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle"
[ -f "$SPARKLE" ] || { echo "verify-load.sh: no Sparkle at $SPARKLE" >&2; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

failed=0

# The app's signature must carry the entitlement.
codesign -d --entitlements - --xml "$APP" > "$WORK/app.entitlements" 2>/dev/null
# PlistBuddy, not plutil -extract: plutil reads the key's dots as a key path.
if [ "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.cs.disable-library-validation' "$WORK/app.entitlements" 2>/dev/null)" = "true" ]; then
    echo "app entitlement: com.apple.security.cs.disable-library-validation = true"
else
    echo "app entitlement: com.apple.security.cs.disable-library-validation MISSING"
    failed=1
fi

cat > "$WORK/load.c" <<'C'
#include <dlfcn.h>
#include <stdio.h>
int main(int argc, char **argv) {
    if (argc < 2) { fprintf(stderr, "usage: load <path>\n"); return 2; }
    void *handle = dlopen(argv[1], RTLD_NOW);
    if (!handle) { printf("%s\n", dlerror()); return 1; }
    printf("LOADED\n");
    return 0;
}
C
clang -O1 -o "$WORK/load" "$WORK/load.c" || { echo "verify-load.sh: clang failed" >&2; exit 1; }

cat > "$WORK/dlv.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.cs.disable-library-validation</key>
    <true/>
</dict>
</plist>
PLIST

cp "$WORK/load" "$WORK/load-a"
cp "$WORK/load" "$WORK/load-b"
codesign --force --options runtime --sign - --entitlements "$WORK/dlv.plist" "$WORK/load-a" 2>/dev/null
codesign --force --options runtime --sign - "$WORK/load-b" 2>/dev/null

A="$("$WORK/load-a" "$SPARKLE" 2>&1)"; a=$?
B="$("$WORK/load-b" "$SPARKLE" 2>&1)"; b=$?
echo "A (disable-library-validation): $A"
echo "B (control, no entitlements):   $B"

if [ $a -ne 0 ] || [ "$A" != "LOADED" ]; then
    echo "A did not load Sparkle"
    failed=1
fi
if [ $b -eq 0 ]; then
    echo "CONTROL DID NOT FAIL: test cannot detect the crash"
    failed=1
elif ! printf '%s' "$B" | grep -qiE "library validation|Team ID"; then
    echo "control failed for another reason (not library validation): test cannot detect the crash"
    failed=1
fi

[ "$failed" -eq 0 ] && echo "verify-load.sh: PASS" || echo "verify-load.sh: FAIL"
exit "$failed"
