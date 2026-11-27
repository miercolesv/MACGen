#!/bin/sh
# Builds dist/MACGen.app and wraps it in a styled drag-to-Applications DMG.
# Usage: Scripts/make-dmg.sh [output.dmg]
# Requires macOS (hdiutil, osascript, codesign, SetFile) and Finder automation.
set -eu

cd "$(dirname "$0")/.."

APP="dist/MACGen.app"
VOLNAME="MACGen"
ASSETS="Scripts/assets"
BG="dmg-background.png"

Scripts/make-app.sh

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
DMG="${1:-dist/release/MACGen-${VERSION}.dmg}"
MOUNT="/Volumes/$VOLNAME"

if [ -d "$MOUNT" ]; then
    echo "error: $MOUNT is already mounted; eject it first" >&2
    exit 1
fi

STAGE="$(mktemp -d "${TMPDIR:-/private/var/folders/vr/68npjy291dnfrgpb_04rmn4w0000gp/T/opencode}/macgen-dmg.XXXXXX")"
trap 'rm -rf "$STAGE"' EXIT

ROOT="$STAGE/root"
RW="$STAGE/MACGen-rw.dmg"
mkdir -p "$ROOT"

ditto "$APP" "$ROOT/MACGen.app"
ln -s /Applications "$ROOT/Applications"

# The background lives inside the app bundle rather than in a dot-prefixed
# root folder, so Finder shows only the app and the Applications link even on
# machines with "show hidden files" enabled. Re-seal the bundle after adding it.
cp "$ASSETS/$BG" "$ROOT/MACGen.app/Contents/Resources/$BG"
codesign --force --deep --sign - "$ROOT/MACGen.app"

hdiutil create -srcfolder "$ROOT" -volname "$VOLNAME" -fs HFS+ -format UDRW -ov "$RW" -quiet
hdiutil attach -readwrite -noverify -noautoopen "$RW" -quiet

# HFS+ writes .fseventsd on the writable image; it is not part of the release.
rm -rf "$MOUNT/.fseventsd"

osascript <<APPLESCRIPT
tell application "Finder"
    tell disk "$VOLNAME"
        open
        delay 1
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {100, 100, 760, 500}
        set opts to the icon view options of container window
        set arrangement of opts to not arranged
        set icon size of opts to 80
        set background picture of opts to (POSIX file "/Volumes/$VOLNAME/MACGen.app/Contents/Resources/$BG" as alias)
        set position of item "MACGen.app" of container window to {170, 240}
        set position of item "Applications" of container window to {490, 240}
        close
        open
        delay 1
        set the bounds of container window to {100, 100, 760, 500}
        update without registering applications
        delay 2
        close
    end tell
end tell
APPLESCRIPT

# Finder has now flushed its layout into .DS_Store. Build the read-only image
# from a clean folder so the OS-created .fseventsd on the writable image is
# not carried into the release.
cp "$MOUNT/.DS_Store" "$STAGE/styled.DS_Store"
hdiutil detach "$MOUNT" -quiet

CLEAN="$STAGE/clean"
mkdir -p "$CLEAN"
cp "$STAGE/styled.DS_Store" "$CLEAN/.DS_Store"
SetFile -a V "$CLEAN/.DS_Store"
ditto "$ROOT/MACGen.app" "$CLEAN/MACGen.app"
ln -s /Applications "$CLEAN/Applications"

mkdir -p "$(dirname "$DMG")"
rm -f "$DMG"
hdiutil create -srcfolder "$CLEAN" -volname "$VOLNAME" -fs HFS+ \
    -format UDZO -imagekey zlib-level=9 -o "$DMG" -quiet

echo "Created $DMG"
