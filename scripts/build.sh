#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
config="${1:-release}"
swift build -c "$config" --product LightSign
bin="$(swift build -c "$config" --show-bin-path)"
app="$PWD/dist/轻签.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" .build/LightSign.iconset
swift scripts/Icon.swift "$PWD/.build/LightSign.iconset"
iconutil -c icns .build/LightSign.iconset -o "$app/Contents/Resources/LightSign.icns"
install -m 755 "$bin/LightSign" "$app/Contents/MacOS/LightSign"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>轻签</string>
<key>CFBundleDisplayName</key><string>轻签</string>
<key>CFBundleExecutable</key><string>LightSign</string>
<key>CFBundleIconFile</key><string>LightSign</string>
<key>CFBundleIdentifier</key><string>local.lightsign.desktop</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>5</string>
<key>CFBundleShortVersionString</key><string>1.2.1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
codesign --force --sign - "$app"
codesign --verify --strict --deep "$app"
echo "$app"
