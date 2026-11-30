#!/usr/bin/env bash
# توقيع APK بالمفتاح الثابت.  الاستخدام: sign.sh input.apk output.apk
set -euo pipefail
if [ -z "${KEYSTORE_BASE64:-}" ] || [ -z "${KS_PASS:-}" ] || [ -z "${KEY_ALIAS:-}" ]; then
  echo "::error::أسرار التوقيع غير موجودة. أضف KEYSTORE_BASE64 و KEYSTORE_PASSWORD و KEY_ALIAS في Settings > Secrets and variables > Actions"
  exit 1
fi
BT=$(ls -d "$ANDROID_HOME"/build-tools/* | sort -V | tail -1)
KS="${RUNNER_TEMP:-/tmp}/release.p12"
echo "$KEYSTORE_BASE64" | base64 -d > "$KS"
"$BT/zipalign" -p -f 4 "$1" "${RUNNER_TEMP:-/tmp}/aligned.apk"
"$BT/apksigner" sign --ks "$KS" --ks-type pkcs12 --ks-pass env:KS_PASS \
  --ks-key-alias "$KEY_ALIAS" --key-pass env:KS_PASS --out "$2" "${RUNNER_TEMP:-/tmp}/aligned.apk"
"$BT/apksigner" verify --print-certs "$2" | head -3
rm -f "$KS"
