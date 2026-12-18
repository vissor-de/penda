#!/bin/bash
# Run once, by Visar. Creates Penda's EdDSA update key with Sparkle's generate_keys: the private key
# goes into the login Keychain (and stays there), the public key is printed. Paste it into
# app/project.yml as SUPublicEDKey (in place of SET_BY_sparkle-keys.sh). Running it again only
# prints the existing public key.
set -euo pipefail
source "$(dirname "$0")/sparkle-common.sh"

GENERATE_KEYS="$(sparkle_tool generate_keys)"
"$GENERATE_KEYS"
echo
echo "Public key, for SUPublicEDKey in app/project.yml:"
"$GENERATE_KEYS" -p
