#!/data/data/com.termux/files/usr/bin/bash
# Install a compiled opencode binary into $PREFIX.

set -euo pipefail

GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
NC='\033[0m'

ok()   { echo -e "  ${GREEN}[OK]${NC}   $*"; }
fail() { echo -e "  ${RED}[FAIL]${NC} $*"; exit 1; }
warn() { echo -e "  ${YELLOW}[WARN]${NC} $*"; }

OPENCODE_ROOT="${OPENCODE_ROOT:-$(pwd)}"
# This script lives in the kit's termux/ dir; the launcher and cert fix ship
# from there (independent of where the build tree is).
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [ -z "${PREFIX:-}" ]; then
  fail "PREFIX not set. This script must run inside Termux."
fi

BINARY="$OPENCODE_ROOT/packages/cli/dist/cli-linux-arm64/bin/opencode"

if [ ! -f "$BINARY" ]; then
  fail "Binary not found at $BINARY — run: bash termux/build-opencode-termux.sh"
fi

echo "=========================================="
echo "Installing opencode binary"
echo "=========================================="
echo "  Binary:   $BINARY"
echo "  Target:   $PREFIX/lib/opencode/opencode"
echo "  Symlink:  $PREFIX/bin/opencode"
echo "=========================================="

echo ""
echo "=== Step 1: Copy binary ==="
KIT_DIR="$SCRIPT_DIR"
mkdir -p "$PREFIX/lib/opencode"
cp "$BINARY" "$PREFIX/lib/opencode/opencode"
chmod 755 "$PREFIX/lib/opencode/opencode"
ok "Binary copied to $PREFIX/lib/opencode/opencode"

echo ""
echo "=== Step 2: Launcher + Android CA bundle ==="
# The launcher exports NODE_EXTRA_CA_CERTS (Android trust store) before
# exec'ing the binary, so TLS works without a proxy.
install -m 0755 "$KIT_DIR/opencode-launcher.sh" "$PREFIX/bin/opencode"
install -m 0755 "$KIT_DIR/fix-android-certs.sh" "$PREFIX/lib/opencode/fix-android-certs.sh"
ln -sf fix-android-certs.sh "$PREFIX/lib/opencode/opencode-fix-certs"
ok "Launcher installed at $PREFIX/bin/opencode"
if bash "$PREFIX/lib/opencode/fix-android-certs.sh"; then
  ok "Android CA bundle generated"
else
  warn "Could not generate the Android CA bundle; TLS may need NODE_EXTRA_CA_CERTS set manually"
fi

echo ""
echo "=== Step 3: Verify install ==="
VERSION_OUTPUT=$("$PREFIX/bin/opencode" --version 2>&1) || true
if [ -n "$VERSION_OUTPUT" ]; then
  ok "opencode --version: $VERSION_OUTPUT"
else
  warn "opencode --version produced no output (may need debugging)"
fi

echo ""
echo "=========================================="
echo "Install complete!"
echo "=========================================="
echo ""
INSTALLED_SIZE=$(du -h "$PREFIX/lib/opencode/opencode" 2>/dev/null | cut -f1 || echo "?")
echo "Binary:  $PREFIX/lib/opencode/opencode ($INSTALLED_SIZE)"
echo "Symlink: $PREFIX/bin/opencode -> $PREFIX/lib/opencode/opencode"
echo ""
echo "Now you can run opencode from anywhere:"
echo "  opencode"
echo "  opencode --version"
echo "  opencode run 'hello world'"
