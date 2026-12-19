#!/bin/zsh
# Builds build/Naxus.app: SwiftPM binary + web/ + Info.plist.
# By default it signs with your Apple Development identity when you have one, so macOS keeps the
# Accessibility/Automation grants across rebuilds, and falls back to an ad-hoc signature.
#   NAXUS_SIGN=-          force an ad-hoc signature (used for the public release zip)
#   NAXUS_UNIVERSAL=1     build for Apple silicon and Intel (needs Xcode)
#   NAXUS_VERSION=0.3.0   version written into Info.plist
set -e
cd "${0:A:h}/.."
ARCH=()
[[ -n "$NAXUS_UNIVERSAL" ]] && ARCH=(--arch arm64 --arch x86_64)
swift build -c release $ARCH
BIN=$(swift build -c release $ARCH --show-bin-path)
APP=build/Naxus.app
rm -rf $APP
mkdir -p $APP/Contents/MacOS $APP/Contents/Resources
cp "$BIN/Naxus" $APP/Contents/MacOS/Naxus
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
[[ -n "$NAXUS_VERSION" ]] && /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $NAXUS_VERSION" $APP/Contents/Info.plist
swift scripts/make-icon.swift build/AppIcon.iconset && iconutil -c icns build/AppIcon.iconset -o $APP/Contents/Resources/AppIcon.icns
ID=$NAXUS_SIGN
[[ -z "$ID" ]] && ID=$(security find-identity -p codesigning -v | awk -F'"' '/Apple Development/{print $2; exit}')
codesign --force --sign "${ID:--}" $APP
[[ "${ID:--}" == "-" ]] && ID=ad-hoc
echo "built $APP (signed: $ID)"
