#!/bin/bash
set -euo pipefail
APP="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$APP/.." && pwd)"
OUT="$APP/build/runtime"
IDENTITY="${SIGN_IDENTITY:-Developer ID Application: J Shriver (9WTFGV63S2)}"
ENTS="$APP/entitlements.plist"
ARCHES="arm64 x86_64"
TOOLS="ffmpeg ffprobe"

do_list() {
  local a t
  for a in $ARCHES; do
    for t in $TOOLS; do echo "$a/bin/$t"; done
    if [ "$a" = arm64 ]; then
      for t in $TOOLS; do echo "$a/bin-legacy/$t"; done
    fi
  done
}

build_arch() {
  local a="$1" v="$ROOT/vendor/macos-$1" d="$OUT/$1" t
  echo "== build $a"
  rm -rf "$d"; mkdir -p "$d/bin"
  for t in $TOOLS; do unzip -oq "$v/$t.zip" -d "$d/bin"; done
  if [ "$a" = arm64 ]; then
    mkdir -p "$d/bin-legacy"
    for t in $TOOLS; do unzip -oq "$ROOT/vendor/macos-arm64-legacy/$t.zip" -d "$d/bin-legacy"; done
  fi
  chmod +x "$d"/bin/*
  [ -d "$d/bin-legacy" ] && chmod +x "$d"/bin-legacy/*
  return 0
}

do_build() {
  mkdir -p "$OUT"
  local a
  rm -rf "$OUT/scripts"
  for a in $ARCHES; do build_arch "$a"; done
  local want got
  want="$(do_list | sort)"
  got="$(cd "$OUT" && find $ARCHES -type f | sort)"
  [ "$got" = "$want" ] || { echo "runtime holds files outside its list:"; diff <(echo "$want") <(echo "$got") || true; exit 1; }
  echo "built: $OUT"
}

do_sign() {
  echo "== sign with: $IDENTITY"
  local list; list="$(mktemp)"
  find "$OUT" -type f -exec file {} + | grep -F 'Mach-O' | sed -e 's/ (for architecture [^)]*)//' -e 's/:[[:space:]].*//' | sort -u > "$list"
  awk -F/ '{print NF "\t" $0}' "$list" | sort -rn | cut -f2- | while IFS= read -r f; do
    chmod u+w "$f"
    codesign --force --options runtime --timestamp --entitlements "$ENTS" --sign "$IDENTITY" "$f"
  done
  local bad=0 f
  while IFS= read -r f; do
    codesign --verify --strict "$f" 2>&1 || { echo "VERIFY FAIL $f"; bad=1; }
  done < "$list"
  echo "verified $(wc -l < "$list" | tr -d ' ') Mach-O files"
  rm -f "$list"
  return $bad
}

case "${1:-}" in
  list) do_list ;;
  build) do_build ;;
  sign) do_sign ;;
  all) do_build; do_sign ;;
  *) echo "usage: $0 list|build|sign|all"; exit 2 ;;
esac
