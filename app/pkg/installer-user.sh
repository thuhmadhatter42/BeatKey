iu_console_user() { /usr/bin/stat -f%Su /dev/console 2>/dev/null; }
iu_last_user() { /usr/libexec/PlistBuddy -c 'Print :lastUserName' /Library/Preferences/com.apple.loginwindow.plist 2>/dev/null; }
iu_home_of() { /usr/bin/dscl . -read "/Users/$1" NFSHomeDirectory 2>/dev/null | /usr/bin/sed 's/^NFSHomeDirectory: //'; }
iu_valid() { case "$1" in ''|root|loginwindow|*/*) return 1 ;; esac; return 0; }

resolve_install_user() {
  local u h
  IU=""; IH=""; IWHY=""; IERR=""
  if iu_valid "${SUDO_USER:-}"; then u="$SUDO_USER"; IWHY="SUDO_USER"
  elif u="$(iu_console_user)"; iu_valid "$u"; then IWHY="console user"
  elif u="$(iu_last_user)"; iu_valid "$u"; then IWHY="last login window user"
  else IWHY="no SUDO_USER, no console user, no last login window user"; return 0
  fi
  h="$(iu_home_of "$u")"; h="${h%/}"
  case "$h" in
    /var/empty|/var/root|/private/var/empty|/private/var/root|/dev/null) ;;
    /?*) [ -d "$h" ] && { IU="$u"; IH="$h"; return 0; } ;;
  esac
  IERR="user '$u' ($IWHY) has no real home folder (directory service says '${h:-none}')"
  return 1
}
