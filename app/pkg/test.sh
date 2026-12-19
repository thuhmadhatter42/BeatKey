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
selected() {
  HOME="${3:-${1%.pkg}-home}" installer -pkg "$1" -showChoicesXML -target / 2>/dev/null | python3 -I -c '
import plistlib, sys
want = "com.jshriver.beatkey." + sys.argv[1]
def find(items):
    for c in items:
        if c["choiceIdentifier"] == want: return c["choiceIsSelected"]
        r = find(c.get("childItems", []))
        if r is not None: return r
print(find(plistlib.loads(sys.stdin.buffer.read())))' "$2"
}
mac() {
  local n="$1" a="$2" p; shift 2
  mkdir -p "$W/mac-$n/apps" "$W/mac-$n/Library" "$W/mac-$n-home"
  [ "$a" = none ] || mkdir -p "$W/mac-$n/apps/$a"
  for p in "$@"; do
    case "$p" in "~"*) mkdir -p "$W/mac-$n-home${p#\~}" ;; *) mkdir -p "$W/mac-$n$p" ;; esac
  done
  sed -e '/<installation-check script="beatKeyClosedCheck()"\/>/d' \
      -e "s#/Applications/#$W/mac-$n/apps/#g" \
      -e "s#^var SYSTEM_LIBRARY = '/Library/'#var SYSTEM_LIBRARY = '$W/mac-$n/Library/'#" \
      -e "s#^var USERS = '/Users/'#var USERS = '$W/mac-$n/Users/'#" \
      -e "s#^var LOGINWINDOW = '[^']*'#var LOGINWINDOW = '$W/mac-$n/loginwindow.plist'#" "$W/dist.xml" > "$W/dist-$n.xml"
  ! grep -q '<installation-check' "$W/dist-$n.xml" || bad "mac $n: the running-Beat-Key check is out of the fixture (it fails whenever this Mac has Beat Key open)"
  for v in SYSTEM_LIBRARY USERS LOGINWINDOW; do grep -q "^var $v = '$W/mac-$n/" "$W/dist-$n.xml" || bad "mac $n: $v points at the fixture, not the real Mac"; done
  productbuild --distribution "$W/dist-$n.xml" --package-path "$W/main-pkgs" "$W/mac-$n.pkg" >/dev/null 2>&1 || bad "mac $n installer builds"
}
AU_P=/Library/Audio/Plug-Ins/Components/"Beat Key.component"; V3M_P=/Library/Audio/Plug-Ins/VST3/"Beat Key MIDI.vst3"
mac fresh none
mac update Beat\ Key.app "$AU_P" "$V3M_P"
mac nopi Beat\ Key.app
mac beatkey BeatKey.app "/Library/Application Support/Avid/Audio/Plug-Ins/Beat Key.aaxplugin"
mac peruser Beat\ Key.app "~/Library/Audio/Plug-Ins/Components/Beat Key.component" "~/Library/Audio/Plug-Ins/VST3/Beat Key.vst3" "~/Library/Audio/Plug-Ins/Components/Beat Key MIDI.component"
mac peruserlw Beat\ Key.app "/Users/fx/Library/Audio/Plug-Ins/VST3/Beat Key.vst3" "/Users/other/Library/Application Support/Avid/Audio/Plug-Ins/Beat Key.aaxplugin"
plutil -create xml1 "$W/mac-peruserlw/loginwindow.plist" && plutil -insert lastUserName -string fx "$W/mac-peruserlw/loginwindow.plist"
mac perusermix Beat\ Key.app "/Library/Audio/Plug-Ins/VST3/Beat Key.vst3" "~/Library/Audio/Plug-Ins/Components/Beat Key.component"
mac perusernone Beat\ Key.app "~/Library/Preferences" "~/Library/Audio/Plug-Ins/Components/Some Other.component"
mac peruserfresh none "~/Library/Audio/Plug-Ins/VST3/Beat Key.vst3"
for c in au vst3 aax midi.au midi.vst3 midi.aax; do
  [ "$(selected "$W/mac-fresh.pkg" "plugin.$c")" = 1 ] && ok "fresh install: $c ticked" || bad "fresh install: $c ticked"
done
for c in au midi.vst3; do [ "$(selected "$W/mac-update.pkg" "plugin.$c")" = 1 ] && ok "update, $c installed: ticked" || bad "update, $c installed: ticked"; done
for c in vst3 aax midi.au midi.aax; do [ "$(selected "$W/mac-update.pkg" "plugin.$c")" = 0 ] && ok "update, $c not installed: not forced on" || bad "update, $c not installed: not forced on"; done
for c in au vst3 aax midi.au midi.vst3 midi.aax; do [ "$(selected "$W/mac-nopi.pkg" "plugin.$c")" = 0 ] && ok "update, no plug-ins at all: $c not forced on" || bad "update, no plug-ins at all: $c not forced on"; done
[ "$(selected "$W/mac-beatkey.pkg" "plugin.aax")" = 1 ] && [ "$(selected "$W/mac-beatkey.pkg" "plugin.au")" = 0 ] \
  && ok "an old BeatKey.app counts as installed (aax ticked, au not)" || bad "an old BeatKey.app counts as installed"
[ "$(selected "$W/mac-update.pkg" "pkg")" = 1 ] && ok "the app itself is always installed" || bad "the app itself is always installed"
for c in au vst3 midi.au; do [ "$(selected "$W/mac-peruser.pkg" "plugin.$c")" = 1 ] && ok "update, per-user copy only (HOME): $c ticked" || bad "update, per-user copy only (HOME): $c ticked"; done
for c in aax midi.vst3 midi.aax; do [ "$(selected "$W/mac-peruser.pkg" "plugin.$c")" = 0 ] && ok "update, per-user copies only (HOME): $c with no copy anywhere stays unticked" || bad "update, per-user copies only (HOME): $c with no copy anywhere stays unticked"; done
[ "$(selected "$W/mac-peruserlw.pkg" "plugin.vst3" /var/root)" = 1 ] && ok "update, HOME is root's: the last login user's per-user vst3 ticks" || bad "update, HOME is root's: the last login user's per-user vst3 ticks"
[ "$(selected "$W/mac-peruserlw.pkg" "plugin.aax" /var/root)" = 0 ] && ok "update: a copy under a user who is not the last login user is not counted" || bad "update: a copy under a user who is not the last login user is not counted"
[ "$(selected "$W/mac-peruserlw.pkg" "plugin.au" /var/root)" = 0 ] && ok "update, HOME is root's: au with no copy stays unticked" || bad "update, HOME is root's: au with no copy stays unticked"
[ "$(selected "$W/mac-perusermix.pkg" "plugin.vst3")" = 1 ] && [ "$(selected "$W/mac-perusermix.pkg" "plugin.au")" = 1 ] && [ "$(selected "$W/mac-perusermix.pkg" "plugin.midi.au")" = 0 ] \
  && ok "update, vst3 in /Library and au per-user: both tick, midi.au does not" || bad "update, vst3 in /Library and au per-user"
for c in au vst3 aax midi.au midi.vst3 midi.aax; do [ "$(selected "$W/mac-perusernone.pkg" "plugin.$c")" = 0 ] && ok "update, only other files in ~/Library: $c not forced on" || bad "update, only other files in ~/Library: $c not forced on"; done
for c in au vst3 aax midi.au midi.vst3 midi.aax; do [ "$(selected "$W/mac-peruserfresh.pkg" "plugin.$c")" = 1 ] && ok "fresh install with a per-user copy: $c ticked" || bad "fresh install with a per-user copy: $c ticked"; done

echo "== per-user copies are moved to the Trash by the plug-in postinstall"
say() { LOGGED="${LOGGED:-}$*"$'\n'; }
. "$HERE/plugin-peruser.sh"
fxhome() {
  local h="$W/ph-$1"; rm -rf "$h"; mkdir -p "$h/Library/Audio/Plug-Ins/Components" "$h/Library/Audio/Plug-Ins/VST3" "$h/Library/Preferences"
  ditto "$OUTB/Beat Key.component" "$h/Library/Audio/Plug-Ins/Components/Beat Key.component"
  /usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier com.jshriver.orion.plugin.au' "$h/Library/Audio/Plug-Ins/Components/Beat Key.component/Contents/Info.plist"
  ditto "$OUTB/Beat Key.vst3" "$h/Library/Audio/Plug-Ins/VST3/Beat Key.vst3"
  ditto "$OUTB/Beat Key MIDI.vst3" "$h/Library/Audio/Plug-Ins/VST3/Some Other.vst3"
  printf 'keep' > "$h/Library/Preferences/keep.plist"
  echo "$h"
}
ME="$(id -un)"
H1="$(fxhome one)"; LOGGED=""
trash_peruser_copies "$ME" "$H1" /Library/Audio/Plug-Ins/Components "Beat Key.component"
[ ! -e "$H1/Library/Audio/Plug-Ins/Components/Beat Key.component" ] && [ -d "$H1/.Trash/Beat Key.component" ] && ok "per-user AU (old id) moved into ~/.Trash" || bad "per-user AU (old id) moved into ~/.Trash"
grep -q "id com.jshriver.orion.plugin.au" <<<"$LOGGED" && grep -q "moved to the Trash as $H1/.Trash/Beat Key.component" <<<"$LOGGED" && ok "the move is logged with the old id and the Trash name" || bad "the move is logged (got: $LOGGED)"
[ -d "$H1/Library/Audio/Plug-Ins/VST3/Beat Key.vst3" ] && [ -d "$H1/Library/Audio/Plug-Ins/VST3/Some Other.vst3" ] && [ -f "$H1/Library/Preferences/keep.plist" ] && ok "other formats and files in ~/Library are untouched" || bad "other formats and files in ~/Library are untouched"
trash_peruser_copies "$ME" "$H1" /Library/Audio/Plug-Ins/VST3 "Beat Key.vst3"
[ ! -e "$H1/Library/Audio/Plug-Ins/VST3/Beat Key.vst3" ] && [ -d "$H1/.Trash/Beat Key.vst3" ] && [ -d "$H1/Library/Audio/Plug-Ins/VST3/Some Other.vst3" ] && ok "per-user VST3 moved, a neighbour in the same folder stays" || bad "per-user VST3 moved, a neighbour in the same folder stays"
LOGGED=""; trash_peruser_copies "$ME" "$H1" /Library/Audio/Plug-Ins/VST3 "Beat Key.vst3"
grep -q "no per-user copy at" <<<"$LOGGED" && ! grep -q 'ERROR' <<<"$LOGGED" && ok "no per-user copy: logged, no error" || bad "no per-user copy: logged, no error (got: $LOGGED)"
ditto "$OUTB/Beat Key.vst3" "$H1/Library/Audio/Plug-Ins/VST3/Beat Key.vst3"; LOGGED=""
trash_peruser_copies "$ME" "$H1" /Library/Audio/Plug-Ins/VST3 "Beat Key.vst3"
[ -d "$H1/.Trash/Beat Key 2.vst3" ] && [ -d "$H1/.Trash/Beat Key.vst3" ] && ok "a name already in the Trash gets a number, nothing is overwritten" || bad "a name already in the Trash gets a number"
H2="$(fxhome two)"; mv "$H2/Library/Audio/Plug-Ins/Components" "$W/elsewhere-components"; ln -s "$W/elsewhere-components" "$H2/Library/Audio/Plug-Ins/Components"; LOGGED=""
trash_peruser_copies "$ME" "$H2" /Library/Audio/Plug-Ins/Components "Beat Key.component"
[ -d "$W/elsewhere-components/Beat Key.component" ] && grep -q "ERROR install: .*symbolic link" <<<"$LOGGED" && ok "a symbolic link on the way is refused with ERROR install:, nothing moved" || bad "a symbolic link on the way is refused (got: $LOGGED)"
H3="$(fxhome three)"; ln -s "$W/elsewhere-components" "$H3/.Trash"; LOGGED=""
trash_peruser_copies "$ME" "$H3" /Library/Audio/Plug-Ins/VST3 "Beat Key.vst3"
[ -d "$H3/Library/Audio/Plug-Ins/VST3/Beat Key.vst3" ] && grep -q "ERROR install: $H3/.Trash: .*symbolic link" <<<"$LOGGED" && grep -q "ERROR install: $H3/Library/Audio/Plug-Ins/VST3/Beat Key.vst3: left in place" <<<"$LOGGED" && ok "a Trash that is a symbolic link is refused, the copy stays, both logged" || bad "a Trash that is a symbolic link is refused (got: $LOGGED)"
LOGGED=""; trash_peruser_copies "$ME" "$W/no-such-home" /Library/Audio/Plug-Ins/VST3 "Beat Key.vst3"
grep -q "ERROR install: $W/no-such-home:" <<<"$LOGGED" && ok "a home that is not a folder: ERROR install:" || bad "a home that is not a folder (got: $LOGGED)"
LOGGED=""; trash_peruser_copies "nobody-such-user" "$H3" /Library/Audio/Plug-Ins/VST3 "Beat Key.vst3"
grep -q "ERROR install: $H3: .*not owned by nobody-such-user" <<<"$LOGGED" && ok "a home owned by someone else is refused" || bad "a home owned by someone else is refused (got: $LOGGED)"
LOGGED=""; trash_peruser_copies "$ME" "$H3" /Applications "Beat Key.app"
grep -q "ERROR install: /Applications:" <<<"$LOGGED" && ok "a destination outside /Library is refused" || bad "a destination outside /Library is refused"
! grep -nE '(^|[^a-zA-Z_.-])rm( |$)' "$HERE/plugin-peruser.sh" "$HERE/plugin-postinstall" >/dev/null && ok "the per-user code never calls rm" || bad "the per-user code never calls rm"
unset -f say

echo "== the real postinstall, run on fixtures (console user, home and the installed bundle stand in; the script text is otherwise the package's)"
for pair in "AU:au:Components:Beat Key.component" "VST3:vst3:VST3:Beat Key.vst3" "AAX:aax:AAX:Beat Key.aaxplugin"; do
  IFS=: read -r F sfx FOLDER BUNDLE <<<"$pair"
  X="$W/x-$F"
  grep -q 'trash_peruser_copies "$CU" "$H" "$DEST" "$BUNDLE"' "$X/Scripts/postinstall" && ok "$F postinstall calls trash_peruser_copies" || bad "$F postinstall calls trash_peruser_copies"
  test -r "$X/Scripts/plugin-peruser.sh" && ok "$F package carries plugin-peruser.sh beside the postinstall" || bad "$F package carries plugin-peruser.sh"
done
runpost() {
  local F="$1" home="$2" bundle="$3" tag="$4" stagedir="$W/run-$4"
  rm -rf "$stagedir"; mkdir -p "$stagedir"; cp "$W/x-$F/Scripts/"* "$stagedir/"
  sed -e "s#^PATH_ON_DISK=.*#PATH_ON_DISK=\"$bundle\"#" \
      -e 's#CU="$(/usr/bin/stat -f%Su /dev/console 2>/dev/null)"#CU="$(/usr/bin/id -un)"#' \
      -e "s#^\\[ -n \"\$CU\" \\] && H=.*#H=\"$home\"#" \
      -e 's#/usr/bin/sudo -u "$CU" /bin/sh#/bin/sh#' "$stagedir/postinstall" > "$stagedir/postinstall.fx"
  mv "$stagedir/postinstall.fx" "$stagedir/postinstall"; chmod 755 "$stagedir/postinstall"
  grep -q "^PATH_ON_DISK=\"$bundle\"" "$stagedir/postinstall" && grep -q "^H=\"$home\"" "$stagedir/postinstall" && grep -q 'CU="$(/usr/bin/id -un)"' "$stagedir/postinstall" || bad "fixture postinstall rewrites applied ($tag)"
  "$stagedir/postinstall" "$W/x.pkg" / / "$stagedir" > "$W/run-$tag.out" 2>&1
}
mkdir -p "$W/sys/Components" "$W/sys/VST3"
ditto "$OUTB/Beat Key.component" "$W/sys/Components/Beat Key.component"; ditto "$OUTB/Beat Key.vst3" "$W/sys/VST3/Beat Key.vst3"
H4="$(fxhome four)"
runpost AU "$H4" "$W/sys/Components/Beat Key.component" au4
[ ! -e "$H4/Library/Audio/Plug-Ins/Components/Beat Key.component" ] && [ -d "$H4/.Trash/Beat Key.component" ] && grep -q 'moved to the Trash' "$W/run-au4.out" && ok "AU postinstall: the per-user copy goes to the Trash (stdout)" || bad "AU postinstall: the per-user copy goes to the Trash ($(cat "$W/run-au4.out"))"
grep -q 'moved to the Trash' "$H4/Library/Logs/Beat Key/install.log" 2>/dev/null && ok "AU postinstall: the move is in ~/Library/Logs/Beat Key/install.log" || bad "AU postinstall: the move is in the user's install.log"
[ -d "$H4/Library/Audio/Plug-Ins/VST3/Beat Key.vst3" ] && ok "AU postinstall leaves the per-user VST3 alone (that is the VST3 package's)" || bad "AU postinstall leaves the per-user VST3 alone"
runpost VST3 "$H4" "$W/sys/VST3/Beat Key.vst3" vst4
[ ! -e "$H4/Library/Audio/Plug-Ins/VST3/Beat Key.vst3" ] && [ -d "$H4/.Trash/Beat Key.vst3" ] && ok "VST3 postinstall: the per-user copy goes to the Trash" || bad "VST3 postinstall: the per-user copy goes to the Trash ($(cat "$W/run-vst4.out"))"
H5="$(fxhome five)"; ditto "$OUTB/Beat Key.component" "$W/sys/broken.component"; printf 'tamper' >> "$W/sys/broken.component/Contents/Resources/deeptemp-k16-3.bkw"
runpost AU "$H5" "$W/sys/broken.component" au5
[ -d "$H5/Library/Audio/Plug-Ins/Components/Beat Key.component" ] && grep -q 'ERROR install: .*does not verify' "$W/run-au5.out" && ok "a new bundle whose seal is broken: the per-user copy is kept, ERROR install: logged" || bad "a broken new bundle keeps the per-user copy ($(cat "$W/run-au5.out"))"
H6="$(fxhome six)"; rm -rf "$H6/Library/Audio/Plug-Ins/Components/Beat Key.component"
runpost AU "$H6" "$W/sys/Components/Beat Key.component" au6
grep -q 'no per-user copy at' "$W/run-au6.out" && ok "AU postinstall with no per-user copy: says so" || bad "AU postinstall with no per-user copy"
H7="$(fxhome seven)"; cp "$W/x-AU/Scripts/postinstall" "$W/run-nolib-postinstall"
mkdir -p "$W/run-nolib"; cp "$W/x-AU/Scripts/postinstall" "$W/run-nolib/postinstall"
sed -e "s#^PATH_ON_DISK=.*#PATH_ON_DISK=\"$W/sys/Components/Beat Key.component\"#" -e 's#CU="$(/usr/bin/stat -f%Su /dev/console 2>/dev/null)"#CU="$(/usr/bin/id -un)"#' -e "s#^\\[ -n \"\$CU\" \\] && H=.*#H=\"$H7\"#" -e 's#/usr/bin/sudo -u "$CU" /bin/sh#/bin/sh#' "$W/run-nolib-postinstall" > "$W/run-nolib/postinstall"; chmod 755 "$W/run-nolib/postinstall"
"$W/run-nolib/postinstall" x / / > "$W/run-nolib.out" 2>&1
[ -d "$H7/Library/Audio/Plug-Ins/Components/Beat Key.component" ] && grep -q 'ERROR install: .*plugin-peruser.sh is missing' "$W/run-nolib.out" && ok "the helper missing from the scripts: ERROR install:, nothing moved, install not failed" || bad "the helper missing from the scripts ($(cat "$W/run-nolib.out"))"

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
