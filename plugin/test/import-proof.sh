#!/bin/sh
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
[ $# -ge 3 ] || { echo "usage: import-proof.sh <folder with ffmpeg + ffprobe> <face_test binary> <file=BPM,KEY>..." >&2; exit 2; }
BIN=$1
FACE=$2
shift 2
COUNT=$#
FILES=$(printf '%s;' "$@")
WIRE="proof$$"
T=$(mktemp -d "$ROOT/plugin/build.noindex/proof.XXXXXX")
mkdir -p "$T/logs" "$T/shots"
echo "import-proof: logs in $T"
(cd "$ROOT/app" && BKP_IMPORT_BIN="$BIN" BKP_IMPORT_WIRE="$WIRE" BKP_IMPORT_COUNT="$COUNT" \
  "$ROOT/app/swiftpm.sh" test --skip-build --filter testServeARealFileToThePlugin) > "$T/app.txt" 2>&1 &
APP=$!
sleep 8
rc=0
BKP_IMPORT_FILES="$FILES" BKP_IMPORT_WIRE="$WIRE" BKP_FACE_SUITE=com.jshriver.beatkey.plugin.test BEATKEY_LOG_DIR="$T/logs" \
  "$FACE" "$ROOT/models/deeptemp-k16-3.bkw" "$T/shots" > "$T/face.txt" 2>&1 || rc=1
wait $APP || rc=1
grep -E "IMPORT PROOF|FAIL|checks passed" "$T/face.txt" || rc=1
grep -E "error:|Executed" "$T/app.txt" | tail -2
exit $rc
