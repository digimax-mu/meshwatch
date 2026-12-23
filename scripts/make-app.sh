#!/bin/bash
# Builds build/MeshWatch.app and its zip. Usage: scripts/make-app.sh <version>
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:?usage: scripts/make-app.sh <version>}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "make-app: '$VERSION' is not three numbers like 0.1.0" >&2; exit 1; }

swift build -c release --product MeshWatch
BIN="$(swift build -c release --show-bin-path)/MeshWatch"
# Put together in a temporary folder: iCloud and Finder add marks inside Documents that code signing refuses.
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
APP="$WORK/MeshWatch.app"; ICONS="$WORK/icon.iconset"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$ICONS" build
cp "$BIN" "$APP/Contents/MacOS/MeshWatch"
swift scripts/make-icon.swift "$WORK/icon.png"
for size in 16 32 128 256 512; do
    sips -z $size $size "$WORK/icon.png" --out "$ICONS/icon_${size}x${size}.png" > /dev/null
    sips -z $((size * 2)) $((size * 2)) "$WORK/icon.png" --out "$ICONS/icon_${size}x${size}@2x.png" > /dev/null
done
iconutil -c icns "$ICONS" -o "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>MeshWatch</string>
    <key>CFBundleIdentifier</key><string>mu.digimax.meshwatch</string>
    <key>CFBundleExecutable</key><string>MeshWatch</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION}</string>
    <key>CFBundleVersion</key><string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSLocalNetworkUsageDescription</key><string>MeshWatch pings your router and mesh nodes to see whether the connection is steady.</string>
    <key>NSLocationWhenInUseUsageDescription</key><string>macOS hides which WiFi unit is which without this. MeshWatch uses it to tell your router and nodes apart, never to find where you are.</string>
    <key>NSLocationUsageDescription</key><string>macOS hides which WiFi unit is which without this. MeshWatch uses it to tell your router and nodes apart, never to find where you are.</string>
    <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
    <key>NSHumanReadableCopyright</key><string>Copyright 2026 Digimax Ltd</string>
</dict>
</plist>
PLIST
# One lasting identity, so that the local network permission survives updates; ad hoc where this Mac has none.
IDENTITY="${SIGN_IDENTITY:-Digimax Local Signing}"
security find-identity -p codesigning | grep -q "\"$IDENTITY\"" || { echo "make-app: no \"$IDENTITY\"; signing ad hoc" >&2; IDENTITY="-"; }
codesign --force --sign "$IDENTITY" "$APP"
codesign --verify --strict --deep "$APP"
rm -rf build/MeshWatch.app "build/MeshWatch-$VERSION.zip"
ditto -c -k --sequesterRsrc --keepParent "$APP" "build/MeshWatch-$VERSION.zip"
ditto "$APP" build/MeshWatch.app
echo "Built build/MeshWatch.app and build/MeshWatch-$VERSION.zip"
