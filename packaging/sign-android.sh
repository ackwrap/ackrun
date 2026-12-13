#!/usr/bin/env bash
set -euo pipefail
umask 077

tools="${ANDROID_HOME:?}/build-tools/36.0.0"
work="$(mktemp -d)"
trap 'rm -f "$work/signing.p12"; rmdir "$work"' EXIT
store="$work/signing.p12"
case "${1:-}" in
  test)
    export ANDROID_KEYSTORE_PASSWORD=android
    keytool -genkeypair -noprompt -storetype PKCS12 -keystore "$store" \
      -storepass:env ANDROID_KEYSTORE_PASSWORD -alias ackwrap-release \
      -keyalg RSA -keysize 2048 -validity 30 -dname 'CN=Ackwrap CI test'
    ;;
  release)
    : "${ANDROID_KEYSTORE_PASSWORD:?Missing Android signing password}"
    printf '%s' "${ANDROID_KEYSTORE_BASE64:?Missing Android keystore}" | tr -d '[:space:]' | base64 --decode > "$store"
    unset ANDROID_KEYSTORE_BASE64
    ;;
  *)
    echo "Usage: $0 test|release" >&2
    exit 2
    ;;
esac

mkdir -p dist
for apk in "ackwrap_${VERSION:?}_android_"{webview,flutter}_{arm64-v8a,x86_64}_beta.apk; do
  "$tools/apksigner" sign --ks "$store" --ks-key-alias ackwrap-release \
    --ks-pass env:ANDROID_KEYSTORE_PASSWORD --key-pass env:ANDROID_KEYSTORE_PASSWORD \
    --out "dist/$apk" "unsigned/$apk"
  "$tools/apksigner" verify "dist/$apk"
  "$tools/zipalign" -c 4 "dist/$apk"
  echo "Verified $apk"
done
