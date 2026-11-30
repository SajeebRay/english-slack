#!/bin/bash
# Builds English Slack.app and installs it to ~/Applications.
set -euo pipefail
cd "$(dirname "$0")"
APP="build/English Slack.app"
mkdir -p build
ARCH="$(uname -m)"   # arm64 (Apple silicon) or x86_64 (Intel)
swiftc -parse-as-library -O -target "$ARCH-apple-macos14" Sources/*.swift -o build/EnglishSlack
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp build/EnglishSlack "$APP/Contents/MacOS/EnglishSlack"
cp Icon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>English Slack</string>
  <key>CFBundleDisplayName</key><string>English Slack</string>
  <key>CFBundleIdentifier</key><string>local.englishslack</string>
  <key>CFBundleExecutable</key><string>EnglishSlack</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
mkdir -p ~/Applications
rm -rf ~/Applications/"English Slack.app"
cp -R "$APP" ~/Applications/
echo "Installed: ~/Applications/English Slack.app"
