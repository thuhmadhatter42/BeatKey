#!/bin/bash
# app/pkg/test.sh: the installer's dry run (plan step 16). Builds the plug-in packages and the one installer
# from the REAL signed plug-in bundles in plugin/build.noindex (run `sh plugin/build.sh` first), UNSIGNED packages
# (PKG_SIGN_IDENTITY=-), in a scratch folder; installs nothing, notarizes nothing, opens no host.
# Checks: pkgbuild --analyze names each bundle; the component packages carry the right id, version and install
# location; the product expands and every bundle inside re-verifies; the AAX is refused while its marker exists,
# when missing, and when its seal is broken; BEATKEY_SKIP_AAX drops the AAX choice from both installers.
#   sh app/pkg/test.sh        exit 0 = all passed
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
S="$HERE/plugin-pkgs.sh"
OUTB="${BEATKEY_PLUGIN_BUILD:-$ROOT/plugin/build.noindex}"   # BEATKEY_PLUGIN_BUILD: a built plug-in folder elsewhere (a git worktree has none)
W="$(mktemp -d "${TMPDIR:-/var/tmp}/beatkey-pkgtest.XXXXXX")"
trap 'rm -rf "$W"' EXIT
FAILS=0; N=0
ok()   { N=$((N + 1)); echo "ok:   $*"; }
bad()  { N=$((N + 1)); FAILS=$((FAILS + 1)); echo "FAIL: $*"; }
check() { local what="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$what"; else bad "$what"; fi; }
refuses() { local what="$1" want="$2"; shift 2; local out; out="$("$@" 2>&1)"; local rc=$?
  if [ $rc -ne 0 ] && grep -qF "$want" <<<"$out"; then ok "$what (refused: $want)"; else bad "$what (rc $rc, wanted '$want'; got: $(head -c 300 <<<"$out"))"; fi; }

[ -d "$OUTB/Beat Key.component" ] && [ -d "$OUTB/Beat Key.vst3" ] || { echo "no plug-in bundles in $OUTB: run sh plugin/build.sh first"; exit 2; }
export PKG_SIGN_IDENTITY=-
VER="$(tr -d '[:space:]' < "$ROOT/VERSION")"
export BEATKEY_VERSION="$VER"

# a stand-in AAX: the signed VST3 under the AAX name (the seal does not depend on the folder's extension). The real
# AAX is the AAX step's; this only proves the packaging path.
ditto "$OUTB/Beat Key.vst3" "$W/aax/Beat Key.aaxplugin"
ditto "$OUTB/Beat Key MIDI.vst3" "$W/aax/Beat Key MIDI.aaxplugin"
export BEATKEY_AU="$OUTB/Beat Key.component" BEATKEY_VST3="$OUTB/Beat Key.vst3" BEATKEY_AU_MIDI="$OUTB/Beat Key MIDI.component" BEATKEY_VST3_MIDI="$OUTB/Beat Key MIDI.vst3"
export BEATKEY_AAX="$W/aax/Beat Key.aaxplugin" BEATKEY_AAX_MIDI="$W/aax/Beat Key MIDI.aaxplugin" BEATKEY_AAX_MARKER="$W/AAX-NOT-PACE-SIGNED" BEATKEY_AAX_VERIFY="$W/none.sh"

echo "== full build: AU + VST3 + AAX, and the same three of Beat Key MIDI"
OUT="$W/out"
"$S" build "$OUT" >"$W/build.log" 2>&1 && ok "build exits 0" || { bad "build exits 0"; cat "$W/build.log"; }
for f in AU VST3 AAX AU-MIDI VST3-MIDI AAX-MIDI; do check "Beat-Key-$f.pkg exists" test -f "$OUT/components/Beat-Key-$f.pkg"; done
for pair in "AU:au:/Library/Audio/Plug-Ins/Components:Beat Key.component" "VST3:vst3:/Library/Audio/Plug-Ins/VST3:Beat Key.vst3" \
            "AAX:aax:/Library/Application Support/Avid/Audio/Plug-Ins:Beat Key.aaxplugin" \
            "AU-MIDI:midi.au:/Library/Audio/Plug-Ins/Components:Beat Key MIDI.component" "VST3-MIDI:midi.vst3:/Library/Audio/Plug-Ins/VST3:Beat Key MIDI.vst3" \
            "AAX-MIDI:midi.aax:/Library/Application Support/Avid/Audio/Plug-Ins:Beat Key MIDI.aaxplugin"; do
  IFS=: read -r F sfx DEST BUNDLE <<<"$pair"
  P="$OUT/components/Beat-Key-$F.pkg"
  X="$W/x-$F"; pkgutil --expand "$P" "$X" >/dev/null 2>&1
  pi="$X/PackageInfo"
  check "$F package id com.jshriver.beatkey.plugin.$sfx.pkg" grep -q "identifier=\"com.jshriver.beatkey.plugin.$sfx.pkg\"" "$pi"
  check "$F package version $VER" grep -q "version=\"$VER\"" "$pi"
  check "$F installs to $DEST" grep -qF "install-location=\"$DEST\"" "$pi"
  check "$F is not relocatable" grep -q 'relocatable="false"' "$pi"
  check "$F has a postinstall" test -f "$X/Scripts/postinstall"
  grep -q '@[A-Z]*@' "$X/Scripts/postinstall" 2>/dev/null && bad "$F postinstall still has a placeholder" || ok "$F postinstall is filled in"
  grep -qF "BUNDLE=\"$BUNDLE\"" "$X/Scripts/postinstall" && ok "$F postinstall names $BUNDLE" || bad "$F postinstall names $BUNDLE"
  bash -n "$X/Scripts/postinstall" && ok "$F postinstall parses" || bad "$F postinstall parses"
  lsbom -s "$X/Bom" 2>/dev/null | grep -q "^\./$BUNDLE\$" && ok "$F payload is $BUNDLE" || bad "$F payload is $BUNDLE"
  owner="$(lsbom "$X/Bom" 2>/dev/null | awk -F'\t' -v b="./$BUNDLE" '$1==b {print $3}')"
  [ "$owner" = "0/0" ] && ok "$F payload owned root:wheel ($owner)" || bad "$F payload owner is '$owner', want 0/0"
done
# the six components wrapped as one product (verify is what build.sh runs on the real installer)
PAS=(); for c in "$OUT/components/"*.pkg; do PAS+=(--package "$c"); done
productbuild "${PAS[@]}" "$W/six.pkg" >/dev/null 2>&1 || bad "six components wrapped in a product"
check "verify: product pkg, every bundle re-verified" "$S" verify "$W/six.pkg"
"$S" verify "$W/six.pkg" 2>&1 | grep -c 'verified inside' | grep -qx 6 && ok "verify saw 6 bundles in the product" || bad "verify saw 6 bundles in the product"

echo "== the main installer's description"
"$S" distribution "$HERE/distribution.xml" "$W/dist.xml" "$VER" "$OUT" && ok "distribution filled" || bad "distribution filled"
check "distribution has the AAX choice" grep -q 'com.jshriver.beatkey.plugin.aax"' "$W/dist.xml"
for c in midi.au midi.vst3 midi.aax; do check "distribution has the Beat Key MIDI $c choice" grep -q "com.jshriver.beatkey.plugin.$c\"" "$W/dist.xml"; done
mkdir -p "$W/main-pkgs"; cp "$OUT/components/"*.pkg "$W/main-pkgs/"
# a stand-in for the app component (the real one is the app build's): the same id as app/build.sh uses
mkdir -p "$W/app-root/Beat Key.app/Contents"; printf 'x' > "$W/app-root/Beat Key.app/Contents/x"
pkgbuild --root "$W/app-root" --identifier com.jshriver.beatkey.pkg --version "$VER" --install-location /Applications "$W/main-pkgs/Beat-Key-component.pkg" >/dev/null 2>&1
check "productbuild builds the main installer from distribution.xml" productbuild --distribution "$W/dist.xml" --package-path "$W/main-pkgs" "$W/Beat-Key-test.pkg"
pkgutil --expand "$W/Beat-Key-test.pkg" "$W/main-x" >/dev/null 2>&1
check "main installer Distribution lists the AAX choice" grep -q 'plugin.aax' "$W/main-x/Distribution"
check "main installer carries all seven components" test "$(ls -d "$W/main-x/"*.pkg | wc -l | tr -d ' ')" = 7

echo "== which plug-ins start ticked (installer -showChoicesXML evaluates distribution.xml's JavaScript; installs nothing)"
# The installer's JS looks at /Applications and /Library. The distribution is copied with those paths pointed at a
# fixture tree, so each case is a Mac we make up: fresh (no app), an update with some plug-ins, an update with none.
selected() {  # $1 = pkg, $2 = choice id suffix -> 1 or 0 as Installer's own engine evaluates it
  installer -pkg "$1" -showChoicesXML -target / 2>/dev/null | python3 -I -c '
import plistlib, sys
want = "com.jshriver.beatkey." + sys.argv[1]
def find(items):
    for c in items:
        if c["choiceIdentifier"] == want: return c["choiceIsSelected"]
        r = find(c.get("childItems", []))
        if r is not None: return r
print(find(plistlib.loads(sys.stdin.buffer.read())))' "$2"
}
mac() {  # $1 = name, $2 = app folder name or "none", then the plug-in paths that exist on that Mac
  local n="$1" a="$2" p; shift 2
  mkdir -p "$W/mac-$n/apps" "$W/mac-$n/Library"
  [ "$a" = none ] || mkdir -p "$W/mac-$n/apps/$a"
  for p in "$@"; do mkdir -p "$W/mac-$n$p"; done
  sed -e "s#/Applications/#$W/mac-$n/apps/#g" -e "s#'/Library/#'$W/mac-$n/Library/#g" "$W/dist.xml" > "$W/dist-$n.xml"
  productbuild --distribution "$W/dist-$n.xml" --package-path "$W/main-pkgs" "$W/mac-$n.pkg" >/dev/null 2>&1 || bad "mac $n installer builds"
}
AU_P=/Library/Audio/Plug-Ins/Components/"Beat Key.component"; V3M_P=/Library/Audio/Plug-Ins/VST3/"Beat Key MIDI.vst3"
AAX_P=/Library/Application\ Support/Avid/Audio/Plug-Ins/"Beat Key.aaxplugin"
mac fresh none
mac update Beat\ Key.app "$AU_P" "$V3M_P"
mac nopi Beat\ Key.app
mac beatkey BeatKey.app "/Library/Application Support/Avid/Audio/Plug-Ins/Beat Key.aaxplugin"
for c in au vst3 aax midi.au midi.vst3 midi.aax; do
  [ "$(selected "$W/mac-fresh.pkg" "plugin.$c")" = 1 ] && ok "fresh install: $c ticked" || bad "fresh install: $c ticked"
done
for c in au midi.vst3; do [ "$(selected "$W/mac-update.pkg" "plugin.$c")" = 1 ] && ok "update, $c installed: ticked" || bad "update, $c installed: ticked"; done
for c in vst3 aax midi.au midi.aax; do [ "$(selected "$W/mac-update.pkg" "plugin.$c")" = 0 ] && ok "update, $c not installed: not forced on" || bad "update, $c not installed: not forced on"; done
for c in au vst3 aax midi.au midi.vst3 midi.aax; do [ "$(selected "$W/mac-nopi.pkg" "plugin.$c")" = 0 ] && ok "update, no plug-ins at all: $c not forced on" || bad "update, no plug-ins at all: $c not forced on"; done
[ "$(selected "$W/mac-beatkey.pkg" "plugin.aax")" = 1 ] && [ "$(selected "$W/mac-beatkey.pkg" "plugin.au")" = 0 ] \
  && ok "an old BeatKey.app counts as installed (aax ticked, au not)" || bad "an old BeatKey.app counts as installed"
[ "$(selected "$W/mac-update.pkg" "pkg")" = 1 ] && ok "the app itself is always installed" || bad "the app itself is always installed"

echo "== refusals"
: > "$W/AAX-NOT-PACE-SIGNED"
refuses "AAX marker present" "AAX not signed" "$S" build "$W/out2"
rm -f "$W/AAX-NOT-PACE-SIGNED"
refuses "AAX missing" "bundle not found" env BEATKEY_AAX="$W/nope/Beat Key.aaxplugin" "$S" build "$W/out3"
ditto "$OUTB/Beat Key.vst3" "$W/broken/Beat Key.aaxplugin"; printf 'tamper' >> "$W/broken/Beat Key.aaxplugin/Contents/Resources/deeptemp-k16-3.bkw"
refuses "AAX with a broken seal" "not signed or its seal is broken" env BEATKEY_AAX="$W/broken/Beat Key.aaxplugin" "$S" build "$W/out4"
printf 'exit 1\n' > "$W/verify-fail.sh"
refuses "AAX verify script says no" "AAX is not signed" env BEATKEY_AAX_VERIFY="$W/verify-fail.sh" "$S" build "$W/out5"
refuses "AAX MIDI missing" "bundle not found" env BEATKEY_AAX_MIDI="$W/nope/Beat Key MIDI.aaxplugin" "$S" build "$W/out8"
refuses "AU MIDI missing" "bundle not found" env BEATKEY_AU_MIDI="$W/nope/Beat Key MIDI.component" "$S" build "$W/out9"
ditto "$OUTB/Beat Key.component" "$W/unsigned/Beat Key.component"; codesign --remove-signature "$W/unsigned/Beat Key.component" 2>/dev/null
refuses "an unsigned AU" "not signed or its seal is broken" env BEATKEY_AU="$W/unsigned/Beat Key.component" "$S" build "$W/out6"
refuses "a version that is not N.N.N" "not major.minor.patch" env BEATKEY_VERSION=abc "$S" build "$W/out7"
# a plug-in left from another version (BEATKEY_PLUGINS_PREBUILT=1 packs whatever is there) must not ship as this one
refuses "plug-ins built at another version" "not this build's version 0.0.1" env BEATKEY_VERSION=0.0.1 "$S" build "$W/out10"
mkdir -p "$W/failbin"; printf '#!/bin/sh
[ "$1" = --analyze ] && exec /usr/bin/pkgbuild "$@"
echo "pkgbuild: disk full" >&2; exit 1
' > "$W/failbin/pkgbuild"; chmod 755 "$W/failbin/pkgbuild"
refuses "a pkgbuild failure says REFUSED (and is logged)" "REFUSED: pkgbuild failed" env PATH="$W/failbin:$PATH" BEATKEY_PKG_LOG="$W/fail.log" "$S" build "$W/out11"
grep -q 'REFUSED: pkgbuild failed' "$W/fail.log" 2>/dev/null && ok "the pkgbuild refusal is in BEATKEY_PKG_LOG" || bad "the pkgbuild refusal is in BEATKEY_PKG_LOG"

echo "== without AAX"
BEATKEY_SKIP_AAX=1 "$S" build "$W/noaax" >"$W/noaax.log" 2>&1 && ok "BEATKEY_SKIP_AAX=1 builds" || { bad "BEATKEY_SKIP_AAX=1 builds"; cat "$W/noaax.log"; }
grep -q 'NO AAX' "$W/noaax.log" && ok "it says so loudly" || bad "it says so loudly"
check "no AAX component" test ! -f "$W/noaax/components/Beat-Key-AAX.pkg"
check "no AAX MIDI component" test ! -f "$W/noaax/components/Beat-Key-AAX-MIDI.pkg"
check "the MIDI AU and VST3 still packed" test -f "$W/noaax/components/Beat-Key-AU-MIDI.pkg" -a -f "$W/noaax/components/Beat-Key-VST3-MIDI.pkg"
"$S" distribution "$HERE/distribution.xml" "$W/dist-noaax.xml" "$VER" "$W/noaax" && ok "main distribution without AAX is valid XML" || bad "main distribution without AAX"
check "main distribution has no AAX choice left" test "$(grep -c 'plugin.aax' "$W/dist-noaax.xml")" = 0
check "main distribution has no AAX MIDI choice left" test "$(grep -c 'midi.aax' "$W/dist-noaax.xml")" = 0
PAS=(); for c in "$W/noaax/components/"*.pkg; do PAS+=(--package "$c"); done
productbuild "${PAS[@]}" "$W/four.pkg" >/dev/null 2>&1
check "verify: the AAX-less components" "$S" verify "$W/four.pkg"

echo
if [ "$FAILS" -eq 0 ]; then echo "app/pkg/test.sh: $N checks, 0 failed"; exit 0; else echo "app/pkg/test.sh: $N checks, $FAILS FAILED"; exit 1; fi
