#!/bin/sh
# plugin/build.sh: builds, signs and checks the Beat Key plug-in bundles (plan step 8, A6).
#   sh plugin/build.sh            (any cwd; reads ../VERSION, never changes it)
#
#   plugin/build.noindex/Beat Key.component   AU    (aufx BtKy FLRc)
#   plugin/build.noindex/Beat Key.vst3        VST3  (class 42744B79416E6C7A56535433464C5263)
#   plugin/build.noindex/Beat Key.aaxplugin   AAX Native (FLRc BtKy) + AudioSuite Analyze (FLRc BtKA); AAXLibrary from
#                                             plugin/vendor/aax-sdk-2.9.0
#   plugin/build.noindex/Beat Key MIDI.*      the MIDI variant of both (plugin/build-midi.sh, step 15)
#
# Each bundle links its own copy of the core (core/build.noindex/libbeatkey.a) and the instance layer,
# and carries the weights (models/deeptemp-k16-3.bkw, CC BY-NC-SA, a data file, never compiled in) in
# Contents/Resources.  Universal arm64 + x86_64, macOS 12.0 minimum, -Wall -Wextra -Werror on our code.
# Signs with Developer ID (hardened runtime + timestamp), verifies, then runs plugin/smoke.sh.
# Never notarizes, never installs (plugin/validate.sh installs for the validator gate), never writes
# outside plugin/build.noindex and core/build.noindex, except its own log (app/build/plugin-build-<version>.log).
# Every refusal prints a reason and exits non-zero.
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
ROOT_P=$(cd "$HERE/.." && pwd -P)
cd "$HERE"

refuse() { echo "plugin/build.sh: REFUSED: $*" >&2; exit 1; }

[ -f "$ROOT/VERSION" ] || refuse "VERSION not found at $ROOT/VERSION"
VERSION=$(tr -d ' \n' < "$ROOT/VERSION")
case "$VERSION" in [0-9]*.[0-9]*.[0-9]*) ;; *) refuse "VERSION '$VERSION' is not major.minor.patch" ;; esac

# The run's own log, beside the app's build logs: app/build/plugin-build-<version>.log (house rule: a build's
# output lands where someone reads it, also when this script is run alone).  The script runs itself again
# with its output going to the terminal and the log; BKP_BUILD_LOG says the second run is that one.
if [ -z "${BKP_BUILD_LOG:-}" ]; then
  mkdir -p "$ROOT/app/build" || refuse "cannot make $ROOT/app/build for the build log"
  BKP_BUILD_LOG="$ROOT/app/build/plugin-build-$VERSION.log"
  ST="$ROOT/app/build/plugin-build-$VERSION.status"
  echo "plugin/build.sh: log $BKP_BUILD_LOG"
  { BKP_BUILD_LOG="$BKP_BUILD_LOG" sh "$HERE/build.sh" "$@" 2>&1; echo $? > "$ST"; } | tee "$BKP_BUILD_LOG"
  rc=$(cat "$ST" 2>/dev/null || echo 1)
  rm -f "$ST"
  [ "$rc" = 0 ] || echo "plugin/build.sh: FAILED (exit $rc); log $BKP_BUILD_LOG" >&2
  exit "$rc"
fi
OLDIFS=$IFS; IFS=.; set -- $VERSION; IFS=$OLDIFS
[ "$1" -le 255 ] && [ "$2" -le 255 ] && [ "$3" -le 255 ] || refuse "VERSION $VERSION does not fit the AU version integer (each part 0-255); raise the middle number (J decides when)"
AUVERSION=$(( ($1 << 16) | ($2 << 8) | $3 ))

SIGN_ID="Developer ID Application: J Shriver (9WTFGV63S2)"
OUT="$HERE/build.noindex"
OBJ="$OUT/obj"
DSYM="$OUT/dSYM-$VERSION"
WEIGHTS="$ROOT/models/deeptemp-k16-3.bkw"
CORELIB="$ROOT/core/build.noindex/libbeatkey.a"
ARCHS_FLAGS="-arch arm64 -arch x86_64 -mmacosx-version-min=12.0"
CF="$ARCHS_FLAGS -Wall -Wextra -Werror -O2 -g -fvisibility=hidden"
DEFS="-DBKP_VERSION=\"$VERSION\""
[ -f "$WEIGHTS" ] || refuse "no weights at $WEIGHTS"
rm -rf "$OBJ"
mkdir -p "$OBJ/au" "$OBJ/vst3" "$OBJ/aax"

unmapped() { "$@" "-ffile-prefix-map=$ROOT=." "-ffile-prefix-map=$ROOT_P=."; }
with_inc() { unmapped "$@" -I"$ROOT/core/include" -I"$HERE/shared"; }

scrub() {
  mkdir -p "$DSYM" || refuse "cannot make $DSYM"
  rm -rf "$DSYM/$2.dSYM"
  dsymutil "$1" -o "$DSYM/$2.dSYM" || refuse "dsymutil failed on $2; not stripped, its crash symbols would be lost"
  strip -S "$1" || refuse "strip -S failed on $2"
  if LC_ALL=C grep -a -F -q -e "$ROOT" -e "$ROOT_P" "$1"; then refuse "$2 still carries this repo's path after the strip"; fi
  echo "debug map stripped: $2 (file and line for its crashes: $DSYM/$2.dSYM)"
}

check_universal() {   # $1 = Mach-O file
  a=$(lipo -archs "$1" 2>&1) || { echo "$a" >&2; refuse "lipo failed on $1"; }
  [ "$a" = "x86_64 arm64" ] || refuse "$1 archs are '$a', want 'x86_64 arm64'"
  echo "lipo -archs: $a  ($(basename "$1"))"
}
sign_bundle() {       # $1 = bundle
  security find-identity -v -p codesigning | grep -q "$SIGN_ID" || refuse "signing identity '$SIGN_ID' is not in the keychain"
  scrub "$1/Contents/MacOS/Beat Key" "$(basename "$1")"
  out=$(codesign --force --options runtime --timestamp -s "$SIGN_ID" "$1" 2>&1) || { echo "$out" >&2; refuse "codesign failed on $1"; }
  out=$(codesign --verify --deep --strict --verbose=2 "$1" 2>&1) || { echo "$out" >&2; refuse "codesign --verify --deep --strict failed on $1"; }
  echo "signed + verified: $(basename "$1")"
}
bundle_skeleton() {   # $1 = bundle, $2 = Info.plist.in
  rm -rf "$1"
  mkdir -p "$1/Contents/MacOS" "$1/Contents/Resources"
  sed -e "s/@VERSION@/$VERSION/g" -e "s/@AUVERSION@/$AUVERSION/g" "$2" > "$1/Contents/Info.plist"
  plutil -lint "$1/Contents/Info.plist" >/dev/null || refuse "$2 does not make a valid plist"
  printf 'BNDL????' > "$1/Contents/PkgInfo"
  cp "$WEIGHTS" "$1/Contents/Resources/deeptemp-k16-3.bkw"
  # the faceplate's grain (Theme.swift Textures: the plug-in looks in its own bundle first)
  for tex in noise.png brushed.png; do
    cp "$ROOT/app/Sources/BeatKey/Resources/$tex" "$1/Contents/Resources/$tex" || refuse "no texture $tex"
  done
  # the face's MANUAL and WHAT'S NEW: the app's own pages, opened offline from the bundle
  for page in Manual.html WhatsNew.html; do
    [ -f "$ROOT/app/pages/$page" ] || refuse "no app/pages/$page"
    cp "$ROOT/app/pages/$page" "$1/Contents/Resources/$page"
  done
}

echo "== the core"
sh "$ROOT/core/build.sh" >/dev/null || refuse "core/build.sh failed (run it alone to see why)"
check_universal "$CORELIB"

echo "== the instance layer + the SwiftUI face, one Swift module per format (A6)"
with_inc clang++ -std=c++17 $CF "$DEFS" -c shared/bkp.cpp -o "$OBJ/bkp.o"
sh ui/build-face.sh BeatKeyAU "$OBJ/au" "$VERSION" || refuse "the AU face did not build"
sh ui/build-face.sh BeatKeyVST3 "$OBJ/vst3" "$VERSION" || refuse "the VST3 face did not build"
sh ui/build-face.sh BeatKeyAAX "$OBJ/aax" "$VERSION" || refuse "the AAX face did not build"

# ---- AU ----
echo "== AU: Beat Key.component"
SDK="$HERE/vendor/AudioUnitSDK-1.4.0"
[ -d "$SDK/src/AudioUnitSDK" ] || refuse "AudioUnitSDK not found at $SDK"
for f in "$SDK"/src/AudioUnitSDK/*.cpp; do
  n=$(basename "$f" .cpp)
  # vendored Apple code is compiled as shipped; its warnings are Apple's, ours stay -Werror
  unmapped clang++ -std=c++23 $ARCHS_FLAGS -O2 -g -fvisibility=hidden -w -I"$SDK/include" -c "$f" -o "$OBJ/au/sdk_$n.o"
done
with_inc clang++ -std=c++23 $CF "$DEFS" -isystem "$SDK/include" -c au/beatkey_au.cpp -o "$OBJ/au/beatkey_au.o"
with_inc clang -fobjc-arc $CF -c au/beatkey_au_view.m -o "$OBJ/au/beatkey_au_view.o"
AU="$OUT/Beat Key.component"
bundle_skeleton "$AU" au/Info.plist.in
clang++ -bundle $ARCHS_FLAGS -o "$AU/Contents/MacOS/Beat Key" "$OBJ"/au/*.o "$OBJ/bkp.o" "$CORELIB" \
  -framework Accelerate -framework AudioToolbox -framework AudioUnit -framework CoreAudio \
  -framework CoreFoundation -framework AppKit -framework Foundation "@$OBJ/au/face.ldflags" \
  -Wl,-exported_symbols_list,"$HERE/au/exports.txt" || refuse "could not link the AU"
check_universal "$AU/Contents/MacOS/Beat Key"
sign_bundle "$AU"

# ---- VST3 ----
echo "== VST3: Beat Key.vst3"
PI="$HERE/vendor/vst3-pluginterfaces-3.8.1"
[ -d "$PI/pluginterfaces/base" ] || refuse "VST3 pluginterfaces not found at $PI"
for n in coreiids funknown; do
  unmapped clang++ -std=c++17 $ARCHS_FLAGS -O2 -g -fvisibility=hidden -w -I"$PI" -c "$PI/pluginterfaces/base/$n.cpp" -o "$OBJ/vst3/pi_$n.o"
done
with_inc clang++ -std=c++17 $CF "$DEFS" -isystem "$PI" -c vst3/beatkey_vst3.cpp -o "$OBJ/vst3/beatkey_vst3.o"
with_inc clang++ -std=c++17 -fobjc-arc -x objective-c++ $CF -isystem "$PI" -c vst3/beatkey_vst3_view.mm -o "$OBJ/vst3/beatkey_vst3_view.o"
V3="$OUT/Beat Key.vst3"
bundle_skeleton "$V3" vst3/Info.plist.in
sed -e "s/@VERSION@/$VERSION/g" vst3/moduleinfo.json.in > "$V3/Contents/Resources/moduleinfo.json"
python3 -I -c 'import json,sys; json.load(open(sys.argv[1]))' "$V3/Contents/Resources/moduleinfo.json" \
  || refuse "VST3 moduleinfo.json is not valid JSON"
clang++ -bundle $ARCHS_FLAGS -o "$V3/Contents/MacOS/Beat Key" "$OBJ"/vst3/*.o "$OBJ/bkp.o" "$CORELIB" \
  -framework Accelerate -framework CoreFoundation -framework AppKit -framework Foundation "@$OBJ/vst3/face.ldflags" \
  -Wl,-exported_symbols_list,"$HERE/vst3/exports.txt" || refuse "could not link the VST3"
check_universal "$V3/Contents/MacOS/Beat Key"
sign_bundle "$V3"

# ---- AAX ----
# The AAX SDK subset is vendored under its GPLv3 option (plugin/vendor/aax-sdk-2.9.0/VENDOR.txt).  AAXLibrary is
# compiled from its sources (the SDK ships no prebuilt library) into $OUT/aaxlib and reused while the sources,
# the flags and the compiler are unchanged.
echo "== AAX: Beat Key.aaxplugin"
AAXSDK="$HERE/vendor/aax-sdk-2.9.0"
[ -f "$AAXSDK/Interfaces/AAX.h" ] || refuse "AAX SDK subset not found at $AAXSDK"
LOBJ="$OUT/aaxlib"; AAXLIB="$LOBJ/libAAXLibrary.a"
set -- $ARCHS_FLAGS -std=c++17 -O2 -g -fvisibility=hidden -fPIC -w -DMAC_VERSION=1 \
  "-ffile-prefix-map=$ROOT=." "-ffile-prefix-map=$ROOT_P=." \
  -I"$AAXSDK/Interfaces" -I"$AAXSDK/Interfaces/ACF" -I"$AAXSDK/Libs/AAXLibrary/include"
STAMP="flags=$*|cc=$(clang++ --version | head -1)|src=$(cat "$AAXSDK"/Libs/AAXLibrary/source/* "$AAXSDK"/Interfaces/ACF/CACFClassFactory.cpp | shasum | cut -c1-40)"
if [ -f "$AAXLIB" ] && [ -f "$LOBJ/stamp" ] && [ "$(cat "$LOBJ/stamp")" = "$STAMP" ]; then
  echo "AAXLibrary: reused (same sources, flags, compiler)"
else
  rm -rf "$LOBJ"; mkdir -p "$LOBJ"
  for s in AAX_CACFUnknown AAX_CChunkDataParser AAX_CEffectDirectData AAX_CEffectGUI AAX_CEffectParameters \
           AAX_CHostProcessor AAX_CHostServices AAX_CMutex AAX_CommonConversions AAX_CPacketDispatcher AAX_CParameter \
           AAX_CParameterManager AAX_CString AAX_CTask AAX_CTaskAgent AAX_CUIDs AAX_IEffectDirectData AAX_IEffectGUI \
           AAX_IEffectParameters AAX_IHostProcessor AAX_ITaskAgent AAX_Init AAX_Properties AAX_SliderConversions \
           AAX_VAutomationDelegate AAX_VCollection AAX_VComponentDescriptor AAX_VController AAX_VDescriptionHost \
           AAX_VEffectDescriptor AAX_VFeatureInfo AAX_VHostProcessorDelegate AAX_VHostServices AAX_VHostTaskAgent \
           AAX_VPageTable AAX_VPrivateDataAccess AAX_VPropertyMap AAX_VTask AAX_VTransport AAX_VViewContainer; do
    f="$AAXSDK/Libs/AAXLibrary/source/$s.cpp"
    [ -f "$f" ] || refuse "AAX SDK subset is missing Libs/AAXLibrary/source/$s.cpp"
    clang++ "$@" -c "$f" -o "$LOBJ/$s.o" || refuse "could not compile AAXLibrary source $s.cpp"
  done
  clang++ "$@" -x objective-c++ -fno-objc-arc -c "$AAXSDK/Libs/AAXLibrary/source/AAX_CAutoreleasePool.OSX.mm" -o "$LOBJ/AAX_CAutoreleasePool.OSX.o" \
    || refuse "could not compile AAX_CAutoreleasePool.OSX.mm"
  clang++ "$@" -c "$AAXSDK/Interfaces/ACF/CACFClassFactory.cpp" -o "$LOBJ/CACFClassFactory.o" || refuse "could not compile CACFClassFactory.cpp"
  libtool -static -o "$AAXLIB" "$LOBJ"/*.o 2>"$LOBJ/libtool.err" || { cat "$LOBJ/libtool.err" >&2; refuse "libtool could not archive AAXLibrary"; }
  printf '%s' "$STAMP" > "$LOBJ/stamp"
  echo "AAXLibrary: built from the vendored sources"
fi
clang++ "$@" -c "$AAXSDK/Interfaces/AAX_Exports.cpp" -o "$OBJ/aax/sdk_AAX_Exports.o" \
  || refuse "could not compile Interfaces/AAX_Exports.cpp"
with_aax() { with_inc "$@" -isystem "$AAXSDK/Interfaces" -isystem "$AAXSDK/Interfaces/ACF" -DMAC_VERSION=1 -Wno-multichar; }
with_aax clang++ -std=c++17 $CF "$DEFS" -c aax/beatkey_aax.cpp -o "$OBJ/aax/beatkey_aax.o"
with_aax clang++ -std=c++17 $CF "$DEFS" "-DBKP_AAX_VERSION_INT=$AUVERSION" -c aax/beatkey_aax_describe.cpp -o "$OBJ/aax/beatkey_aax_describe.o"
with_aax clang++ -std=c++17 $CF "$DEFS" -c aax/beatkey_aax_audiosuite.cpp -o "$OBJ/aax/beatkey_aax_audiosuite.o"
with_aax clang++ -std=c++17 -fobjc-arc -x objective-c++ $CF -c aax/beatkey_aax_view.mm -o "$OBJ/aax/beatkey_aax_view.o"
AX="$OUT/Beat Key.aaxplugin"
bundle_skeleton "$AX" aax/Info.plist.in
printf 'TDMwPTul' > "$AX/Contents/PkgInfo"
clang++ -bundle $ARCHS_FLAGS -o "$AX/Contents/MacOS/Beat Key" "$OBJ"/aax/*.o "$OBJ/bkp.o" "$AAXLIB" "$CORELIB" \
  -framework Accelerate -framework CoreFoundation -framework AppKit -framework Foundation "@$OBJ/aax/face.ldflags" \
  -Wl,-exported_symbols_list,"$HERE/aax/exports.txt" || refuse "could not link the AAX"
check_universal "$AX/Contents/MacOS/Beat Key"
sign_bundle "$AX"
# PACE signing (A6): the step that authorises the binary for retail Pro Tools is private (plan §L6) and lives
# outside this repo.  No script = an unsigned AAX, said loudly, plus a marker the installer refuses on.
# One marker for every AAX bundle (Beat Key, Beat Key MIDI): any unsigned one sets it.
rm -f "$OUT/AAX-NOT-PACE-SIGNED"
AAX_SIGN=${BEATKEY_AAX_SIGN:-$HOME/.config/beat-key/aax-sign.sh}
pace_sign() {   # $1 = AAX bundle
  if [ -f "$AAX_SIGN" ]; then
    sh "$AAX_SIGN" "$1" </dev/null || refuse "AAX not signed: $AAX_SIGN failed on $(basename "$1") (its output is above)"
    out=$(codesign --verify --deep --strict --verbose=2 "$1" 2>&1) || { echo "$out" >&2; refuse "codesign --verify --deep --strict failed on $(basename "$1") after PACE signing"; }
    echo "AAX PACE-signed by $AAX_SIGN: $(basename "$1")"
  else
    : > "$OUT/AAX-NOT-PACE-SIGNED"
    echo "**** AAX not signed: no $AAX_SIGN.  Retail Pro Tools will NOT load $(basename "$1"); the installer refuses it. ****" >&2
  fi
}
pace_sign "$AX"

# Beat Key MIDI (plan step 15): the same shims with BKP_MIDI=1; sourced, it shares this script's helpers and objects
. "$HERE/build-midi.sh"

echo "== smoke (no host)"
sh "$HERE/smoke.sh" || refuse "smoke failed (see above)"
echo "plugin/build.sh: done, version $VERSION, output in $OUT"
