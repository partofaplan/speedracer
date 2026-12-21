#!/bin/sh
# Builds SpeedRacer.app and packs it into build/SpeedRacer-<version>.dmg: the app beside a link to
# Applications, to drag it onto. Needs only the Xcode Command Line Tools.
#   scripts/make-dmg.sh
# The version comes from scripts/build-app.sh. The app inside is signed as build-app.sh signs it:
# ad hoc unless SPEEDRACER_SIGN_IDENTITY names an identity in your keychain.
set -e
cd "$(dirname "$0")/.."
scripts/build-app.sh
APP="build/SpeedRacer.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
DMG="build/SpeedRacer-$VERSION.dmg"

WORK="$(mktemp -d)"
MOUNT=""
cleanup() {
  if [ -n "$MOUNT" ]; then hdiutil detach "$MOUNT" -quiet 2>/dev/null || true; fi
  rm -rf "$WORK"
}
trap cleanup EXIT

# What the disk image holds: the app, a link to Applications, and the app's icon for the disk itself.
mkdir "$WORK/root"
ditto "$APP" "$WORK/root/SpeedRacer.app"
ln -s /Applications "$WORK/root/Applications"
cp build/AppIcon.icns "$WORK/root/.VolumeIcon.icns"

# Made writable first, so the disk can be marked as having an icon of its own, then compressed.
hdiutil create -volname "SpeedRacer $VERSION" -srcfolder "$WORK/root" -fs HFS+ -format UDRW -ov "$WORK/rw.dmg" >/dev/null
MOUNT="$WORK/mount"
mkdir "$MOUNT"
hdiutil attach "$WORK/rw.dmg" -mountpoint "$MOUNT" -nobrowse -noautoopen -quiet
if command -v SetFile >/dev/null 2>&1; then
  SetFile -a C "$MOUNT"
else
  echo "note: SetFile was not found, so the disk keeps the standard icon"
fi
rm -rf "$MOUNT/.fseventsd"
hdiutil detach "$MOUNT" -quiet
MOUNT=""

rm -f "$DMG"
hdiutil convert "$WORK/rw.dmg" -format UDZO -imagekey zlib-level=9 -o "$DMG" >/dev/null
hdiutil verify "$DMG" >/dev/null
echo "Built $DMG"
shasum -a 256 "$DMG"
