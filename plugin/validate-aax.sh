#!/bin/sh
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
OUT="$HERE/build.noindex"
fail() { echo "ERROR aaxval: $*" >&2; exit 1; }
AX="$OUT/Beat Key.aaxplugin"; KIND=aax; LOGNAME_=aaxval.txt; DESCRIBE=no
for a in "$@"; do
  case "$a" in
    --midi) AX="$OUT/Beat Key MIDI.aaxplugin"; KIND=aax-midi; LOGNAME_=aaxval-midi.txt ;;
    --describe) DESCRIBE=yes ;;
    *) fail "unknown argument $a (use --midi, --describe)" ;;
  esac
done
[ "$DESCRIBE" = yes ] && { LOGNAME_="describe-$LOGNAME_"; KIND="$KIND-describe"; }
[ -d "$AX" ] || fail "no AAX at $AX (run plugin/build.sh)"
if [ "$DESCRIBE" = no ] && pgrep -x "Pro Tools" > /dev/null; then
  fail "Pro Tools is running and holds the validator's test-server port (data_model and info.support.general cannot run); close it, or use --describe for the patch and result-step check only"
fi
TGZ=${AAX_VALIDATOR_TGZ:-$HOME/dev/ProTools SDK/AAX/aax-validator-dsh-2024-6-0-138bab0d-mac-arm64.tar.gz}
NAME=$(basename "$TGZ" .tar.gz)
V="$OUT/aaxval/$NAME"
case "$V" in *" "*) fail "the validator path holds a space ($V); Avid's runner cannot start dsh from it" ;; esac
if [ ! -x "$V/CommandLineTools/dsh" ]; then
  [ -f "$TGZ" ] || fail "AAX Validator archive not found at $TGZ (set AAX_VALIDATOR_TGZ)"
  mkdir -p "$OUT/aaxval"
  tar xzf "$TGZ" -C "$OUT/aaxval" || fail "could not unpack $TGZ"
  xattr -dr com.apple.quarantine "$V" 2>/dev/null || true
fi

DTT="$V/DTT/sources"
RUBY="$V/ruby_dist/bin/ruby"
RS="$DTT/bin/runsuite.rb"
SI_TOP="$DTT/classes/SysInfo.rb"
SI_FRAMEWORK="$V/Frameworks/AAXValidatorResources/Tools/DTT/sources/classes/SysInfo.rb"
for f in "$RUBY" "$RS" "$DTT/classes/ScriptRunner.rb" "$SI_TOP" "$SI_FRAMEWORK" "$DTT/scripts/ValidatorRunAllTests.rb" \
         "$V/CommandLineTools/dsh"; do
  [ -e "$f" ] || fail "validator layout changed: no $f"
done

grep -q "opts.on('-n', '--no_pref_delete') { delete_prefs = false }" "$RS" \
  || fail "REFUSED: $RS no longer offers -n/--no_pref_delete; running it could delete Pro Tools preferences (~/Library/Preferences/Avid)"
grep -q "@target.delete_pt_prefs if @delete_prefs" "$DTT/classes/ScriptRunner.rb" \
  || fail "REFUSED: ScriptRunner.rb no longer gates its Pro Tools preference delete on -n; running it could delete ~/Library/Preferences/Avid"
[ "$(grep -c 'delete_pt_prefs' "$DTT/classes/ScriptRunner.rb")" = 1 ] \
  || fail "REFUSED: ScriptRunner.rb calls delete_pt_prefs somewhere -n does not guard; running it could delete ~/Library/Preferences/Avid"

for SI in "$SI_TOP" "$SI_FRAMEWORK"; do
  sed -i '' -e "s/disk\['Container Free Space'\] = disk\['Container Free Space'\]\[/disk['Container Free Space'] = disk['Container Free Space'].to_s[/" \
    -e "s/disk\['Total Size'\] = disk\['Total Size'\]\[/disk['Total Size'] = disk['Total Size'].to_s[/" \
    -e "s/disk\['Mount Point'\] += /disk['Mount Point'] = disk['Mount Point'].to_s + /" "$SI" \
    || fail "could not patch $SI"
  [ "$(grep -c "disk\['Container Free Space'\].to_s\[\|disk\['Total Size'\].to_s\[\|disk\['Mount Point'\].to_s + " "$SI")" = 3 ] \
    || fail "the SysInfo patch did not take in $SI"
  "$RUBY" -c "$SI" > /dev/null || fail "$SI does not parse after the patch"
done

mkdir -p "$OUT/validate"
LOG="$OUT/validate/$LOGNAME_"
TARGET="$OUT/validate/aaxval-target-$KIND"
RESULTS="$OUT/validate/aaxval-results-$KIND"
rm -rf "$TARGET" "$RESULTS"
mkdir -p "$TARGET" "$RESULTS"
ditto "$AX" "$TARGET/$(basename "$AX")" || fail "could not copy $AX into $TARGET"

set -- "$RUBY" "$RS" -n -o -e --script ValidatorRunAllTests \
  -a "pi_path=$TARGET" -a "out_path=$RESULTS" -a "result_format=json" -a "mode=all"
[ "$DESCRIBE" = yes ] && set -- "$@" -a "test_id=test.describe_validation"
case " $* " in *" -n "*) ;; *) fail "REFUSED: the validator command lost -n; it would delete Pro Tools preferences" ;; esac

PREFS="$HOME/Library/Preferences/Avid"
HAD_PREFS=no; [ -d "$PREFS" ] && HAD_PREFS=yes
echo "== AAX Validator ($NAME, runsuite -n, describe=$DESCRIBE) on $AX"
"$@" 2>&1 | tr -d '\000' | LC_ALL=C tr -c '[:print:]\n\t' '?' > "$LOG" || true
if [ "$HAD_PREFS" = yes ] && [ ! -d "$PREFS" ]; then
  fail "Pro Tools preferences folder $PREFS is GONE after the validator ran with -n (log $LOG)"
fi
[ -s "$LOG" ] || fail "the validator wrote nothing (log $LOG)"
[ -n "$(find "$RESULTS" -name '*.json' -print -quit)" ] || fail "saveresult wrote no json result under $RESULTS (log $LOG)"

python3 -I - "$LOG" "$DESCRIBE" <<'PY'
import re, sys
text = open(sys.argv[1]).read()
describe = sys.argv[2] == "yes"
rows = re.findall(r'test_id: ((?:test|info)\.[\w.]+), path: [^\n]*\n[^\n]*?result_status: (E_\w+|\(not provided\))', text)
if not rows:
    sys.exit("ERROR aaxval: no test results in the log")
excused = {"test.cycle_counts", "test.page_table.load"}
must = {"test.describe_validation"} if describe else {"test.describe_validation", "test.data_model", "test.load_unload", "test.parameters"}
bad, passed = [], set()
for tid, st in rows:
    mark = "PASS" if st == "E_COMPLETED_PASS" else ("excused" if tid in excused else "FAIL")
    print(f"{tid:40s} {st:20s} {mark}")
    if st == "E_COMPLETED_PASS":
        passed.add(tid)
    elif tid not in excused:
        bad.append(tid)
missing = sorted(must - passed)
if bad or missing:
    sys.exit(f"ERROR aaxval: failed: {bad}  required but not passed: {missing}")
print(f"AAX VALIDATOR OK: {len(passed)} passed, {len(rows) - len(passed)} excused")
PY
