# Shared by the detached updater and the incoming DEB/RPM hooks. Remember
# only the users of the installed panel, never a process environment or token.
linux_panel_pids() {
  for exe in /proc/[0-9]*/exe; do
    [ "$exe" -ef "$executable" ] || continue
    pid=${exe#/proc/}
    echo "${pid%/exe}"
  done
}

linux_panel_users() {
  for pid in $(linux_panel_pids); do
    awk '$1 == "Uid:" && $2 ~ /^[1-9][0-9]*$/ {print $2; exit}' "/proc/$pid/status" 2>/dev/null || :
  done | sort -u
}

reopen_linux_panels() {
  [ -n "$1" ] && [ -x "$executable" ] && [ -S /run/ackwrap-panel/management.sock ] || return 0
  running=$(linux_panel_users)
  for uid in $1; do
    case "$uid" in ''|0*|*[!0-9]*) continue ;; esac
    if printf '%s\n' "$running" | grep -Fxq "$uid"; then continue; fi
    [ -S "/run/user/$uid/bus" ] && [ -f "/run/ackwrap-panel/$uid.json" ] || continue
    user=$(id -nu "$uid" 2>/dev/null) || continue
    # The user manager supplies the graphical session and keeps the panel
    # alive after the installer unit exits. Never start the GUI as root.
    if ! timeout 10s systemd-run --user --machine="$user@.host" --quiet --collect \
        -- "$executable" --managed-service >/dev/null 2>&1; then
      echo "Could not reopen the Ackwrap panel. Open it from the application menu." >&2
    fi
  done
}
