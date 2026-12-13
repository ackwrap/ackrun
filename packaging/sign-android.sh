#!/usr/bin/env bash
set -euo pipefail
umask 077

tools="${ANDROID_HOME:?}/build-tools/36.0.0"
signer=("$tools/apksigner")
if [[ ! -f "$tools/apksigner" && -f "$tools/lib/apksigner.jar" ]]; then
  signer=(java -jar "$tools/lib/apksigner.jar")
fi
work="$(mktemp -d)"
trap 'rm -f "$work/signing.p12"; rmdir "$work"' EXIT
store="$work/signing.p12"
alias_name=ackwrap-release
case "${1:-}" in
  test)
    export ANDROID_KEYSTORE_PASSWORD=android
    alias_name=ackwrap-test
    if [[ "${GITHUB_ACTIONS:-}" != true ]]; then
      repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
      store="$repo/mobile/android/.test-signing/ackwrap-test.p12"
      mkdir -p "$(dirname "$store")"
    fi
    if [[ ! -e "$store" && ! -L "$store" ]]; then
      keytool -genkeypair -noprompt -storetype PKCS12 -keystore "$work/signing.p12" \
        -storepass:env ANDROID_KEYSTORE_PASSWORD -alias "$alias_name" \
        -keyalg RSA -keysize 2048 -validity 10000 -dname 'CN=Ackwrap Android test'
      if [[ "$store" != "$work/signing.p12" ]]; then
        mv -n "$work/signing.p12" "$store"
      fi
    fi
    # A damaged or unexpected keystore must not silently change the app identity.
    keytool -list -keystore "$store" -alias "$alias_name" \
      -storepass:env ANDROID_KEYSTORE_PASSWORD >/dev/null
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
  "${signer[@]}" sign --ks "$store" --ks-key-alias "$alias_name" \
    --ks-pass env:ANDROID_KEYSTORE_PASSWORD --key-pass env:ANDROID_KEYSTORE_PASSWORD \
    --out "dist/$apk" "unsigned/$apk"
  "${signer[@]}" verify "dist/$apk"
  "$tools/zipalign" -c 4 "dist/$apk"
  echo "Verified $apk"
done
