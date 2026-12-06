#!/bin/zsh
# Builds MicLock.app next to this script. Usage: ./build.sh [--install]
set -euo pipefail
cd "$(dirname "$0")"
APP=build/MicLock.app
rm -rf build && mkdir -p "$APP/Contents/MacOS" && touch build/.metadata_never_index  # keep Spotlight showing only the installed copy
swiftc -O -target "$(uname -m)-apple-macos13.0" -o "$APP/Contents/MacOS/MicLock" Sources/main.swift \
  -framework AppKit -framework CoreAudio -framework AudioToolbox -framework SwiftUI -framework ServiceManagement
mkdir -p "$APP/Contents/Resources" && cp Icon/AppIcon.icns "$APP/Contents/Resources/"  # regenerate with: swift Icon/make-icon.swift
cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>MicLock</string>
  <key>CFBundleIdentifier</key><string>local.miclock</string>
  <key>CFBundleExecutable</key><string>MicLock</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSUIElement</key><true/>
</dict></plist>
EOF
codesign --force --sign - "$APP"
echo "Built $APP"
if [[ "${1:-}" == "--install" ]]; then
  pkill -x MicLock 2>/dev/null || true
  rm -rf /Applications/MicLock.app && cp -R "$APP" /Applications/
  touch /Applications/MicLock.app  # refresh Finder's icon cache
  open /Applications/MicLock.app
  echo "Installed to /Applications and launched"
fi
