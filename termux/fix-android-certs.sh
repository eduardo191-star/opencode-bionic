#!/data/data/com.termux/files/usr/bin/bash
# fix-android-certs.sh — build a PEM bundle from Android's trust store.
#
# Android keeps its root CAs in /system/etc/security/cacerts plus
# /apex/com.android.conscrypt/cacerts (the Conscrypt APEX, newer Androids),
# and user-installed roots in /data/misc/user/0/cacerts-added. All three use
# PEM-encoded files (Android 7+ ships real PEM, no DER conversion needed).
#
# Bun trusts a baked-in Mozilla bundle plus NODE_EXTRA_CA_CERTS (append
# semantics), so pointing NODE_EXTRA_CA_CERTS at this bundle makes TLS work
# against any CA the device itself trusts — no proxy needed.
#
# The bundle is regenerated on install (postinst) and on demand; it is never
# shipped inside the .deb because /system content is device-local.
set -euo pipefail

PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"
OUT="${1:-$PREFIX/etc/tls/android-cacerts.pem}"

DIRS=(
  "/system/etc/security/cacerts"
  "/apex/com.android.conscrypt/cacerts"
  "/data/misc/user/0/cacerts-added"
)

count=0
: > "$OUT.tmp"
for d in "${DIRS[@]}"; do
  [ -d "$d" ] || continue
  for f in "$d"/*; do
    [ -f "$f" ] || continue
    if grep -q "BEGIN CERTIFICATE" "$f" 2>/dev/null; then
      cat "$f" >> "$OUT.tmp"
      count=$((count + 1))
    fi
  done
done

if [ "$count" -eq 0 ]; then
  echo "error: no CA certificates found in ${DIRS[*]}" >&2
  rm -f "$OUT.tmp"
  exit 1
fi

mkdir -p "$(dirname "$OUT")"
mv "$OUT.tmp" "$OUT"
chmod 0644 "$OUT"
echo "android-cacerts: wrote $count certificate(s) to $OUT"
