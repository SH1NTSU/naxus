#!/bin/zsh
# Builds build/Naxus.app: SwiftPM binary + web/panel.html + Info.plist, signed with the
# Apple Development identity so macOS keeps the Accessibility/Automation grants across rebuilds.
set -e
cd "${0:A:h}/.."
swift build -c release
APP=build/Naxus.app
rm -rf $APP
mkdir -p $APP/Contents/MacOS $APP/Contents/Resources
cp .build/release/Naxus $APP/Contents/MacOS/Naxus
cp web/*.html web/*.js web/*.css $APP/Contents/Resources/
cat > $APP/Contents/Info.plist <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>io.github.naxus.Naxus</string>
  <key>CFBundleName</key><string>Naxus</string>
  <key>CFBundleExecutable</key><string>Naxus</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.2</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSUIElement</key><true/>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
  <key>NSAppleEventsUsageDescription</key><string>Naxus reads the page in your browser tab so it can answer questions about it.</string>
</dict></plist>
EOF
swift scripts/make-icon.swift build/AppIcon.iconset && iconutil -c icns build/AppIcon.iconset -o $APP/Contents/Resources/AppIcon.icns
ID=$(security find-identity -p codesigning -v | awk -F'"' '/Apple Development/{print $2; exit}')
codesign --force --sign "${ID:--}" $APP
echo "built $APP (signed: ${ID:-ad-hoc})"
