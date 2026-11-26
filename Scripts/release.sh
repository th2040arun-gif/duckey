#!/bin/bash
# Publishes a new Duckey version on GitHub, which installed copies then offer
# as an update:
#
#   Scripts/release.sh 1.1 "What changed in this version"
#
# Steps: checks the working tree is clean and the version is new, writes VERSION,
# builds and signs the app and .dmg (notarizes too, if Scripts/notarize.sh's
# setup is done), commits "Release v1.1", tags it, pushes, and creates the
# GitHub release with the .dmg and its .sha256 checksum.
#
# Duckey only installs updates signed with the same certificate as the copy that
# is running, so always release from this Mac (where "Duckey Local Signing", or
# later your Developer ID, lives).
set -euo pipefail

cd "$(dirname "$0")/.."
GH="$(command -v gh || echo "$HOME/.local/bin/gh")"
fail() { echo "✗ $*" >&2; exit 1; }

NEW="${1:-}"
NOTES="${2:-}"
[[ "$NEW" =~ ^[0-9]+(\.[0-9]+){1,2}$ ]] || fail "Usage: Scripts/release.sh <version, e.g. 1.1> [\"release notes\"]"
OLD="$(tr -d '[:space:]' < VERSION)"
python3 -P -c 'import sys; a=[int(x) for x in sys.argv[1].split(".")]; b=[int(x) for x in sys.argv[2].split(".")]; n=max(len(a),len(b)); a+= [0]*(n-len(a)); b+=[0]*(n-len(b)); sys.exit(0 if a>b else 1)' "$NEW" "$OLD" \
    || fail "Version $NEW must be newer than the current $OLD."
[[ -z "$(git status --porcelain)" ]] || fail "Commit or discard your changes first (git status isn't clean)."
"$GH" auth status >/dev/null 2>&1 || fail "GitHub CLI isn't signed in (run: gh auth login)."
git rev-parse "v$NEW" >/dev/null 2>&1 && fail "Tag v$NEW already exists."

echo "→ Releasing Duckey $NEW (was $OLD)"
echo "$NEW" > VERSION

DMG="build/Duckey-$NEW.dmg"
if security find-identity -v -p codesigning 2>/dev/null | grep -q '"Developer ID Application:' \
   && xcrun notarytool history --keychain-profile "${DUCKEY_NOTARY_PROFILE:-duckey-notary}" >/dev/null 2>&1; then
    Scripts/notarize.sh
else
    Scripts/make-dmg.sh --rebuild
fi
[[ -f "$DMG" ]] || fail "$DMG wasn't built."
shasum -a 256 "$DMG" | awk '{print $1}' > "$DMG.sha256"

git add VERSION
git commit -q -m "Release v$NEW"
git tag -a "v$NEW" -m "Duckey $NEW"
git push -q origin HEAD "v$NEW"

BODY="${NOTES:-Duckey $NEW}

**Updating:** Duckey checks for updates automatically (Settings → Updates). New installs: download \`Duckey-$NEW.dmg\` and drag Duckey into Applications.

SHA-256 of Duckey-$NEW.dmg: \`$(cat "$DMG.sha256")\`"
"$GH" release create "v$NEW" "$DMG" "$DMG.sha256" --title "Duckey $NEW" --notes "$BODY"
echo "✓ Released Duckey $NEW"
