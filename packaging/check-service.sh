#!/bin/sh
set -eu
backend=$1
expected=$2
for attempt in $(seq 1 30); do
  token=$(sudo "$backend" service-token 2>/dev/null) || token=
  if [ -n "$token" ] && curl --fail --silent --max-time 2 \
    --header "Authorization: Bearer $token" \
    'http://127.0.0.1:18080/api/v1/app/update/status' |
    jq -e --arg version "$expected" '.current_version == $version' >/dev/null; then
    exit 0
  fi
  sleep 1
done
echo "The Ackwrap system service did not report version $expected" >&2
exit 1
