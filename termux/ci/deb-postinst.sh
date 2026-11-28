#!/data/data/com.termux/files/usr/bin/bash
# deb-postinst.sh — runs after `dpkg -i opencode_*.deb` on Termux.
# Invoked by dpkg as the installing user (u0_aXXX), not root.
set -e

PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"
LIB="$PREFIX/lib/opencode"

# 1. Android trust store -> PEM bundle (NODE_EXTRA_CA_CERTS, set by the
#    launcher). Makes TLS work without a proxy. Never fails the install: if
#    /system is unreadable the launcher simply will not set the variable.
if ! bash "$LIB/fix-android-certs.sh" >/dev/null 2>&1; then
  echo "warning: could not generate the Android CA bundle; TLS may need" >&2
  echo "         NODE_EXTRA_CA_CERTS set manually (rerun: opencode-fix-certs)" >&2
fi

# 2. DNS: bionic ships no /etc/resolv.conf. Only write one when it is
#    missing, so an existing (user or carrier) configuration is preserved.
if [ ! -s "$PREFIX/etc/resolv.conf" ] && [ -x "$LIB/fix-termux-dns.sh" ]; then
  bash "$LIB/fix-termux-dns.sh" >/dev/null 2>&1 ||
    echo "note: no public resolver answered; DNS config left untouched" >&2
fi

# 3. ICU 78 runtime ships inside this package (lib/opencode/lib) and the
#    launcher puts it on LD_LIBRARY_PATH, so nothing else to install.

echo ""
echo "opencode installed:"
echo "  Binary:    $LIB/opencode"
echo "  Launcher:  $PREFIX/bin/opencode"
echo "  CA bundle: $PREFIX/etc/tls/android-cacerts.pem"
if [ -d "$LIB/lib" ]; then
  echo "  ICU 78:    $LIB/lib ($(ls "$LIB/lib" | wc -l) libs, bundled)"
fi
if [ -s "$PREFIX/etc/resolv.conf" ]; then
  echo "  DNS:       $PREFIX/etc/resolv.conf"
fi
echo ""
echo "Regenerate later with: opencode-fix-certs"
