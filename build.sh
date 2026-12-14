#!/bin/zsh
# Compile SolidtimeBar.swift en SolidtimeBar.app (app de barre de menus, sans icône dans le Dock).
set -e
cd "$(dirname "$0")"
APP=SolidtimeBar.app
rm -rf $APP
mkdir -p $APP/Contents/MacOS
swiftc -O -parse-as-library -target "$(uname -m)-apple-macos14" SolidtimeBar.swift -o $APP/Contents/MacOS/SolidtimeBar
cat > $APP/Contents/Info.plist <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>SolidtimeBar</string>
  <key>CFBundleIdentifier</key><string>local.solidtimebar</string>
  <key>CFBundleExecutable</key><string>SolidtimeBar</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
</dict></plist>
EOF
codesign --force --sign - $APP
echo "OK -> $PWD/$APP"
