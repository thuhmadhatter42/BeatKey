#!/bin/sh
set -eu
[ "$#" -ge 1 ] || { echo "ERROR build: swiftpm.sh needs a subcommand (build, test, run, ...)"; exit 2; }
sub="$1"; shift
case "$sub" in
  build|test|run) ;;
  *) exec swift "$sub" "$@" ;;
esac
for a in "$@"; do
  [ "$a" != --arch ] || { echo "ERROR build: --arch makes SwiftPM use the swiftbuild engine, whose compilation cache pre-allocates ~39 GB; build each --triple and lipo them"; exit 2; }
  [ "$a" != --build-system ] || { echo "ERROR build: swiftpm.sh fixes the build system to native; do not pass --build-system"; exit 2; }
done
exec swift "$sub" --build-system native "$@"
