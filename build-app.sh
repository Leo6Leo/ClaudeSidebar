#!/bin/zsh
# Builds ClaudeSidebar.app next to this script.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release
APP=ClaudeSidebar.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/ClaudeSidebar "$APP/Contents/MacOS/ClaudeSidebar"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Claude Sidebar</string>
  <key>CFBundleDisplayName</key><string>Claude Sidebar</string>
  <key>CFBundleIdentifier</key><string>local.leoleo.claude-sidebar</string>
  <key>CFBundleExecutable</key><string>ClaudeSidebar</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
# The icons, drawn by icon/make-icon.swift. The light one is the bundle's icon;
# the app swaps in the dark one itself while the system is in dark mode.
if [ -f icon/icon-light-1024.png ]; then
  SET=$(mktemp -d)/AppIcon.iconset
  mkdir -p "$SET" "$APP/Contents/Resources"
  for s in 16 32 128 256 512; do
    sips -z $s $s icon/icon-light-1024.png --out "$SET/icon_${s}x${s}.png" >/dev/null
    sips -z $((s * 2)) $((s * 2)) icon/icon-light-1024.png --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$SET" -o "$APP/Contents/Resources/AppIcon.icns"
  cp icon/icon-light-1024.png "$APP/Contents/Resources/AppIconLight.png"
  cp icon/icon-dark-1024.png "$APP/Contents/Resources/AppIconDark.png"
fi
codesign --force --sign - "$APP"
echo "Built $(pwd)/$APP"
