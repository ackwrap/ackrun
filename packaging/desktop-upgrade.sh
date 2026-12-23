# Embedded into the incoming installer hooks. The previous package may have
# no upgrade helpers and the target payload may not have been unpacked yet.
case "$package_format" in
  pkg)
    backup=/Library/Ackwrap/.upgrade
    backend=/Library/Ackwrap/ackwrap
    panel=/Applications/Ackwrap.app
    executable=$panel/Contents/MacOS/Ackwrap
    unit=/Library/LaunchDaemons/com.ackwrap.service.plist
    with_package_files() { "$1" "$backend" "$panel" "$unit"; }
    ;;
  deb|rpm)
    backup=/var/lib/ackwrap-upgrade
    backend=/usr/bin/ackwrap
    panel=/usr/lib/ackwrap/panel
    executable=$panel/ackwrap_desktop
    unit=/usr/lib/systemd/system/ackwrap.service
    with_package_files() {
      "$1" "$backend" "$panel" "$unit" /usr/lib/ackwrap/setup-panel-access \
        /usr/lib/ackwrap/package-format /usr/share/applications/com.ackwrap.ackwrap_desktop.desktop
    }
    ;;
esac

# Match the installed binary only, including tray-only processes. Don't use
# killall: a developer build or another user's portable copy can have the same name.
panel_pids() {
  if [ "$package_format" = pkg ]; then
    ps -ax -o pid=,comm= | awk -v image="$executable" '$2 == image {print $1}'
  else
    linux_panel_pids
  fi
}

close_panels() {
  [ -f "$executable" ] || return 0
  pids=$(panel_pids)
  for pid in $pids; do
    case "$pid" in ''|*[!0-9]*|0|1) return 1;; esac
    if [ "$package_format" != pkg ] && ! [ "/proc/$pid/exe" -ef "$executable" ]; then
      continue
    fi
    kill -TERM "$pid" 2>/dev/null || :
  done
  count=0
  while [ -n "$(panel_pids)" ]; do
    count=$((count + 1))
    if [ "$count" -gt 20 ]; then
      echo "Quit the installed Ackwrap panel before retrying the update" >&2
      return 1
    fi
    sleep 1
  done
}

service_running() {
  if [ "$package_format" = pkg ]; then
    launchctl print system/com.ackwrap.service >/dev/null 2>&1
  else
    [ -d /run/systemd/system ] && systemctl is-active --quiet ackwrap.service
  fi
}

stop_old_service() {
  if [ "$package_format" = pkg ]; then
    if service_running; then launchctl bootout system/com.ackwrap.service; fi
  elif [ -d /run/systemd/system ]; then
    if [ "$package_format" = deb ]; then
      deb-systemd-invoke stop ackwrap.service
    else
      systemctl stop ackwrap.service
    fi
  fi
  if service_running; then
    echo "The previous Ackwrap service is still running" >&2
    return 1
  fi
}

save_files() {
  # Back up only package files. Never copy or replace the service state,
  # account grants, PanelConnections, or any user's application directory.
  for item do
    if [ -L "$item" ]; then
      echo "Refusing to upgrade a redirected path: $item" >&2
      exit 1
    fi
    if [ -e "$item" ]; then cp -pR "$item" "$backup/"; fi
  done
}

prepare_upgrade() {
  if [ -e "$backup" ] || [ -L "$backup" ]; then
    echo "An unfinished Ackwrap upgrade needs recovery. Previous files: $backup" >&2
    exit 1
  fi
  [ -f "$backend" ] || return 0
  echo "Upgrading Ackwrap closes the installed panel and SSH sessions and may briefly interrupt proxy traffic." >&2
  mkdir -m 700 "$backup"
  trap 'rm -rf "$backup"' EXIT
  with_package_files save_files
  # Manual upgrades and older updaters leave the relaunch to this package.
  if [ "$package_format" = pkg ]; then
    ps -ax -o uid=,comm= | awk -v image="$executable" '$1 ~ /^[1-9][0-9]*$/ && $2 == image {print $1}' |
      sort -u > "$backup/panel-users"
  elif [ "${ACKWRAP_UPDATER_REOPENS_PANEL:-}" != 1 ]; then
    linux_panel_users > "$backup/panel-users"
  fi
  close_panels
  if [ "$package_format" != pkg ] && [ -d /run/systemd/system ] &&
      [ "$(systemctl is-enabled ackwrap.service 2>/dev/null || :)" = disabled ]; then
    touch "$backup/disabled"
  fi
  touch "$backup/prepared-$package_format"
  if service_running; then
    touch "$backup/running"
    stop_old_service
  fi
  trap - EXIT
}

restore_files() {
  for item do
    name=${item##*/}
    if [ -e "$backup/$name" ]; then
      if [ -e "$item" ]; then mv "$item" "$backup/failed-$name"; fi
      mv "$backup/$name" "$item"
    fi
  done
}

upgrade_pending() {
  [ ! -L "$backup" ] && [ -f "$backup/prepared-$package_format" ] && [ -f "$backup/ackwrap" ]
}

restore_upgrade() {
  upgrade_pending || return 0
  echo "Restoring previous Ackwrap files from $backup" >&2
  if service_running; then stop_old_service; fi
  with_package_files restore_files
  if [ "$package_format" = pkg ]; then
    if [ -f "$backup/running" ]; then launchctl bootstrap system "$unit"; fi
  elif [ -d /run/systemd/system ]; then
    systemctl daemon-reload
    if [ -f "$backup/disabled" ]; then systemctl disable ackwrap.service; fi
    if [ -f "$backup/running" ]; then systemctl start ackwrap.service; fi
  fi
  rm -rf "$backup"
  echo "Previous Ackwrap files restored. Reinstall the package before retrying configuration." >&2
}

begin_configuration() {
  if upgrade_pending; then
    trap 'trap - EXIT; restore_upgrade; exit 1' EXIT
    if [ ! -x "$executable" ] || [ ! -x "$backend" ] || [ ! -f "$unit" ]; then
      echo "Incomplete Ackwrap installation" >&2
      exit 1
    fi
  fi
}

finish_configuration() {
  trap - EXIT
  if upgrade_pending; then rm -rf "$backup"; fi
}

linux_ready() {
  service_running && [ -S /run/ackwrap-panel/management.sock ] || return 1
  main_pid=$(systemctl show -p MainPID --value ackwrap.service) || return 1
  [ "$main_pid" -gt 1 ] && [ "/proc/$main_pid/exe" -ef "$backend" ]
}

configure_linux() {
  begin_configuration
  /usr/lib/ackwrap/setup-panel-access
  if [ "$package_format" = deb ]; then
    if [ -z "${2:-}" ]; then deb-systemd-helper enable ackwrap.service; fi
  elif ! upgrade_pending; then
    systemctl enable ackwrap.service
  fi
  if [ -d /run/systemd/system ]; then
    systemctl daemon-reload
    state=$(systemctl is-enabled ackwrap.service 2>/dev/null || :)
    if [ "$state" = disabled ]; then systemctl enable ackwrap.service; fi
    if [ "$package_format" = deb ]; then
      deb-systemd-invoke start ackwrap.service
    else
      systemctl start ackwrap.service
    fi
    # Type=simple can be active before the management socket exists.
    count=0
    until linux_ready; do
      count=$((count + 1))
      if [ "$count" -gt 30 ]; then
        echo "The Ackwrap service did not publish the management socket" >&2
        exit 1
      fi
      sleep 1
    done
    if upgrade_pending && [ -s "$backup/panel-users" ]; then
      reopen_linux_panels "$(cat "$backup/panel-users")" ||
        echo "Could not reopen the Ackwrap panel. Open it from the application menu." >&2
    fi
  fi
  finish_configuration
}
