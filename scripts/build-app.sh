#!/usr/bin/env bash
# Builds build/CCJobs.app with an ad-hoc signature. Notifications need a bundle, so a bare executable will not do.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release
app=build/CCJobs.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp .build/release/CCJobs "$app/Contents/MacOS/CCJobs"
cp Resources/AppIcon.icns "$app/Contents/Resources/"
cat >"$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.yokonao.ccjobs-proto</string>
  <key>CFBundleName</key><string>ccjobs</string>
  <key>CFBundleExecutable</key><string>CCJobs</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST
codesign --force --sign - "$app"
echo "built $app"
