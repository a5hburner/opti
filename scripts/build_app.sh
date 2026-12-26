#!/bin/zsh
# Builds Opti.app into ./build. Usage: scripts/build_app.sh
set -euo pipefail
cd "$(dirname "$0")/.."

APP=build/Opti.app
swift build -c release 2>&1 | grep -v "search path" || true
BIN="$(swift build -c release --show-bin-path)/Opti"
[[ -x "$BIN" ]] || { echo "build failed"; exit 1; }

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Opti"
# The helper AI apps start to use Opti's tools (MCP).
cp "$(dirname "$BIN")/opti-mcp" "$APP/Contents/MacOS/opti-mcp"

if [[ ! -f Resources/AppIcon.icns ]]; then
  ICONSET="$(mktemp -d)/AppIcon.iconset"
  swift scripts/make_icon.swift "$ICONSET" 2>/dev/null
  iconutil -c icns "$ICONSET" -o Resources/AppIcon.icns
fi
cp Resources/AppIcon.icns "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Opti</string>
  <key>CFBundleDisplayName</key><string>Opti</string>
  <key>CFBundleIdentifier</key><string>local.opti.cleaner</string>
  <key>CFBundleExecutable</key><string>Opti</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.2</string>
  <key>CFBundleVersion</key><string>3</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPhotoLibraryUsageDescription</key><string>Opti searches your Photos library when you use Search Photos, and exports the ones you choose. Nothing leaves your Mac.</string>
  <key>NSMicrophoneUsageDescription</key><string>Opti records sound from the microphone only when you turn it on for a screen recording.</string>
  <key>NSAppleEventsUsageDescription</key><string>Opti asks Finder to empty the Trash when you choose Empty Trash, and System Events to list or remove apps that open at login.</string>
</dict></plist>
PLIST

codesign --force --deep --sign - "$APP"
echo "Built $PWD/$APP"
