#!/bin/sh
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="$HERE/../../app/build/probe"
ID="${1:-com.jshriver.permsprobe0193}"
APP="$OUT/PermsProbe.app"
/bin/mkdir -p "$APP/Contents/MacOS"
/usr/bin/xcrun swiftc -O -target arm64-apple-macos13.0 -o "$APP/Contents/MacOS/PermsProbe" "$HERE/main.swift"
/bin/cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$ID</string>
<key>CFBundleName</key><string>PermsProbe</string>
<key>CFBundleExecutable</key><string>PermsProbe</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
</dict></plist>
PLIST
/usr/bin/codesign --force --options runtime --timestamp --sign "Developer ID Application: J Shriver (9WTFGV63S2)" "$APP"
/usr/bin/codesign --verify --strict --verbose=2 "$APP"
echo "built $APP ($ID)"
