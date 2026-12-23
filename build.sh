#!/bin/bash
# Builds Wingman.app into ~/Applications. ./build.sh [--dev] [--run]
# --dev adds the command-line test driver. Leave it off for the copy you keep.
set -euo pipefail
cd "$(dirname "$0")"
APP="$HOME/Applications/Wingman.app"
SCRATCH=.build
CONFIG=release
if [[ " $* " == *" --dev "* ]]; then export WINGMAN_DEV=1; CONFIG=debug; SCRATCH=.build/dev; fi
swift build -c "$CONFIG" --product Wingman --scratch-path "$SCRATCH" 2>&1 | { grep -E "error|warning: unre|Compiling|Build complete" || true; } | tail -20
BIN="$(swift build -c "$CONFIG" --product Wingman --scratch-path "$SCRATCH" --show-bin-path)/Wingman"

pkill -x Wingman 2>/dev/null && sleep 0.5 || true
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/Wingman"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Wingman</string>
  <key>CFBundleIdentifier</key><string>com.aarushgupta.wingman</string>
  <key>CFBundleExecutable</key><string>Wingman</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Wingman listens while you hold the talk key.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>Wingman turns what you say into text on this Mac.</string>
</dict></plist>
PLIST
# A real certificate keeps the Accessibility permission across rebuilds; an ad-hoc signature would lose it each time.
# "Nimbus Dev" is the self-signed certificate already in the login keychain.
xattr -cr "$APP"
codesign --force --sign "${WINGMAN_SIGN:-Nimbus Dev}" --identifier com.aarushgupta.wingman "$APP"
echo "Built $APP ($CONFIG)"
if [[ " $* " == *" --run "* ]]; then open "$APP"; fi
