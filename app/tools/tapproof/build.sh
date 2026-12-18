#!/bin/bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIVE="$HERE/../../Sources/BeatKey/Live"
OUT="$HERE/../../build/Tap Proof.app"
trap 'rc=$?; [ "$rc" -eq 0 ] || echo "ERROR tapproof build: exit $rc" >&2' EXIT
mkdir -p "$OUT/Contents/MacOS"
xcrun swiftc -O -target "$(uname -m)-apple-macos14.2" -o "$OUT/Contents/MacOS/tapproof" \
  "$HERE/main.swift" "$LIVE/HAL.swift" "$LIVE/TapRig.swift" "$LIVE/CoreAudioTaps.swift" "$LIVE/PCM.swift"
cp "$HERE/Info.plist" "$OUT/Contents/Info.plist"
codesign --force --options runtime --entitlements "$HERE/../../entitlements-app.plist" \
  --sign "${SIGN_IDENTITY:--}" "$OUT"
codesign --verify --strict "$OUT"
echo "built: $OUT"
