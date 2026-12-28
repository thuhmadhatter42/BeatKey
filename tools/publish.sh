#!/bin/bash
# Publish the Beat Key release named in VERSION (J runs this; auto mode blocks public pushes).
# Needs app/build/Beat-Key-<V>.pkg (the one installer: the download for people AND the Sparkle update),
# signed, notarized and stapled by app/build.sh, and app/build/appcast.xml (its enclosure is that pkg).
# Three phases. 1: read-only checks, nothing changes anywhere; any failure stops here.
# 2: publish: tag + push main + push tag, pkg and beat-key-latest.json to the FLR site on Sofia,
# and last (the step every installed Beat Key sees) the GitHub release.
# 3: final check: download page answers 303, beat-key-latest.json names <V>, and the Sparkle feed every
# installed Beat Key reads (SUFeedURL, releases/latest/download/appcast.xml) names <V> with an enclosure
# that answers 200; only then PUBLISHED.
# The whole run is also appended with timestamps to app/build/publish-<V>.log.
# Restarts, shuts down or logs out nothing.
set -euo pipefail
cd "$(dirname "$0")/.."
SSH_RC=${SSH_RC:-$HOME/.claude/scripts/ssh-rc}   # the required wrapper: plain ssh to Sofia always exits 0
# Sofia: the Thunderbolt link (sofia-tb) when it answers, else Tailscale (js-mac-pro). BEATKEY_SOFIA_HOST overrides.
if [ -n "${BEATKEY_SOFIA_HOST:-}" ]; then HOST=$BEATKEY_SOFIA_HOST
elif "$SSH_RC" sofia-tb true >/dev/null 2>&1; then HOST=sofia-tb
else HOST=js-mac-pro; fi
V=$(tr -d '[:space:]' < VERSION)
P=app/build/Beat-Key-$V.pkg
A=app/build/appcast.xml
TAG=Beat-Key-$V
REPO=thuhmadhatter42/BeatKey
REMOTE_DIR='~/dev/fourletterrecords/beat-key-releases'
REMOTE_JSON='~/dev/fourletterrecords/beat-key-latest.json'
PAGE=https://fourletterrecords.com/account/download/beat-key
ENCL=https://github.com/$REPO/releases/download/$TAG/Beat-Key-$V.pkg

mkdir -p app/build
LOG=app/build/publish-$V.log
exec 3>&1
exec > >(while IFS= read -r l; do printf '%s %s\n' "$(date '+%F %T')" "$l" >>"$LOG"; printf '%s\n' "$l" >&3; done) 2>&1

DONE=""; CUR=""
trap 'rc=$?; if [ "$rc" -ne 0 ]; then echo "FAILED (exit $rc). Public steps completed:${DONE:- none}. Stopped during: ${CUR:-the checks or final check (no step in progress)}."; fi' EXIT
fail() { echo "FAIL: $1"; exit 1; }
ok() { echo "ok: $1"; }
pub() { CUR=$1; shift; "$@"; DONE="$DONE [$CUR]"; echo "step done: $CUR"; CUR=""; }

echo "== publishing $V: phase 1, checks (read-only)"
[[ $V =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "VERSION '$V' is not x.y.z"
[ -f "$P" ] || fail "$P missing; run app/build.sh"
pkgutil --check-signature "$P" >/dev/null 2>&1 || fail "$P is not signed (pkgutil --check-signature); run app/build.sh"
xcrun stapler validate "$P" >/dev/null 2>&1 || fail "$P is not stapled; run app/build.sh"
ok "pkg exists, is signed and stapled"
[ -f "$A" ] || fail "$A missing; run app/build.sh"
grep -qF "<sparkle:version>$V</sparkle:version>" "$A" \
  && grep -qF "<sparkle:shortVersionString>$V</sparkle:shortVersionString>" "$A" \
  && grep -qF "https://github.com/$REPO/releases/download/$TAG/Beat-Key-$V.pkg\"" "$A" \
  && grep -qF 'sparkle:installationType="package"' "$A" \
  || fail "$A does not name $V (stale or test-feed build); run app/build.sh"
ok "appcast.xml names $V"
FEED=$(/usr/libexec/PlistBuddy -c 'Print :SUFeedURL' app/Info.plist) || fail "could not read SUFeedURL from app/Info.plist"
ok "Sparkle feed is $FEED"
[ "$(git symbolic-ref --short -q HEAD)" = main ] || fail "not on branch main (the script pushes main and tags HEAD); git switch main"
[ -z "$(git status --porcelain --untracked-files=no)" ] || fail "tracked files have uncommitted changes; commit or restore them, then rebuild"
ok "HEAD is main, tracked files clean"
HEAD=$(git rev-parse HEAD) || fail "could not read HEAD"
BUILT=$(cat app/build/built-from 2>/dev/null) || fail "app/build/built-from is missing, so nothing says which commit $P was built from; run app/build.sh"
[ "$BUILT" = "$V $HEAD" ] || fail "$P was built from '$BUILT', HEAD is '$V $HEAD'; run app/build.sh"
ok "pkg was built from HEAD"
git rev-parse -q --verify "refs/tags/$TAG" >/dev/null && fail "tag $TAG already exists locally; investigate before publishing"
REMOTE_TAG=$(git ls-remote --tags origin "refs/tags/$TAG") || fail "could not ask origin about tags"
[ -z "$REMOTE_TAG" ] || fail "tag $TAG already exists on origin; investigate before publishing"
ok "tag $TAG is free locally and on origin"
if REL=$(gh release view "$TAG" -R "$REPO" 2>&1); then fail "GitHub release $TAG already exists"; fi
case "$REL" in *"release not found"*) ;; *) fail "could not ask GitHub about release $TAG: $REL" ;; esac
ok "no GitHub release $TAG yet"
"$SSH_RC" "$HOST" true >/dev/null || fail "$HOST not reachable"
"$SSH_RC" "$HOST" "test ! -e $REMOTE_DIR/Beat-Key-$V.pkg" || fail "$HOST already holds Beat-Key-$V.pkg (never overwrite)"
ok "$HOST reachable and does not hold Beat-Key-$V.pkg"

echo "== phase 2, publish (irreversible)"
pub "tag $TAG" git tag "$TAG"
pub "push main" git push origin main
pub "push tag" git push origin "$TAG"
pub "pkg to $HOST" scp "$P" "$HOST:dev/fourletterrecords/beat-key-releases/"
pub "beat-key-latest.json" "$SSH_RC" "$HOST" "printf '{\"version\": \"$V\"}\n' > $REMOTE_JSON && cat $REMOTE_JSON"
pub "GitHub release" gh release create "$TAG" -R "$REPO" --title "Beat Key $V" "$P" "$A"

echo "== phase 3, final check"
CODE=$(curl -s -o /dev/null -w '%{http_code}' "$PAGE") || fail "could not reach $PAGE"
[ "$CODE" = 303 ] || fail "$PAGE answered $CODE, expected 303"
ok "download page answers 303"
JSON=$("$SSH_RC" "$HOST" "cat $REMOTE_JSON") || fail "could not read $REMOTE_JSON on $HOST"
grep -qF "\"version\": \"$V\"" <<<"$JSON" || fail "$REMOTE_JSON on $HOST says '$JSON', expected version $V"
ok "beat-key-latest.json names $V"
FEEDXML=$(curl -sfL "$FEED") || fail "could not read the Sparkle feed $FEED"
grep -qF "<sparkle:version>$V</sparkle:version>" <<<"$FEEDXML" \
  || fail "the Sparkle feed $FEED does not name $V (release not 'latest', or a stale appcast asset): installed copies will not update"
grep -qF "url=\"$ENCL\"" <<<"$FEEDXML" || fail "the Sparkle feed $FEED does not point at $ENCL"
ECODE=$(curl -sIL -o /dev/null -w '%{http_code}' "$ENCL") || fail "could not reach $ENCL"
[ "$ECODE" = 200 ] || fail "$ENCL answered $ECODE, expected 200"
ok "Sparkle feed names $V and its pkg answers 200"
echo "PUBLISHED $V"

ARCHIVE=${BEATKEY_ARCHIVE:-"/Volumes/MBP 2026/archive/beatkey-old-builds-2026-12-17"}
archive_old() {
  local f dest
  for f in app/build/Beat-Key-*.pkg; do
    [ -e "$f" ] || continue
    [ "$f" = "$P" ] && continue
    dest="$ARCHIVE/$(basename "$f")"
    if ditto "$f" "$dest" && cmp -s "$f" "$dest" && /usr/bin/trash "$f"; then
      echo "archive: moved $(basename "$f") to $ARCHIVE"
    else
      echo "ERROR archive: could not move $(basename "$f") to $ARCHIVE; it stays in app/build"
    fi
  done
}
if [ -d "$ARCHIVE" ]; then archive_old
else echo "archive: $ARCHIVE not mounted; older installers stay in app/build until the next publish with it mounted"; fi
