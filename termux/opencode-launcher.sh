#!/data/data/com.termux/files/usr/bin/bash
# opencode launcher (Termux) — feeds the Android trust store to Bun's TLS.
#
# The compiled binary is self-contained (NEEDED: libc/libm/libdl only), but
# Bun's TLS stack trusts Linux-style CA paths (/etc/ssl/..., baked-in Mozilla
# bundle) that don't match Android. Android keeps its CAs in
# /system/etc/security/cacerts (+ /apex/com.android.conscrypt/cacerts, plus
# user-installed ones in /data/misc/user/0/cacerts-added), so TLS to hosts
# signed by those fails unless a proxy is used.
#
# Fix: NODE_EXTRA_CA_CERTS pointing at a bundle generated from the Android
# trust store. Bun appends (not replaces) its default trust store, so both
# Mozilla and Android roots are honored. The bundle is generated on-device by
# termux/fix-android-certs.sh or the package postinst — never shipped in the
# .deb, because /system is device-local.
set -euo pipefail

PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"
BUNDLE="$PREFIX/etc/tls/android-cacerts.pem"

if [ -r "$BUNDLE" ] && [ -z "${NODE_EXTRA_CA_CERTS:-}" ]; then
  export NODE_EXTRA_CA_CERTS="$BUNDLE"
fi

exec "$PREFIX/lib/opencode/opencode" "$@"
