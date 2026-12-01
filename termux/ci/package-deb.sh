#!/usr/bin/env bash
# Package a built opencode binary as a Termux .deb.
#
# Layout follows Termux conventions:
#   Architecture: aarch64
#   Install path: data/data/com.termux/files/usr/bin/opencode
#   No Depends: the binary is a bun-compile output, statically self-contained
#               except for the Bionic dynamic linker (present on every Termux
#               device by definition).
#
# Usage:
#   package-deb.sh <binary> <version> <outdir>
#     <binary>   path to the built opencode binary
#     <version>  e.g. "1.18.2"
#     <outdir>   dir to write opencode_${version}_aarch64.deb into
#
# Requires: dpkg-deb on PATH (already present on ubuntu-24.04-arm runners).

set -euo pipefail

usage() {
  echo "usage: $0 <binary> <version> <outdir>" >&2
  exit 2
}

BIN="${1:-}"
VERSION="${2:-}"
OUTDIR="${3:-}"
# Optional 4th arg: dir with ICU 78 Bionic libs (from ci/build-icu78.sh) to
# embed under lib/opencode/lib — the install then carries its own ICU runtime.
LIBS_DIR="${4:-}"
# Optional 5th arg: the opencode-pty daemon to embed under
# lib/opencode/bin. Passing it explicitly matters: the daemon is built and
# downloaded into dist/, not next to the opencode binary, so searching
# `dirname $BIN` silently found nothing and released a .deb without the
# daemon (v2.4.2 shipped that way).
PTYD_EXPLICIT="${5:-}"
[ -z "$BIN" ] || [ -z "$VERSION" ] || [ -z "$OUTDIR" ] && usage
[ -f "$BIN" ] || { echo "error: $BIN not found" >&2; exit 1; }
command -v dpkg-deb >/dev/null || { echo "error: dpkg-deb not on PATH" >&2; exit 1; }

ARCH="aarch64"
PKG="opencode"
# Force a sane umask — some runners (and Termux locally) default to 077,
# which makes dpkg-deb reject DEBIAN/ for being mode 0700.
umask 0022
STAGE="$(mktemp -d)"
chmod 0755 "$STAGE"
trap 'rm -rf "$STAGE"' EXIT

# Termux install prefix, relative to the deb root.
INSTALL_PREFIX="data/data/com.termux/files/usr"
mkdir -p "$STAGE/$INSTALL_PREFIX/bin" "$STAGE/$INSTALL_PREFIX/lib/opencode"

# The compiled binary goes to lib/opencode; $PREFIX/bin/opencode is the
# launcher, which exports NODE_EXTRA_CA_CERTS (Android CA bundle) before
# exec'ing it — that is what makes TLS work without a proxy.
cp "$BIN" "$STAGE/$INSTALL_PREFIX/lib/opencode/opencode"
chmod 0755 "$STAGE/$INSTALL_PREFIX/lib/opencode/opencode"

KIT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$STAGE/DEBIAN"
install -m 0755 "$KIT_DIR/opencode-launcher.sh" "$STAGE/$INSTALL_PREFIX/bin/opencode"
install -m 0755 "$KIT_DIR/fix-android-certs.sh" "$STAGE/$INSTALL_PREFIX/lib/opencode/fix-android-certs.sh"
install -m 0755 "$KIT_DIR/fix-termux-dns.sh" "$STAGE/$INSTALL_PREFIX/lib/opencode/fix-termux-dns.sh"
ln -sf fix-android-certs.sh "$STAGE/$INSTALL_PREFIX/lib/opencode/opencode-fix-certs"
ln -sf fix-termux-dns.sh "$STAGE/$INSTALL_PREFIX/lib/opencode/opencode-fix-dns"
install -m 0755 "$KIT_DIR/ci/deb-postinst.sh" "$STAGE/DEBIAN/postinst"

# Embed the ICU 78 Bionic runtime (built by ci/build-icu78.sh in CI) so the
# install is self-contained: stock Termux bun links libicui18n.so.78, which no
# repository carries. The launcher adds this dir to LD_LIBRARY_PATH.
if [ -n "$LIBS_DIR" ]; then
  [ -d "$LIBS_DIR" ] || { echo "error: LIBS_DIR '$LIBS_DIR' is not a directory" >&2; exit 1; }
  mkdir -p "$STAGE/$INSTALL_PREFIX/lib/opencode/lib"
  cp -a "$LIBS_DIR/." "$STAGE/$INSTALL_PREFIX/lib/opencode/lib/"
  # cp -a preserves the builder's umask; dpkg-deb rejects files the installing
  # user can't read (libicudata is ~30 MB, must be world-readable 0644) and the
  # dynamic linker needs +x on every path component to traverse the dir.
  chmod 0755 "$STAGE/$INSTALL_PREFIX/lib/opencode/lib"
  chmod 0644 "$STAGE/$INSTALL_PREFIX/lib/opencode/lib/"*
  echo "→ embedded ICU libs: $(ls "$STAGE/$INSTALL_PREFIX/lib/opencode/lib" | tr '\n' ' ')"
fi

# Ship the pty daemon binary where the launcher's PATH prepends to: older
# builds resolve it from $PATH and log "Executable not found in $PATH:
# opencode-pty", falling back to slow spawn-per-command shells.
#
# Prefer the explicit path; fall back to a search next to the binary for
# callers that still rely on the old layout.
PTYD_SRC="$PTYD_EXPLICIT"
if [ -z "$PTYD_SRC" ] || [ ! -f "$PTYD_SRC" ]; then
  PTYD_SRC="$(find "$(dirname "$BIN")" -name 'opencode-pty*' -type f 2>/dev/null | head -1 || true)"
fi
if [ -n "$PTYD_SRC" ] && [ -f "$PTYD_SRC" ]; then
  mkdir -p "$STAGE/$INSTALL_PREFIX/lib/opencode/bin"
  cp "$PTYD_SRC" "$STAGE/$INSTALL_PREFIX/lib/opencode/bin/opencode-pty"
  chmod 0755 "$STAGE/$INSTALL_PREFIX/lib/opencode/bin/opencode-pty"
  echo "→ embedded pty daemon: $PTYD_SRC"
else
  echo "warning: no opencode-pty daemon to embed; the install will rely on PATH" >&2
fi

# Installed-Size is in KiB, rounded up. dpkg uses this only for UX; be
# approximate but not wildly wrong.
SIZE_KB=$(( ( $(stat -c%s "$BIN") + 1023 ) / 1024 ))
# Search tools (glob/grep) and every exploring subagent shell out to ripgrep.
# Termux ships it as `ripgrep` (Bionic aarch64); without this dependency a
# clean install throws "unsupported platform for ripgrep: arm64-android".
# Debian control files have no comment syntax, so this note stays out here.
cat > "$STAGE/DEBIAN/control" <<EOF
Package: $PKG
Version: $VERSION
Architecture: $ARCH
Depends: ripgrep
Maintainer: opencode-bionic <noreply@github.com>
Installed-Size: $SIZE_KB
Section: devel
Priority: optional
Homepage: https://github.com/eduardo191-star/opencode-bionic
Description: AI-powered development tool, Termux/Bionic native build
 opencode compiled with a bun-termux runtime so it runs natively on
 Android/Termux (aarch64) without a glibc shim.
EOF

mkdir -p "$OUTDIR"
DEB="$OUTDIR/${PKG}_${VERSION}_${ARCH}.deb"
# Pin the compressor to xz. Never rely on the builder's default: Ubuntu patches
# dpkg to default to zstd (Debian upstream still defaults to xz), so building on
# an ubuntu-* runner silently emits control.tar.zst + data.tar.zst. dpkg only
# handles zstd internally if it was built against libzstd, and otherwise shells
# out to a `zstd` binary that no Termux bootstrap ships — so on a device with an
# older dpkg the install dies with:
#   unable to execute decompressing archive ... member "control.tar" (zstd):
#   No such file or directory
# xz is the widest intersection: Termux's own repository shipped xz debs for
# years, so any dpkg old enough to be a problem still decompresses it, and
# every Termux dpkg links liblzma. Level is left at dpkg's default on purpose —
# -z9/-Sextreme would shrink the deb but inflate the decompression dictionary,
# which is a bad trade on a low-RAM phone.
dpkg-deb -Zxz --build --root-owner-group "$STAGE" "$DEB" >/dev/null
echo "$DEB"
