#!/bin/sh
set -eu
script=$0
package=$1
log=$2
result=$3
lock=$4
shift 4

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
  if [ "$(uname -s)" = Darwin ]; then
    launchctl remove "com.ackwrap.$(basename "$script" .sh)" || :
  fi
  exit "$status"
}

exec >>"$log" 2>&1
trap finish EXIT
stamp "Installation script started"
sleep 2
"$@" >/dev/null 2>&1
