#!/bin/bash
# Put the Beat Key just built (app/build/Beat Key.app + plugin/build.noindex plug-ins) on another Mac,
# no installer, no sudo: each copy already on that Mac is replaced (the old one goes to its user's Trash
# only after the new one is fully copied beside it).
#   tools/update-mac.sh <ssh target> [<ssh target> ...]     e.g. jshriver@js-mac-pro j@studio-d
# Refuses before touching any Mac unless the app and all six plug-ins are built at VERSION.
# Per Mac: skips it if Pro Tools / Logic / Live is running; quits Beat Key first and reopens it only if
# it was running; temp files only in "~/Downloads/beatkey temp/" (emptied at the end, J 2026-11-20 SOP).
# Plug-ins are replaced where a copy already is; a Mac with none gets them in /Library when writable.
# A copy owned by root (pkg-installed) cannot be replaced without sudo: that Mac is NOT UPDATED (use the pkg).
# Log per Mac: app/build/update-<version>/<target>.log, ending "== done <version>" only when the app and
# every plug-in found there are at <version>; otherwise "== NOT UPDATED <reasons>".
# The run itself (refusals + the per-Mac summary) is appended with timestamps to app/build/update-mac.log.
# Exit 0 only when every Mac is done.
set -u
cd "$(dirname "$0")/.."
SSH_RC=${SSH_RC:-$HOME/.claude/scripts/ssh-rc}   # the required wrapper: plain ssh to Sofia always exits 0
mkdir -p app/build
exec 3>&1
exec > >(while IFS= read -r l; do printf '%s %s\n' "$(date '+%F %T')" "$l" >>app/build/update-mac.log; printf '%s\n' "$l" >&3; done) 2>&1
refuse() { echo "update-mac.sh: REFUSED: $*"; exit 1; }
[ $# -gt 0 ] || refuse "no ssh target given"
APP="app/build/Beat Key.app"; PLUG=plugin/build.noindex
PLUGINS=("Beat Key.component" "Beat Key MIDI.component" "Beat Key.vst3" "Beat Key MIDI.vst3" "Beat Key.aaxplugin" "Beat Key MIDI.aaxplugin")
V=$(tr -d '[:space:]' < VERSION) || refuse "no VERSION file"
bver() { defaults read "$PWD/$1/Contents/Info" CFBundleShortVersionString 2>/dev/null || echo "missing"; }
bad=""
[ "$(bver "$APP")" = "$V" ] || bad="$bad; $APP is $(bver "$APP")"
for b in "${PLUGINS[@]}"; do [ "$(bver "$PLUG/$b")" = "$V" ] || bad="$bad; $PLUG/$b is $(bver "$PLUG/$b")"; done
[ -z "$bad" ] || refuse "VERSION is $V but${bad#;}"
OUT=app/build/update-$V; mkdir -p "$OUT"
ZIP=$OUT/beatkey-$V.zip
# Built fresh every run: a rebuild of the same VERSION must push the new bundles, never a cached zip.
S=$(mktemp -d) || refuse "mktemp failed"
ditto "$APP" "$S/Beat Key.app" || { rm -rf "$S"; refuse "could not stage $APP"; }
for b in "${PLUGINS[@]}"; do ditto "$PLUG/$b" "$S/$b" || { rm -rf "$S"; refuse "could not stage $PLUG/$b"; }; done
rm -f "$ZIP"
(cd "$S" && ditto -c -k --sequesterRsrc . "$OLDPWD/$ZIP") || { rm -rf "$S"; refuse "could not zip to $ZIP"; }
rm -rf "$S"
cat > "$OUT/remote.sh" <<'R'
#!/bin/bash
# BEATKEY_UPDATE_ROOT: prefix for /Applications and /Library, set only by tests/test_update_mac_sh.py.
OLDN="Or""ion"; V=$1; RT=${BEATKEY_UPDATE_ROOT:-}; T="$HOME/Downloads/beatkey temp"; Z="$T/beatkey-$V.zip"; N="$T/new-$V"; now=$(date +%H%M%S)
echo "== $(date) $(scutil --get ComputerName 2>/dev/null) $(whoami) macOS $(sw_vers -productVersion 2>/dev/null) $(uname -m)"
if pgrep -xq "Pro Tools" || pgrep -xq "Logic Pro X" || pgrep -xq "Logic Pro" || pgrep -xq "Live"; then
  echo "== NOT UPDATED: a DAW is running"; exit 3; fi
running=0; pgrep -f "Beat Key.app/Contents/MacOS/(BeatKey|$OLDN)" >/dev/null && running=1
[ $running = 1 ] && { osascript -e 'tell application "Beat Key" to quit' >/dev/null 2>&1
  for i in 1 2 3 4 5 6 7 8 9 10; do pgrep -f "Beat Key.app/Contents/MacOS/(BeatKey|$OLDN)" >/dev/null || break; sleep 1; done
  pgrep -f "Beat Key.app/Contents/MacOS/(BeatKey|$OLDN)" >/dev/null && { echo "== NOT UPDATED: Beat Key would not quit"; exit 4; }; }
rm -rf "$N"; mkdir -p "$N"; ditto -x -k "$Z" "$N" || { echo "== NOT UPDATED: unzip failed"; exit 5; }
ver() { defaults read "$1/Contents/Info" CFBundleShortVersionString 2>/dev/null || echo "?"; }
failed=()
swap() { # $1 new bundle, $2 installed path. The new copy is complete beside the old one before the old one moves.
  local old new="$2.incoming-$now" owner; old=$(ver "$2")
  [ "$old" = "$V" ] && { echo "already $V: $2"; return; }
  [ -d "$1" ] || { echo "ERROR: $1 missing from the zip: $2 left at $old"; failed+=("$2 (missing from zip)"); return; }
  owner=$(stat -f %Su "$2")
  [ "$owner" = "$(id -un)" ] || { echo "SKIP (owned by $owner; the pkg installer replaces it): $2"; failed+=("$2 (owned by $owner, still $old)"); return; }
  ditto "$1" "$new" || { rm -rf "$new"; echo "ERROR copying to $2: left at $old"; failed+=("$2 (copy failed, still $old)"); return; }
  mv "$2" "$HOME/.Trash/$(basename "$2" | sed 's/\.[^.]*$//')-$old-$now.${2##*.}" \
    || { rm -rf "$new"; echo "ERROR: could not move $2 to the Trash: left at $old"; failed+=("$2 (trash failed, still $old)"); return; }
  mv "$new" "$2" || { echo "ERROR: could not move $new into place: $2 is in the Trash"; failed+=("$2 (MISSING, old copy in Trash)"); return; }
  echo "$2 $old -> $(ver "$2")"; }
APPDST="$RT/Applications/Beat Key.app"
if [ -d "$APPDST" ]; then swap "$N/Beat Key.app" "$APPDST"
else ditto "$N/Beat Key.app" "$APPDST" && echo "new $APPDST $(ver "$APPDST")" || { echo "ERROR copying to $APPDST"; failed+=("$APPDST (copy failed)"); }; fi
for b in "Beat Key.component" "Beat Key MIDI.component" "Beat Key.vst3" "Beat Key MIDI.vst3" "Beat Key.aaxplugin" "Beat Key MIDI.aaxplugin"; do
  case "$b" in *.component) dirs=("$RT/Library/Audio/Plug-Ins/Components" "$HOME/Library/Audio/Plug-Ins/Components");;
    *.vst3) dirs=("$RT/Library/Audio/Plug-Ins/VST3" "$HOME/Library/Audio/Plug-Ins/VST3");;
    *.aaxplugin) dirs=("$RT/Library/Application Support/Avid/Audio/Plug-Ins");; esac
  found=0
  for d in "${dirs[@]}"; do [ -d "$d/$b" ] && { found=1; swap "$N/$b" "$d/$b"; }; done
  if [ $found = 0 ]; then d=${dirs[0]}
    if [ -w "$d" ]; then
      ditto "$N/$b" "$d/$b" && echo "new $d/$b $(ver "$d/$b")" || { echo "ERROR copying to $d/$b"; failed+=("$d/$b (copy failed)"); }
    else echo "not installed (no copy here, $d not writable): $b"; fi; fi
done
rm -rf "$N" "$Z"; rmdir "$T" 2>/dev/null
[ $running = 1 ] && open -a "$APPDST" && echo "reopened Beat Key"
now_app=$(ver "$APPDST"); echo "app now $now_app"
[ "$now_app" = "$V" ] || failed+=("app is $now_app")
if [ ${#failed[@]} -eq 0 ]; then echo "== done $V"; exit 0; fi
echo "== NOT UPDATED $V: $(IFS=';'; echo "${failed[*]}")"; exit 6
R
fails=0
for H in "$@"; do
  L="$OUT/${H//[@\/]/_}.log"
  { ssh -o ConnectTimeout=10 "$H" 'mkdir -p "$HOME/Downloads/beatkey temp"' &&
    ssh "$H" "cat > \"\$HOME/Downloads/beatkey temp/beatkey-$V.zip\"" < "$ZIP" &&
    ssh "$H" 'cat > "$HOME/Downloads/beatkey temp/remote.sh"' < "$OUT/remote.sh" &&
    "$SSH_RC" "$H" "bash \"\$HOME/Downloads/beatkey temp/remote.sh\" $V; rc=\$?; rm -f \"\$HOME/Downloads/beatkey temp/remote.sh\"; rmdir \"\$HOME/Downloads/beatkey temp\" 2>/dev/null; exit \$rc"
  } > "$L" 2>&1
  rc=$?
  echo "--- $H"; cat "$L"
  # Judged by the remote's own last line AND the exit code (ssh-rc returns the real one; 255 = none came back).
  if [ $rc -eq 0 ] && tail -n 1 "$L" | grep -qxF "== done $V"; then echo "$H: updated to $V"
  else echo "$H: NOT UPDATED (exit $rc; $L)"; fails=$((fails + 1)); fi
done
[ $fails -eq 0 ] || { echo "update-mac.sh: $fails of $# Mac(s) NOT UPDATED to $V"; exit 1; }
echo "update-mac.sh: all $# Mac(s) updated to $V"
