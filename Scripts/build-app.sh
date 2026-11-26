#!/bin/bash
# Builds Duckey.app into ./build without Xcode.
#
#   Scripts/build-app.sh            # build/Duckey.app
#   Scripts/build-app.sh --install  # ...and copy it to /Applications
#
# The app is signed "ad hoc" (for this Mac only). To share it, sign it with a
# Developer ID certificate and notarize it instead; see README.md.
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$PWD"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"   # e.g. 1.1, bumped by Scripts/release.sh
# GitHub repository that Duckey checks for updates (owner/name).
UPDATE_REPO="${DUCKEY_UPDATE_REPO:-th2040arun-gif/duckey}"
BUILD_NUMBER="$(date +%Y%m%d%H%M)"
APP="$ROOT/build/Duckey.app"

echo "→ Compiling (release)…"
swift build -c release --product CursorForgeApp
swift build -c release --product cursorforge-helper
swift build -c release --product cursorforge
BIN="$(swift build -c release --show-bin-path)"

echo "→ Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"
cp "$BIN/CursorForgeApp"      "$APP/Contents/MacOS/Duckey"
# Helpers live in their own folder: macOS file names ignore case, so a
# `cursorforge` CLI next to a `CursorForge` app binary would overwrite it.
cp "$BIN/cursorforge-helper"  "$APP/Contents/Helpers/cursorforge-helper"
cp "$BIN/cursorforge"         "$APP/Contents/Helpers/cursorforge"

echo "→ Making icon"
ICONSET="$ROOT/build/AppIcon.iconset"
rm -rf "$ICONSET"
python3 -P "$ROOT/Tools/make_icon.py" "$ICONSET" >/dev/null
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

echo "→ Drawing the built-in Duckey cursor theme"
mkdir -p "$APP/Contents/Resources/Themes"
python3 -P "$ROOT/Tools/make_duckey_theme.py" "$APP/Contents/Resources/Themes/Duckey.cursortheme" >/dev/null

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>               <string>Duckey</string>
    <key>CFBundleDisplayName</key>        <string>Duckey</string>
    <key>CFBundleIdentifier</key>         <string>local.cursorforge.app</string>
    <key>CFBundleExecutable</key>         <string>Duckey</string>
    <key>CFBundleIconFile</key>           <string>AppIcon</string>
    <key>CFBundlePackageType</key>        <string>APPL</string>
    <key>CFBundleShortVersionString</key> <string>$VERSION</string>
    <key>CFBundleVersion</key>            <string>$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key>     <string>13.0</string>
    <key>LSApplicationCategoryType</key>  <string>public.app-category.utilities</string>
    <key>NSHighResolutionCapable</key>    <true/>
    <key>NSHumanReadableCopyright</key>   <string>© $(date +%Y)</string>
    <key>DuckeyUpdateRepo</key>           <string>$UPDATE_REPO</string>
</dict>
</plist>
PLIST

# Which certificate to sign with, best first:
#  1. "Developer ID Application: …" (Apple Developer Program): required for other
#     Macs to open Duckey without warnings, and for notarization (Scripts/notarize.sh).
#     Signed with the hardened runtime and a secure timestamp, as notarization requires.
#  2. "Duckey Local Signing" (private, this Mac only): keeps the same identity across
#     rebuilds, so macOS keeps permissions such as Accessibility.
#  3. Ad hoc: changes with every build, so permissions need re-allowing each time.
# Set DUCKEY_SIGN=local to skip the Developer ID (e.g. quick local builds).
find_identity() { security find-identity -v -p codesigning 2>/dev/null | awk -v pat="$1" 'index($0, pat) {print $2; exit}'; }
DEV_ID=""
[[ "${DUCKEY_SIGN:-}" != "local" ]] && DEV_ID="$(find_identity '"Developer ID Application:')"
if [[ -n "$DEV_ID" ]]; then
    SIGN_ID="$DEV_ID"
    SIGN_OPTS=(--options runtime --timestamp)
    echo "→ Signing with Developer ID ($(security find-identity -v -p codesigning | grep "$DEV_ID" | sed -E 's/.*"(.*)"/\1/'))"
else
    SIGN_ID="$(security find-identity -p codesigning 2>/dev/null | awk '/"Duckey Local Signing"/ {print $2; exit}')"
    SIGN_OPTS=(--timestamp=none)
    if [[ -n "$SIGN_ID" ]]; then
        echo "→ Signing with Duckey Local Signing (works on this Mac only)"
    else
        echo "→ Signing (ad hoc; permissions will need re-allowing after each rebuild)"
        SIGN_ID="-"
    fi
fi
# Inside-out: nested programs first, then the app itself.
codesign --force "${SIGN_OPTS[@]}" --sign "$SIGN_ID" "$APP/Contents/Helpers/cursorforge-helper"
codesign --force "${SIGN_OPTS[@]}" --sign "$SIGN_ID" "$APP/Contents/Helpers/cursorforge"
codesign --force "${SIGN_OPTS[@]}" --sign "$SIGN_ID" "$APP"
codesign --verify --strict "$APP"

if [[ "${1:-}" == "--install" ]]; then
    # /Applications if this account may write there (or Duckey is already
    # installed there), otherwise the per-user ~/Applications folder.
    if [[ -d /Applications/Duckey.app || -w /Applications ]]; then
        DEST=/Applications/Duckey.app
    else
        mkdir -p "$HOME/Applications"
        DEST="$HOME/Applications/Duckey.app"
    fi
    echo "→ Installing to $DEST"
    osascript -e 'tell application id "local.cursorforge.app" to quit' 2>/dev/null || true
    # Sync into the existing bundle rather than deleting it: macOS's App
    # Management protection can refuse to remove an app folder that has run.
    mkdir -p "$DEST"
    rsync -a --delete "$APP/" "$DEST/"
    codesign --verify --strict "$DEST"
    echo "Installed $DEST"
else
    echo "Built $APP"
fi
