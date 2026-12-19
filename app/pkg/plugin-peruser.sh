peruser_fail() { say "ERROR install: $1: $2"; }

peruser_trash_dir() {
  if [ -L "$1" ]; then peruser_fail "$1" "the Trash is a symbolic link, nothing is moved into it"; return 1; fi
  [ -d "$1" ] && return 0
  /bin/mkdir -m 700 "$1" 2>/dev/null || { peruser_fail "$1" "cannot create the Trash folder"; return 1; }
  if [ "$(/usr/bin/id -u)" = 0 ]; then
    if [ -L "$1" ] || [ ! -d "$1" ]; then peruser_fail "$1" "the Trash changed while it was being made"; return 1; fi
    /usr/sbin/chown -h "$2" "$1" 2>/dev/null || { peruser_fail "$1" "cannot give the new Trash folder to $2"; return 1; }
  fi
  return 0
}

trash_peruser_copies() {
  local user="$1" home="$2" dest="$3" bundle="$4" rel p walk part trash base ext name target n id ver
  case "$dest" in
    /Library/*) rel="${dest#/}" ;;
    *) peruser_fail "$dest" "not under /Library, so no per-user copy is looked for"; return 0 ;;
  esac
  [ -n "$user" ] && [ -n "$home" ] || return 0
  if [ -L "$home" ] || [ ! -d "$home" ]; then peruser_fail "$home" "the home folder of $user is not a plain folder"; return 0; fi
  if [ "$(/usr/bin/stat -f%Su "$home" 2>/dev/null)" != "$user" ]; then peruser_fail "$home" "the home folder is not owned by $user"; return 0; fi
  p="$home/$rel/$bundle"
  local parts
  IFS=/ read -ra parts <<< "$rel"
  walk="$home"
  for part in "${parts[@]}"; do
    walk="$walk/$part"
    if [ -L "$walk" ]; then peruser_fail "$p" "$walk is a symbolic link, the per-user copy is not followed"; return 0; fi
    [ -d "$walk" ] || break
  done
  if [ ! -e "$p" ] && [ ! -L "$p" ]; then say "no per-user copy at $p"; return 0; fi
  id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$p/Contents/Info.plist" 2>/dev/null || echo '?')"
  ver="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$p/Contents/Info.plist" 2>/dev/null || echo '?')"
  trash="$home/.Trash"
  peruser_trash_dir "$trash" "$user" || { peruser_fail "$p" "left in place: the Trash is not usable"; return 0; }
  base="$bundle"; ext=""
  case "$bundle" in *.*) base="${bundle%.*}"; ext=".${bundle##*.}" ;; esac
  target="$trash/$bundle"; n=1
  while [ -e "$target" ] || [ -L "$target" ]; do n=$((n + 1)); target="$trash/$base $n$ext"; done
  if ! /bin/mv "$p" "$target" 2>/dev/null; then peruser_fail "$p" "mv into the Trash failed"; return 0; fi
  if [ -e "$p" ] || [ -L "$p" ]; then peruser_fail "$p" "still there after the move"; return 0; fi
  if [ "$(/usr/bin/id -u)" = 0 ]; then
    /usr/sbin/chown -hR "$user" "$target" 2>/dev/null || peruser_fail "$target" "cannot give the Trash item to $user"
  fi
  say "per-user copy $p (id $id, version $ver) moved to the Trash as $target; the /Library copy is the one hosts load"
  return 0
}
