#!/bin/bash
# Builds a Duckey installer that opens on any Mac without security warnings:
#
#   Scripts/notarize.sh
#
#  1. builds Duckey.app signed with your Developer ID (hardened runtime),
#  2. sends it to Apple's notary service and staples the approval to the app,
#  3. builds the .dmg, signs it, notarizes and staples it too,
#  4. checks the result with Gatekeeper (spctl).
#
# One-time setup (see README.md → "Sharing Duckey"):
#  - a "Developer ID Application" certificate in your login keychain,
#  - a saved notarytool profile:  xcrun notarytool store-credentials duckey-notary
# Use another profile name with DUCKEY_NOTARY_PROFILE=name.
set -euo pipefail

cd "$(dirname "$0")/.."
PROFILE="${DUCKEY_NOTARY_PROFILE:-duckey-notary}"

fail() { echo "✗ $*" >&2; exit 1; }

# --- Preflight -------------------------------------------------------------
DEV_ID="$(security find-identity -v -p codesigning 2>/dev/null | awk 'index($0, "\"Developer ID Application:") {print $2; exit}')"
[[ -n "$DEV_ID" ]] || fail "No \"Developer ID Application\" certificate found in your keychain. See README.md → Sharing Duckey."
xcrun --find notarytool >/dev/null 2>&1 || fail "notarytool isn't installed (it comes with Apple's Command Line Tools)."
xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1 \
    || fail "No working notarytool profile \"$PROFILE\". Create it with:  xcrun notarytool store-credentials $PROFILE"

# Sends a file to Apple and waits; prints the notary log and stops if it isn't accepted.
notarize() {
    local file="$1" out id status
    echo "→ Notarizing $(basename "$file") (usually a few minutes)…"
    out="$(xcrun notarytool submit "$file" --keychain-profile "$PROFILE" --wait --output-format json)"
    id="$(python3 -P -c 'import json,sys; print(json.load(sys.stdin).get("id",""))' <<<"$out")"
    status="$(python3 -P -c 'import json,sys; print(json.load(sys.stdin).get("status",""))' <<<"$out")"
    if [[ "$status" != "Accepted" ]]; then
        echo "Apple's notary service answered: ${status:-no status}" >&2
        [[ -n "$id" ]] && xcrun notarytool log "$id" --keychain-profile "$PROFILE" >&2 || true
        fail "Notarization of $(basename "$file") was not accepted."
    fi
    echo "  ✓ accepted (submission $id)"
}

# --- App -------------------------------------------------------------------
Scripts/build-app.sh
APP="build/Duckey.app"
codesign -dv "$APP" 2>&1 | grep -q "Authority=Developer ID Application" || fail "Duckey.app isn't signed with your Developer ID."
codesign -dv "$APP" 2>&1 | grep -q "flags=.*runtime" || fail "Duckey.app is missing the hardened runtime."

ZIP="build/Duckey-notarize.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
notarize "$ZIP"
rm -f "$ZIP"
xcrun stapler staple "$APP"

# --- Disk image ------------------------------------------------------------
Scripts/make-dmg.sh   # packages the stapled app built above
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
DMG="build/Duckey-$VERSION.dmg"
codesign --force --timestamp --sign "$DEV_ID" "$DMG"
notarize "$DMG"
xcrun stapler staple "$DMG"

# --- Check it the way another Mac will -------------------------------------
echo "→ Gatekeeper check"
spctl --assess --type execute -vv "$APP"
spctl --assess --type open --context context:primary-signature -vv "$DMG"
echo "✓ $DMG is signed, notarized and ready to share."
