#!/bin/zsh
# Compile SolidtimeBar.swift en SolidtimeBar.app (app de barre de menus, sans icône dans le Dock).
# Binaire universel (Apple Silicon + Intel). Produit aussi SolidtimeBar.zip pour les releases.
# Version : ./build.sh 1.2.0  (ou variable VERSION), sinon dernier tag git, sinon 0.0.0.
set -e
cd "$(dirname "$0")"
APP=SolidtimeBar.app
VERSION=${1:-${VERSION:-$(git describe --tags --abbrev=0 2>/dev/null || echo 0.0.0)}}
VERSION=${VERSION#v}
BUILD_DIR=$(mktemp -d)
trap 'rm -rf "$BUILD_DIR"' EXIT

rm -rf $APP SolidtimeBar.zip
mkdir -p $APP/Contents/MacOS $APP/Contents/Resources
cp icon/AppIcon.icns $APP/Contents/Resources/AppIcon.icns
for ARCH in arm64 x86_64; do
  swiftc -O -parse-as-library -target "$ARCH-apple-macos14" SolidtimeBar.swift -o "$BUILD_DIR/SolidtimeBar-$ARCH"
done
lipo -create "$BUILD_DIR/SolidtimeBar-arm64" "$BUILD_DIR/SolidtimeBar-x86_64" -output $APP/Contents/MacOS/SolidtimeBar

cat > $APP/Contents/Info.plist <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>SolidtimeBar</string>
  <key>CFBundleDisplayName</key><string>SolidtimeBar</string>
  <key>CFBundleIdentifier</key><string>local.solidtimebar</string>
  <key>CFBundleExecutable</key><string>SolidtimeBar</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>LSUIElement</key><true/>
</dict></plist>
EOF
codesign --force --sign - $APP
ditto -c -k --keepParent $APP SolidtimeBar.zip
echo "OK -> $PWD/$APP (v$VERSION)"
echo "Zip -> $PWD/SolidtimeBar.zip  sha256: $(shasum -a 256 SolidtimeBar.zip | cut -d' ' -f1)"
