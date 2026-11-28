#!/data/data/com.termux/files/usr/bin/bash
# deb-postinst.sh — runs after `dpkg -i opencode_*.deb` on Termux.
# Invoked by dpkg as the installing user (u0_aXXX), not root.
set -e

PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"

# Generate the TLS trust bundle from Android's own CA store so Bun's TLS
# stack (NODE_EXTRA_CA_CERTS, set by the launcher) trusts the same roots the
# device does — no proxy needed. Never fails the install: if /system is
# unreadable the launcher simply won't set the variable.
if ! bash "$PREFIX/lib/opencode/fix-android-certs.sh" >/dev/null 2>&1; then
  echo "warning: could not generate the Android CA bundle; TLS may need" >&2
  echo "         NODE_EXTRA_CA_CERTS set manually (rerun: opencode-fix-certs)" >&2
fi

echo ""
echo "opencode installed:"
echo "  Binary:   $PREFIX/lib/opencode/opencode"
echo "  Launcher: $PREFIX/bin/opencode (exports NODE_EXTRA_CA_CERTS)"
echo "  CA bundle: $PREFIX/etc/tls/android-cacerts.pem"
echo ""
echo "Regenerate the CA bundle later with: opencode-fix-certs"
