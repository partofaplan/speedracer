#!/bin/sh
# Builds SpeedRacer.app into ./build. Needs only the Xcode Command Line Tools.
#   scripts/build-app.sh          release build
#   scripts/build-app.sh debug    debug build
set -e
cd "$(dirname "$0")/.."
CONFIG="${1:-release}"
APP="build/SpeedRacer.app"

swift build -c "$CONFIG" --product SpeedRacer
BIN="$(swift build -c "$CONFIG" --show-bin-path)/SpeedRacer"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/SpeedRacer"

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

cat > "$APP/Contents/Info.plist" <<'PLIST'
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
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

# Ad-hoc signature: enough to run on this Mac. Distributing to others needs a Developer ID.
codesign --force --sign - "$APP" >/dev/null 2>&1
echo "Built $APP"
