#!/data/data/com.termux/files/usr/bin/bash
# build-icu78.sh — compile ICU4C 78.x for Bionic aarch64 and package a .deb.
#
# Why: Termux's stock `bun` package links libicui18n.so.78 / libicuuc.so.78,
# but termux-main only ships ICU 79 (soname bump, ABI-incompatible) and no
# repository carries ICU 78 anymore. The pinned bun-termux build is
# self-contained, but anyone running the stock bun (e.g. rebuilds on-device)
# hits:  CANNOT LINK EXECUTABLE "bun": library "libicui18n.so.78" not found.
#
# Runs inside termux/termux-docker:aarch64 (CI, via .github/workflows/icu78.yml)
# AND directly on a Termux device — same layout either way.
#
# Env:
#   ICU_VERSION  ICU release to build (default: 78.1, sha512-pinned below;
#                also pinned in versions.json under icu78)
#   ICU_OUT      output dir for the .deb (default: ./dist)
#
# Output: $ICU_OUT/libicu78_<version>_aarch64.deb
#   Ships ONLY the versioned sonames (libicu{data,uc,i18n,tu}.so.78*) so it
#   coexists with termux-main's libicu 79 — no unversioned symlinks, no
#   headers, no tools (those would conflict with libicu / icu-devtools).

set -euo pipefail

PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"

# termux-docker drops inherited environment variables, so the CI job cannot
# forward ICU_VERSION/ICU_OUT with docker -e. It writes them to a file on the
# writable /out mount instead; source it when present.
if [ -r /out/build-env.sh ]; then
  # shellcheck disable=SC1091
  . /out/build-env.sh
fi

ICU_VERSION="${ICU_VERSION:-78.1}"
ICU_SHA512_DEFAULT="c366398fdb50afc6355a8c45ed1d68a18eaa5f07a5d1c4555becbcfb9d4073e65ebe1e9caf24b93779b11b36cd813c98dd59e4b19f008851f25c7262811c112d"

# /workspace is read-only for the container user, so default the artifact
# directory to the writable /out mount when it exists.
if [ -z "${ICU_OUT:-}" ]; then
  if [ -d /out ] && [ -w /out ]; then ICU_OUT=/out; else ICU_OUT="$PWD/dist"; fi
fi
JOBS="$(nproc 2>/dev/null || echo 4)"

# Prefer the pin from versions.json (repo single source of truth) when the
# env didn't force one and the file is reachable (CI mounts the repo at
# /workspace; on-device the script usually runs from the repo checkout).
if [ "${ICU_VERSION_SET_BY_ENV:-0}" != "1" ]; then
  for cand in /workspace/versions.json "$PWD/versions.json" "$PWD/../versions.json"; do
    if [ -f "$cand" ] && command -v python3 >/dev/null 2>&1; then
      V="$(python3 -c "import json,sys;d=json.load(open(sys.argv[1])).get('icu78',{});print(d.get('version',''))" "$cand" 2>/dev/null || true)"
      S="$(python3 -c "import json,sys;d=json.load(open(sys.argv[1])).get('icu78',{});print(d.get('sha512',''))" "$cand" 2>/dev/null || true)"
      if [ -n "$V" ]; then ICU_VERSION="$V"; fi
      if [ -n "$S" ]; then ICU_SHA512_DEFAULT="$S"; fi
      break
    fi
  done
fi

echo "=== build-icu78: ICU $ICU_VERSION for Bionic aarch64 (jobs=$JOBS) ==="

# termux/termux-docker:aarch64 is a bare bootstrap: no compiler, no autotools.
# Install what ICU's configure needs before checking for it.
need() { command -v "$1" >/dev/null 2>&1; }
MISSING=()
for tool in clang clang++ make patch curl python3 sha512sum; do
  need "$tool" || MISSING+=("$tool")
done
if [ ${#MISSING[@]} -gt 0 ]; then
  echo "→ installing build deps (missing: ${MISSING[*]})"
  PKGS="clang make patch curl python"
  ( apt update -y && apt install -y $PKGS ) >/dev/null 2>&1 || ( pkg update -y && pkg install -y $PKGS ) >/dev/null 2>&1 || {
    echo "error: could not install build deps: $PKGS" >&2
    exit 1
  }
fi

for tool in clang clang++ make patch curl python3; do
  need "$tool" || { echo "error: $tool still missing after install" >&2; exit 1; }
done

WORK="$(mktemp -d "$PREFIX/tmp/icu78.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

# --- fetch + verify ---------------------------------------------------------
URL="https://github.com/unicode-org/icu/releases/download/release-${ICU_VERSION}/icu4c-${ICU_VERSION}-sources.tgz"
echo "→ downloading $URL"
curl -fsSL --retry 3 --connect-timeout 15 --max-time 600 -o "$WORK/icu.tgz" "$URL"

echo "$ICU_SHA512_DEFAULT  icu.tgz" > "$WORK/sha512"
( cd "$WORK" && sha512sum -c sha512 ) || {
  echo "error: sha512 mismatch for icu4c-${ICU_VERSION}-sources.tgz" >&2
  exit 1
}

tar xzf "$WORK/icu.tgz" -C "$WORK"
SRC="$WORK/icu/source"
[ -d "$SRC" ] || { echo "error: icu/source not found after extract" >&2; exit 1; }

# --- Android TZ patch (same as termux-packages' libicu) ----------------------
# Prefer $TZ over the Android system property so TZ set by Termux wins.
PATCH=""
# Kept outside termux/patches/ on purpose: those are applied to the opencode
# tree by apply-patches.sh, while this one patches ICU sources.
for cand in /workspace/termux/icu/icu78-android-tz.patch \
            "$PWD/termux/icu/icu78-android-tz.patch" \
            "$PWD/../termux/icu/icu78-android-tz.patch"; do
  [ -f "$cand" ] && PATCH="$cand" && break
done
if [ -n "$PATCH" ]; then
  echo "→ applying $(basename "$PATCH")"
  # Diff paths are a/source/... b/source/... — patch must run from the ICU
  # root, not from icu/source.
  ( cd "$WORK/icu" && patch -p1 --forward < "$PATCH" )
else
  echo "→ WARNING: icu78-android-tz.patch not found; building unpatched"
fi

# --- configure + build (native: the container/runner is aarch64) -------------
cd "$SRC"
echo "→ configure"
# ICU's configure and its helper scripts carry `#!/bin/sh`, which does not exist
# in the Termux container (Termux has no /bin at all). Run the script through
# bash and point autoconf's CONFIG_SHELL at it, so the sub-scripts it spawns
# (config.guess, config.sub, ...) use the same interpreter.
SH_BIN="$(command -v bash || echo "$PREFIX/bin/bash")"
[ -x "$SH_BIN" ] || { echo "error: no usable shell (bash) found" >&2; exit 1; }
CC=clang CXX=clang++ \
CFLAGS="-O2 -fPIC" CXXFLAGS="-O2 -fPIC" \
CONFIG_SHELL="$SH_BIN" \
"$SH_BIN" ./configure \
  --prefix="$PREFIX" \
  --disable-samples \
  --disable-tests \
  --disable-extras \
  > "$WORK/configure.log" 2>&1 || { tail -40 "$WORK/configure.log" >&2; exit 1; }

echo "→ make -j$JOBS (this is the long part)"
make -j"$JOBS" > "$WORK/make.log" 2>&1 || { tail -60 "$WORK/make.log" >&2; exit 1; }

STAGE="$WORK/stage"
make install DESTDIR="$STAGE" > "$WORK/install.log" 2>&1 || { tail -40 "$WORK/install.log" >&2; exit 1; }

# --- prune to versioned sonames only ----------------------------------------
LIBDIR="$STAGE/data/data/com.termux/files/usr/lib"
[ -d "$LIBDIR" ] || { echo "error: staged lib dir missing" >&2; exit 1; }
mkdir -p "$WORK/pkg/lib"
for f in libicudata libicuuc libicui18n libicutu; do
  found=0
  for f2 in "$LIBDIR"/$f.so.${ICU_VERSION%%.*}*; do
    [ -e "$f2" ] || continue
    case "$(basename "$f2")" in
      *.so|*.so.[0-9]*) ;; # versioned only
    esac
    cp -a "$f2" "$WORK/pkg/lib/"
    found=1
  done
  [ "$found" = "1" ] || { echo "error: $f.so.${ICU_VERSION%%.*} not produced" >&2; exit 1; }
done
ls -la "$WORK/pkg/lib"

# Sanity: produced libs are aarch64 ELF (container ships no readelf).
for so in "$WORK/pkg/lib"/*.so.*; do
  python3 - "$so" <<'PYELF'
import struct, sys
h = open(sys.argv[1], "rb").read(20)
assert h[:4] == b"\x7fELF", "not an ELF"
assert h[4] == 2, "not 64-bit"
assert h[5] == 1, "not little-endian"
assert struct.unpack_from("<H", h, 18)[0] == 183, "not AArch64"
PYELF
done
echo "→ ELF check passed (aarch64)"

# --- package .deb ------------------------------------------------------------
PKG_ROOT="$WORK/deb"
mkdir -p "$PKG_ROOT/DEBIAN" "$PKG_ROOT/data/data/com.termux/files/usr"
cp -a "$WORK/pkg/lib" "$PKG_ROOT/data/data/com.termux/files/usr/"
SIZE_KB="$(( ( $(du -sk "$WORK/pkg" | cut -f1) + 1023 ) / 1024 ))"
cat > "$PKG_ROOT/DEBIAN/control" <<CONTROL
Package: libicu78
Version: $ICU_VERSION
Architecture: aarch64
Maintainer: opencode-bionic <noreply@github.com>
Installed-Size: $SIZE_KB
Depends: libc++
Section: libs
Priority: optional
Description: ICU4C $ICU_VERSION runtime libraries for Bionic (Termux)
 ICU 78 compiled against Bionic for aarch64, shipping only the versioned
 sonames (.so.78) so it coexists with termux-main's libicu 79. Termux's
 stock bun package links libicui18n.so.78 / libicuuc.so.78, which no
 repository carries anymore.
CONTROL
chmod 0755 "$PKG_ROOT" "$PKG_ROOT/DEBIAN"

mkdir -p "$ICU_OUT"
DEB="$ICU_OUT/libicu78_${ICU_VERSION}_aarch64.deb"
dpkg-deb -Zxz --build --root-owner-group "$PKG_ROOT" "$DEB" >/dev/null
echo "→ built $DEB"
sha256sum "$DEB"

# Also drop the raw versioned libs next to the .deb: the opencode packaging
# step (package-deb.sh LIBS_DIR) embeds them into the opencode .deb, so an
# opencode install carries its own ICU 78 runtime without a separate package.
LIBS_OUT="$ICU_OUT/libicu78-libs"
mkdir -p "$LIBS_OUT"
cp -a "$WORK/pkg/lib/." "$LIBS_OUT/"
echo "→ raw libs: $LIBS_OUT"
ls -la "$LIBS_OUT"
