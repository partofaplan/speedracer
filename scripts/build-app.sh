#!/bin/sh
# Builds SpeedRacer.app into ./build. Needs only the Xcode Command Line Tools.
#   scripts/build-app.sh          release build
#   scripts/build-app.sh debug    debug build
set -e
cd "$(dirname "$0")/.."
CONFIG="${1:-release}"
APP="build/SpeedRacer.app"
# The version people see in About SpeedRacer and in the disk image's name. Raise it for each release.
VERSION="1.2.0"
BUILD="3"

swift build -c "$CONFIG" --product SpeedRacer
BIN="$(swift build -c "$CONFIG" --show-bin-path)/SpeedRacer"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/SpeedRacer"
# A release build drops its debugging entries: they point only into this Mac's build folder, which
# names your home folder, and a copy given to others has no use for them.
if [ "$CONFIG" = release ]; then strip -S "$APP/Contents/MacOS/SpeedRacer"; fi

# The icon is drawn by a script and cached, since it rarely changes.
if [ ! -f build/AppIcon.icns ] || [ scripts/make-icon.swift -nt build/AppIcon.icns ]; then
  SET="build/AppIcon.iconset"
  rm -rf "$SET" && mkdir -p "$SET"
  swift scripts/make-icon.swift build/icon-1024.png
  for size in 16 32 128 256 512; do
    sips -z "$size" "$size" build/icon-1024.png --out "$SET/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z "$double" "$double" build/icon-1024.png --out "$SET/icon_${size}x${size}@2x.png" >/dev/null
  done
  iconutil -c icns "$SET" -o build/AppIcon.icns
  rm -rf "$SET"
fi
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>SpeedRacer</string>
  <key>CFBundleDisplayName</key><string>SpeedRacer</string>
  <key>CFBundleIdentifier</key><string>dev.speedracer.app</string>
  <key>CFBundleExecutable</key><string>SpeedRacer</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${BUILD}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSDownloadsFolderUsageDescription</key><string>SpeedRacer uses this folder only for automations you have given it to.</string>
  <key>NSDesktopFolderUsageDescription</key><string>SpeedRacer uses this folder only for automations you have given it to.</string>
  <key>NSDocumentsFolderUsageDescription</key><string>SpeedRacer uses this folder only for automations you have given it to.</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

# Ad-hoc signature by default: enough to run on this Mac. macOS then treats every build as a new
# app, so it asks again for folder access and for saved logins. To keep those across rebuilds, sign
# with a fixed identity from your keychain: SPEEDRACER_SIGN_IDENTITY="Name" scripts/build-app.sh
# (`security find-identity -v -p codesigning` lists them). Distributing to others needs a Developer ID.
if [ -n "${SPEEDRACER_SIGN_IDENTITY:-}" ]; then
  codesign --force --sign "$SPEEDRACER_SIGN_IDENTITY" "$APP"
else
  codesign --force --sign - "$APP" >/dev/null 2>&1
fi
echo "Built $APP"
