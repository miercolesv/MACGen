#!/bin/sh
# Builds MACGenApp in release mode and packages it as dist/MACGen.app
# (ad-hoc signed, Apple Silicon, macOS 14+).
# Usage: Scripts/make-app.sh
set -eu

cd "$(dirname "$0")/.."

APP_NAME="MACGen"
BUNDLE_ID="pt.happycode.macgen"
VERSION="1.0"
APP="dist/$APP_NAME.app"

swift build -c release --product MACGenApp
BIN="$(swift build -c release --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp "$BIN/MACGenApp" "$APP/Contents/MacOS/$APP_NAME"
# MACGenCore's resources (registry.macgen, brands.txt); Bundle.module looks in Contents/Resources.
cp -R "$BIN/MACGen_MACGenCore.bundle" "$APP/Contents/Resources/"
cp "Scripts/assets/MACGen.icns" "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>          <string>$APP_NAME</string>
    <key>CFBundleIdentifier</key>          <string>$BUNDLE_ID</string>
    <key>CFBundleName</key>                <string>$APP_NAME</string>
    <key>CFBundleDisplayName</key>         <string>MAC Address Generator</string>
    <key>CFBundlePackageType</key>         <string>APPL</string>
    <key>CFBundleIconFile</key>            <string>MACGen.icns</string>
    <key>CFBundleShortVersionString</key>  <string>$VERSION</string>
    <key>CFBundleVersion</key>             <string>1</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>LSMinimumSystemVersion</key>      <string>14.0</string>
    <key>LSApplicationCategoryType</key>   <string>public.app-category.developer-tools</string>
    <key>NSHighResolutionCapable</key>     <true/>
    <key>NSPrincipalClass</key>            <string>NSApplication</string>
</dict>
</plist>
EOF

# Ad-hoc signature (required to run on Apple Silicon). Replace "-" with a
# "Developer ID Application: ..." identity to distribute outside this Mac.
codesign --force --deep --sign - "$APP"
codesign --verify --strict "$APP"

echo "Created $APP"
