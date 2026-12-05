#!/bin/sh
set -eu
backend=$1
expected=$2
case "$(uname -s)" in
  Linux) socket=/run/ackwrap-panel/management.sock ;;
  Darwin) socket=/Library/Ackwrap/PanelConnections/management.sock ;;
  *) echo 'The managed panel socket is only available on Linux and macOS' >&2; exit 1 ;;
esac
url='http://127.0.0.1:18080/api/v1/app/update/status'
for attempt in $(seq 1 30); do
  token=$(sudo "$backend" service-token 2>/dev/null) || token=
  if [ -n "$token" ] && curl --noproxy '*' --fail --silent --max-time 2 \
    --unix-socket "$socket" \
    --header "Authorization: Bearer $token" \
    "$url" |
    jq -e --arg version "$expected" '.current_version == $version' >/dev/null &&
    [ "$(curl --noproxy '*' --silent --output /dev/null --write-out '%{http_code}' \
      --unix-socket "$socket" --max-time 2 "$url")" = 401 ]; then
    exit 0
  fi
  sleep 1
done
echo "The Ackwrap system service did not report version $expected over the protected panel socket" >&2
exit 1
