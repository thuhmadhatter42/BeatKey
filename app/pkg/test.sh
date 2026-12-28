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
VER="${BEATKEY_PKG_TEST_VERSION:-$(tr -d '[:space:]' < "$ROOT/VERSION")}"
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
OLDN="Or""ion"; OLDID="com.jshriver.orion"
mac oldself "$OLDN.app"; mac browser "$OLDN.app"
for n in "oldself $OLDID" "browser com.example.browser"; do
  I="$W/mac-${n%% *}/apps/$OLDN.app/Contents"; mkdir -p "$I"
  plutil -create xml1 "$I/Info.plist" && plutil -insert CFBundleIdentifier -string "${n#* }" "$I/Info.plist"
done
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
[ "$(selected "$W/mac-oldself.pkg" "plugin.au")" = 0 ] && ok "our own old app counts as installed" || bad "our own old app counts as installed"
[ "$(selected "$W/mac-browser.pkg" "plugin.au")" = 1 ] && ok "another app under the old name is not an installed Beat Key" || bad "another app under the old name is not an installed Beat Key"
closed() {
  python3 -I - "$HERE/distribution.xml" "$1" "$2" <<'PY'
import json, re, subprocess, sys
js = re.search(r"<script><!\[CDATA\[(.*?)\]\]></script>", open(sys.argv[1]).read(), re.S).group(1)
path, ident = sys.argv[2], sys.argv[3]
stub = """var my={result:{}};var system={log:function(){},applications:{fromIdentifier:function(){return []},all:function(){return [{BundlePath:%s}]}},
files:{plistAtPath:function(p){return p==%s?{CFBundleIdentifier:%s}:null},fileExistsAtPath:function(){return false}},env:{}};
""" % (json.dumps(path), json.dumps(path + "/Contents/Info.plist"), json.dumps(ident))
out = subprocess.run(["osascript", "-l", "JavaScript", "-e", stub + js + "\nString(beatKeyClosedCheck())"], capture_output=True, text=True)
print(out.stdout.strip() or out.stderr.strip())
PY
}
[ "$(closed "/Applications/$OLDN.app" com.example.browser)" = true ] && ok "another app under the old name may stay open" || bad "another app under the old name may stay open"
[ "$(closed "/Applications/$OLDN.app" "$OLDID")" = false ] && ok "our own old app must be closed first" || bad "our own old app must be closed first"
[ "$(closed "/Applications/Beat Key.app" com.jshriver.beatkey)" = false ] && ok "Beat Key must be closed first" || bad "Beat Key must be closed first"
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

echo "== the install user: one rule for both postinstalls (SUDO_USER, else console user, else last login window user; home from the directory service)"
for fn in iu_console_user iu_last_user iu_home_of iu_valid resolve_install_user; do
  [ "$(grep -c "^$fn()" "$HERE/installer-user.sh")" = 1 ] && ok "installer-user.sh defines $fn once" || bad "installer-user.sh defines $fn once"
done
bash -n "$HERE/installer-user.sh" && ok "installer-user.sh parses" || bad "installer-user.sh parses"
ME_HOME="$( (. "$HERE/installer-user.sh"; iu_home_of "$ME") )"
[ -d "$ME_HOME" ] && [ "$(stat -f%Su "$ME_HOME")" = "$ME" ] && ok "the directory service gives $ME a real home ($ME_HOME)" || bad "the directory service gives $ME a real home (got '$ME_HOME')"
[ -z "$( (. "$HERE/installer-user.sh"; iu_home_of nobody-such-user) )" ] && ok "an unknown user has no home" || bad "an unknown user has no home"
for pair in "root:1" "loginwindow:1" ":1" "a/b:1" "$ME:0"; do
  ( . "$HERE/installer-user.sh"; iu_valid "${pair%:*}"; [ $? = "${pair##*:}" ] ) && ok "iu_valid '${pair%:*}' -> ${pair##*:}" || bad "iu_valid '${pair%:*}' -> ${pair##*:}"
done

echo "== the real postinstalls, run on fixtures (the three probes of installer-user.sh and the paths stand in; the rule and the script text are the package's)"
for pair in "AU:au:Components:Beat Key.component" "VST3:vst3:VST3:Beat Key.vst3" "AAX:aax:AAX:Beat Key.aaxplugin"; do
  IFS=: read -r F sfx FOLDER BUNDLE <<<"$pair"
  X="$W/x-$F"
  grep -q 'trash_peruser_copies "$IU" "$IH" "$DEST" "$BUNDLE"' "$X/Scripts/postinstall" && ok "$F postinstall calls trash_peruser_copies" || bad "$F postinstall calls trash_peruser_copies"
  test -r "$X/Scripts/plugin-peruser.sh" && ok "$F package carries plugin-peruser.sh beside the postinstall" || bad "$F package carries plugin-peruser.sh"
  cmp -s "$X/Scripts/installer-user.sh" "$HERE/installer-user.sh" && ok "$F package carries installer-user.sh beside the postinstall" || bad "$F package carries installer-user.sh"
done
grep -q 'cp "$APP/pkg/installer-user.sh" "$PK/scripts/installer-user.sh"' "$HERE/../build.sh" && ok "build.sh puts installer-user.sh in the app package's scripts" || bad "build.sh puts installer-user.sh in the app package's scripts"
FXOVER='iu_console_user() { printf "%s" "$FX_CONSOLE"; }
iu_last_user() { printf "%s" "$FX_LAST"; }
iu_home_of() { /usr/bin/awk -v u="$1" '"'"'$1 == u { print $2 }'"'"' "$FX_HOMES"; }'
RP_SUDO=""; RP_CONSOLE=""; RP_LAST=""; RP_SKIP=""
stage_fx() {
  local d="$1"; shift
  rm -rf "$d"; mkdir -p "$d"
  for f in "$@"; do [ "$f" = "$RP_SKIP" ] || cp "$f" "$d/"; done
  [ -f "$d/installer-user.sh" ] && printf '%s\n' "$FXOVER" >> "$d/installer-user.sh"
  chmod 755 "$d/postinstall"
}
runfx() {
  local d="$1" tag="$2"; shift 2
  env -u SUDO_USER ${RP_SUDO:+SUDO_USER=$RP_SUDO} FX_CONSOLE="$RP_CONSOLE" FX_LAST="$RP_LAST" FX_HOMES="$W/homes-$tag" "$d/postinstall" "$@" > "$W/run-$tag.out" 2>&1
}
runpost() {
  local F="$1" bundle="$2" tag="$3" stagedir="$W/run-$3"
  printf '%s\n' "${RP_MAP:-}" > "$W/homes-$tag"
  RP_SKIP="${RP_SKIP:-}"; stage_fx "$stagedir" "$W/x-$F/Scripts/"*
  sed -e "s#^PATH_ON_DISK=.*#PATH_ON_DISK=\"$bundle\"#" -e 's#/usr/bin/sudo -u "$IU" /bin/sh#/bin/sh#' "$stagedir/postinstall" > "$stagedir/postinstall.fx"
  mv "$stagedir/postinstall.fx" "$stagedir/postinstall"; chmod 755 "$stagedir/postinstall"
  grep -q "^PATH_ON_DISK=\"$bundle\"" "$stagedir/postinstall" && grep -q '^  /bin/sh -c' "$stagedir/postinstall" || bad "fixture postinstall rewrites applied ($tag)"
  runfx "$stagedir" "$tag" "$W/x.pkg" / /
}
mkdir -p "$W/sys/Components" "$W/sys/VST3"
ditto "$OUTB/Beat Key.component" "$W/sys/Components/Beat Key.component"; ditto "$OUTB/Beat Key.vst3" "$W/sys/VST3/Beat Key.vst3"
SYS_AU="$W/sys/Components/Beat Key.component"
H4="$(fxhome four)"
RP_MAP="$ME $H4"; RP_CONSOLE="$ME"; runpost AU "$SYS_AU" au4
[ ! -e "$H4/Library/Audio/Plug-Ins/Components/Beat Key.component" ] && [ -d "$H4/.Trash/Beat Key.component" ] && grep -q 'moved to the Trash' "$W/run-au4.out" && ok "AU postinstall: the per-user copy goes to the Trash (stdout)" || bad "AU postinstall: the per-user copy goes to the Trash ($(cat "$W/run-au4.out"))"
grep -q 'moved to the Trash' "$H4/Library/Logs/Beat Key/install.log" 2>/dev/null && ok "AU postinstall: the move is in ~/Library/Logs/Beat Key/install.log" || bad "AU postinstall: the move is in the user's install.log"
[ -d "$H4/Library/Audio/Plug-Ins/VST3/Beat Key.vst3" ] && ok "AU postinstall leaves the per-user VST3 alone (that is the VST3 package's)" || bad "AU postinstall leaves the per-user VST3 alone"
RP_MAP="$ME $H4"; RP_CONSOLE="$ME"; runpost VST3 "$W/sys/VST3/Beat Key.vst3" vst4
[ ! -e "$H4/Library/Audio/Plug-Ins/VST3/Beat Key.vst3" ] && [ -d "$H4/.Trash/Beat Key.vst3" ] && ok "VST3 postinstall: the per-user copy goes to the Trash" || bad "VST3 postinstall: the per-user copy goes to the Trash ($(cat "$W/run-vst4.out"))"
H5="$(fxhome five)"; ditto "$OUTB/Beat Key.component" "$W/sys/broken.component"; printf 'tamper' >> "$W/sys/broken.component/Contents/Resources/deeptemp-k16-3.bkw"
RP_MAP="$ME $H5"; RP_CONSOLE="$ME"; runpost AU "$W/sys/broken.component" au5
[ -d "$H5/Library/Audio/Plug-Ins/Components/Beat Key.component" ] && grep -q 'ERROR install: .*does not verify' "$W/run-au5.out" && ok "a new bundle whose seal is broken: the per-user copy is kept, ERROR install: logged" || bad "a broken new bundle keeps the per-user copy ($(cat "$W/run-au5.out"))"
H6="$(fxhome six)"; rm -rf "$H6/Library/Audio/Plug-Ins/Components/Beat Key.component"
RP_MAP="$ME $H6"; RP_CONSOLE="$ME"; runpost AU "$SYS_AU" au6
grep -q 'no per-user copy at' "$W/run-au6.out" && ok "AU postinstall with no per-user copy: says so" || bad "AU postinstall with no per-user copy"
copy_gone() { [ ! -e "$1/Library/Audio/Plug-Ins/Components/Beat Key.component" ] && [ -d "$1/.Trash/Beat Key.component" ]; }
copy_kept() { [ -d "$1/Library/Audio/Plug-Ins/Components/Beat Key.component" ] && [ ! -e "$1/.Trash/Beat Key.component" ]; }

H8="$(fxhome eight)"; RP_MAP="$ME $H8"; RP_SUDO="$ME"; RP_CONSOLE="root"; RP_LAST=""
runpost AU "$SYS_AU" sudo8
copy_gone "$H8" && grep -q "install user '$ME' (SUDO_USER)" "$W/run-sudo8.out" && ok "console user root + SUDO_USER: the per-user cleanup runs for SUDO_USER" || bad "console root + SUDO_USER ($(cat "$W/run-sudo8.out"))"
grep -q 'moved to the Trash' "$H8/Library/Logs/Beat Key/install.log" 2>/dev/null && ok "console user root + SUDO_USER: the user's install.log has the move" || bad "console root + SUDO_USER: the user's install.log"
H9="$(fxhome nine)"; RP_MAP="$ME $H9"; RP_SUDO=""; RP_CONSOLE="root"; RP_LAST="$ME"
runpost AU "$SYS_AU" lw9
copy_gone "$H9" && grep -q "install user '$ME' (last login window user)" "$W/run-lw9.out" && ok "console user root, no SUDO_USER: the cleanup runs for the last login window user" || bad "console root, no SUDO_USER ($(cat "$W/run-lw9.out"))"
H10="$(fxhome ten)"; RP_MAP="$ME $H10
someone-else /nonexistent-fx-home"; RP_SUDO=""; RP_CONSOLE="$ME"; RP_LAST="someone-else"
runpost AU "$SYS_AU" con10
copy_gone "$H10" && grep -q "install user '$ME' (console user)" "$W/run-con10.out" && ok "a console user present: the cleanup runs for that user, not the last login window user" || bad "console user present ($(cat "$W/run-con10.out"))"
H11="$(fxhome eleven)"; H11B="$(fxhome elevenb)"; RP_MAP="$ME $H11
stranger $H11B"; RP_SUDO="$ME"; RP_CONSOLE="stranger"; RP_LAST="stranger"
runpost AU "$SYS_AU" prec11
copy_gone "$H11" && copy_kept "$H11B" && grep -q "install user '$ME' (SUDO_USER)" "$W/run-prec11.out" && ok "SUDO_USER beats a console user: the other user's copy is untouched" || bad "SUDO_USER precedence ($(cat "$W/run-prec11.out"))"
H12="$(fxhome twelve)"; RP_MAP="$ME $H12"; RP_SUDO="root"; RP_CONSOLE="$ME"; RP_LAST=""
runpost AU "$SYS_AU" root12
copy_gone "$H12" && grep -q "install user '$ME' (console user)" "$W/run-root12.out" && ok "SUDO_USER=root is not a user: the console user is used" || bad "SUDO_USER=root ($(cat "$W/run-root12.out"))"
H13="$(fxhome thirteen)"; RP_MAP="$ME $H13"; RP_SUDO="ghost"; RP_CONSOLE="$ME"; RP_LAST="$ME"
runpost AU "$SYS_AU" ghost13
copy_kept "$H13" && grep -q "ERROR install: per-user copies of Beat Key.component are left in place: user 'ghost' (SUDO_USER) has no real home folder" "$W/run-ghost13.out" && ok "a user with no home: ERROR install:, the copy is kept, no fall-through to another user" || bad "a user with no home ($(cat "$W/run-ghost13.out"))"
grep -q 'done\.' "$W/run-ghost13.out" && ok "a user with no home: the install is not failed (script runs to its end)" || bad "a user with no home: script ran to its end"
H14="$(fxhome fourteen)"; RP_MAP="$ME $H14
emptyhome /var/empty
roothome /var/root
gonehome $W/not-a-folder"
for u in emptyhome roothome gonehome; do
  RP_SUDO="$u"; RP_CONSOLE="$ME"; RP_LAST="$ME"; runpost AU "$SYS_AU" "nh-$u"
  grep -q "ERROR install: .*user '$u' (SUDO_USER) has no real home folder" "$W/run-nh-$u.out" && copy_kept "$H14" && ok "home of $u does not count (ERROR install:)" || bad "home of $u does not count ($(cat "$W/run-nh-$u.out"))"
done
H15="$(fxhome fifteen)"; RP_MAP="$ME $H15"; RP_SUDO=""; RP_CONSOLE="loginwindow"; RP_LAST=""
runpost AU "$SYS_AU" none15
copy_kept "$H15" && grep -q 'no per-user copy is looked for (no SUDO_USER, no console user, no last login window user)' "$W/run-none15.out" && ! grep -q 'ERROR install' "$W/run-none15.out" && ok "no user anywhere: said plainly, no error, nothing moved" || bad "no user anywhere ($(cat "$W/run-none15.out"))"
H7="$(fxhome seven)"; RP_MAP="$ME $H7"; RP_SUDO="$ME"; RP_CONSOLE="$ME"; RP_LAST=""
RP_SKIP="$W/x-AU/Scripts/plugin-peruser.sh" runpost AU "$SYS_AU" nolib
copy_kept "$H7" && grep -q 'ERROR install: .*plugin-peruser.sh is missing' "$W/run-nolib.out" && ok "plugin-peruser.sh missing from the scripts: ERROR install:, nothing moved, install not failed" || bad "plugin-peruser.sh missing ($(cat "$W/run-nolib.out"))"
H16="$(fxhome sixteen)"; RP_MAP="$ME $H16"; RP_SUDO="$ME"; RP_CONSOLE="$ME"; RP_LAST=""
RP_SKIP="$W/x-AU/Scripts/installer-user.sh" runpost AU "$SYS_AU" nouser
copy_kept "$H16" && grep -q 'ERROR install: per-user copies of Beat Key.component are left in place: .*installer-user.sh is missing' "$W/run-nouser.out" && ok "installer-user.sh missing from the scripts: ERROR install:, nothing moved, install not failed" || bad "installer-user.sh missing ($(cat "$W/run-nouser.out"))"
RP_SKIP=""

echo "== the app's postinstall: the cleanup user is the resolved user, Beat Key opens only for someone at the console"
runapp() {
  local tag="$1" d="$W/runapp-$1"; shift
  printf '%s\n' "${RP_MAP:-}" > "$W/homes-$tag"
  stage_fx "$d" "$HERE/postinstall" "$HERE/installer-user.sh"
  sed -e "s#^APP=.*#APP=\"$W/fx-app/Beat Key.app\"#" -e 's#/usr/bin/sudo -u "$IU" /bin/sh#/bin/sh#' -e 's#/usr/sbin/pkgutil#/usr/bin/false#g' \
      -e 's#/bin/launchctl asuser "$UID_" /usr/bin/sudo -u "$U" /usr/bin/open "$APP"#/bin/echo OPENED "$U"#' \
      -e 's#/bin/ps -axww -o args=#/bin/echo#' -e 's#/usr/bin/pgrep -x [^>]*#/usr/bin/false #g' "$d/postinstall" > "$d/postinstall.fx"
  mv "$d/postinstall.fx" "$d/postinstall"; chmod 755 "$d/postinstall"
  for want in 'OPENED "$U"' '/usr/bin/false' '/bin/echo 2>/dev/null' '^APP="'"$W"; do grep -q -- "$want" "$d/postinstall" || bad "app fixture postinstall rewrites applied ($tag: $want)"; done
  runfx "$d" "$tag" "$W/x.pkg" / /
}
mkdir -p "$W/fx-app/Beat Key.app/Contents"
A1="$W/ahome1"; mkdir -p "$A1"; RP_MAP="$ME $A1"; RP_SUDO="$ME"; RP_CONSOLE="root"; RP_LAST=""
runapp app1
grep -q "install user '$ME' (SUDO_USER)" "$W/run-app1.out" && grep -q 'no one is logged in at the console' "$W/run-app1.out" && ! grep -q OPENED "$W/run-app1.out" && ok "app, console root + SUDO_USER: resolved user logged, Beat Key not opened" || bad "app, console root + SUDO_USER ($(cat "$W/run-app1.out"))"
grep -q 'no one is logged in at the console' "$A1/Library/Logs/Beat Key/install.log" 2>/dev/null && ok "app, console root + SUDO_USER: the line is in the user's install.log" || bad "app, console root + SUDO_USER: the user's install.log"
A2="$W/ahome2"; mkdir -p "$A2"; RP_MAP="$ME $A2"; RP_SUDO=""; RP_CONSOLE="$ME"; RP_LAST=""
runapp app2
grep -q "install user '$ME' (console user)" "$W/run-app2.out" && grep -q "OPENED $ME" "$W/run-app2.out" && ok "app, a console user: Beat Key opens for them" || bad "app, a console user ($(cat "$W/run-app2.out"))"
A3="$W/ahome3"; mkdir -p "$A3"; RP_MAP="$ME $A3"; RP_SUDO=""; RP_CONSOLE="root"; RP_LAST="$ME"
runapp app3
grep -q "install user '$ME' (last login window user)" "$W/run-app3.out" && ! grep -q OPENED "$W/run-app3.out" && grep -q 'not opening Beat Key' "$A3/Library/Logs/Beat Key/install.log" 2>/dev/null && ok "app, console root, no SUDO_USER: last login window user's install.log, not opened" || bad "app, console root, no SUDO_USER ($(cat "$W/run-app3.out"))"
RP_MAP="$ME $W/ahome4"; RP_SUDO="ghost"; RP_CONSOLE="root"; RP_LAST=""
runapp app4
grep -q "ERROR install: user 'ghost' (SUDO_USER) has no real home folder" "$W/run-app4.out" && grep -q 'not opening Beat Key' "$W/run-app4.out" && ok "app, a user with no home: ERROR install:, install not failed" || bad "app, a user with no home ($(cat "$W/run-app4.out"))"
RP_MAP="$ME $A2"; RP_SUDO="$ME"; RP_CONSOLE="$ME"; RP_LAST=""; RP_SKIP="$HERE/installer-user.sh"
runapp app5
grep -q 'ERROR install: .*installer-user.sh is missing' "$W/run-app5.out" && grep -q 'ERROR install: cannot tell who is at the console' "$W/run-app5.out" && ! grep -q OPENED "$W/run-app5.out" && ok "app, installer-user.sh missing: ERROR install:, not opened, install not failed" || bad "app, installer-user.sh missing ($(cat "$W/run-app5.out"))"
RP_SKIP=""
! grep -nE '(^|[^a-zA-Z_.-])rm( |$)' "$HERE/installer-user.sh" >/dev/null && ok "installer-user.sh never calls rm" || bad "installer-user.sh never calls rm"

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
