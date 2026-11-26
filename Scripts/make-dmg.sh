#!/bin/bash
# Packages build/Duckey.app into a drag-to-install disk image:
#
#   Scripts/make-dmg.sh             # build/Duckey-<version>.dmg
#   Scripts/make-dmg.sh --rebuild   # run build-app.sh first
#
# The window layout (background, icon positions) is set through Finder. If
# macOS asks whether Terminal may control Finder, allowing it gives the nicer
# layout; declining still produces a working disk image.
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$PWD"
APP="$ROOT/build/Duckey.app"

if [[ "${1:-}" == "--rebuild" || ! -d "$APP" ]]; then
    Scripts/build-app.sh
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
VOLNAME="Duckey"
DMG="$ROOT/build/Duckey-$VERSION.dmg"
WORK="$ROOT/build/dmg"
RW="$WORK/rw.dmg"

echo "→ Staging"
rm -rf "$WORK" "$DMG"
mkdir -p "$WORK/stage/.background"
ditto "$APP" "$WORK/stage/Duckey.app"
ln -s /Applications "$WORK/stage/Applications"
python3 -P "$ROOT/Tools/make_dmg_background.py" \
    "$WORK/stage/.background/background.png" "$WORK/stage/.background/background@2x.png"
# One TIFF holding both resolutions, so the background is sharp on Retina screens.
tiffutil -cathidpicheck "$WORK/stage/.background/background.png" "$WORK/stage/.background/background@2x.png" \
    -out "$WORK/stage/.background/background.tiff" >/dev/null 2>&1
rm "$WORK/stage/.background/background.png" "$WORK/stage/.background/background@2x.png"

echo "→ Creating disk image"
# Make sure no older copy of the volume is mounted (Finder would lay out the wrong one).
for v in /Volumes/"$VOLNAME"*; do [[ -d "$v" ]] && hdiutil detach "$v" -quiet -force || true; done
hdiutil create -quiet -srcfolder "$WORK/stage" -volname "$VOLNAME" -fs HFS+ -format UDRW -ov "$RW"
MOUNT="$(hdiutil attach -readwrite -noverify -noautoopen "$RW" | awk -F'\t' '/\/Volumes\// {print $NF}')"

echo "→ Laying out the window"
if ! osascript <<APPLESCRIPT
tell application "Finder"
    tell disk "$VOLNAME"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {200, 120, 800, 500}
        set opts to the icon view options of container window
        set arrangement of opts to not arranged
        set icon size of opts to 112
        set text size of opts to 13
        set background picture of opts to file ".background:background.tiff"
        set position of item "Duckey.app" of container window to {150, 190}
        set position of item "Applications" of container window to {450, 190}
        update without registering applications
        delay 1
        close
    end tell
end tell
APPLESCRIPT
then
    echo "  (Finder layout skipped; the disk image still works)"
fi
rm -rf "$MOUNT/.fseventsd" 2>/dev/null || true
sync

hdiutil detach "$MOUNT" -quiet || hdiutil detach "$MOUNT" -force -quiet

echo "→ Compressing"
hdiutil convert -quiet "$RW" -format UDZO -imagekey zlib-level=9 -o "$DMG"
rm -rf "$WORK"
hdiutil verify -quiet "$DMG"
echo "Built $DMG ($(du -h "$DMG" | cut -f1))"
