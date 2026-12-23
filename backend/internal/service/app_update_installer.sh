#!/bin/sh
set -eu
script=$0
package=$1
log=$2
result=$3
lock=$4
shift 4
panel_users=

# @linux-panel@

stamp() {
  printf '[%s] %s\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$1"
}

finish() {
  status=$?
  trap - EXIT
  set +e
  if [ "$status" -eq 0 ]; then
    stamp "Installation complete"
    rm -f "$result"
  else
    stamp "Installation failed with exit code: $status"
    printf 'system update install failed (exit %s)\n' "$status" > "$result"
    if [ "$(uname -s)" = Darwin ] && ! launchctl print system/com.ackwrap.service >/dev/null 2>&1; then
      launchctl bootstrap system /Library/LaunchDaemons/com.ackwrap.service.plist || :
    fi
  fi
  rm -f "$package" "$lock" "$script"
  if [ "$status" -eq 0 ] && [ -n "$panel_users" ]; then
    if ! reopen_linux_panels "$panel_users"; then
      stamp "Could not reopen the Ackwrap panel. Open it from the application menu."
    fi
  fi
  if [ "$(uname -s)" = Darwin ]; then
    launchctl remove "com.ackwrap.$(basename "$script" .sh)" || :
  fi
  exit "$status"
}

exec >>"$log" 2>&1
trap finish EXIT
stamp "Installation script started"
sleep 2
if [ "$(uname -s)" = Linux ]; then
  # Older target packages only restart the service. Take ownership of the
  # relaunch here so the panel starts after the update lock is removed.
  executable=/usr/lib/ackwrap/panel/ackwrap_desktop
  panel_users=$(linux_panel_users)
  if [ -n "$panel_users" ]; then export ACKWRAP_UPDATER_REOPENS_PANEL=1; fi
fi
"$@" >/dev/null 2>&1
