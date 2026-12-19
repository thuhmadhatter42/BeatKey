#!/bin/sh
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
[ $# -eq 3 ] || { echo "usage: sh tools/livebench/run.sh <songs.tsv> <work folder> <name>" >&2; exit 2; }
SONGS=$1 WORK=$2 NAME=$3
MAIN=$(cd "$(git -C "$REPO" rev-parse --path-format=absolute --git-common-dir)/.." && pwd)
BIN="$MAIN/bin"
[ -x "$BIN/ffmpeg" ] || { echo "livebench: REFUSED: no ffmpeg in $BIN (deps.sh)" >&2; exit 1; }
mkdir -p "$WORK"
python3 "$HERE/prep.py" --songs "$SONGS" --work "$WORK" --ffmpeg "$BIN/ffmpeg" --root "$MAIN"
sh "$REPO/core/build.sh" >/dev/null
OUT="$REPO/core/build.noindex"
clang++ -std=c++17 -Wall -Wextra -Werror -O2 -ffp-contract=off -I"$REPO/core/include" \
  -I"$REPO/core/vendor/libsamplerate-0.2.2/include" "$HERE/livebench.cpp" "$OUT/libbeatkey.a" \
  -framework Accelerate -o "$WORK/livebench"
"$WORK/livebench" "$REPO/models/deeptemp-k16-3.bkw" "$SONGS" "$WORK/pcm" "$WORK/$NAME.jsonl"
python3 "$HERE/score.py" "$SONGS" "$WORK/$NAME.jsonl"
