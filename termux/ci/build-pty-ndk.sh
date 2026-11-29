#!/usr/bin/env bash
# Builds the opencode PTY daemon (packages/process-daemon) for Android/Bionic
# aarch64 on a NORMAL Linux runner, cross-compiling with the Android NDK.
#
# Why cross-compile instead of building inside termux-docker:
# termux-docker's aarch64 image has no Bionic sysroot that zig understands, so
# `zig build` could never resolve -lc/-lm/-ldl for the target and every
# attempt died with "ld.lld: unable to find library -lm". The NDK ships a real
# sysroot (usr/lib/aarch64-linux-android/<api>/ with crtbegin_dynamic.o,
# libc.so, libm.so, libdl.so and the Bionic headers), which is the layout zig
# expects for --libc, so the link resolves normally.
#
# The NDK only publishes linux-x86_64 host prebuilts, so this must run on an
# x86_64 runner (it cross-compiles to aarch64).
#
# Env inputs:
#   OPENCODE_VERSION       upstream tag to build against (default: versions.json)
#   OPENCODE_UPSTREAM_REF  commit/branch instead of the tag
#   PTY_VERSION            overrides the daemon crate version stamp
#   ANDROID_API            target API level (default 24)
#   NDK_VERSION            NDK release to download (default r28)
#   OUT_DIR                where the artifact is written (default ./dist)
#
# Output:
#   $OUT_DIR/opencode-pty          the aarch64 Bionic daemon
#   $OUT_DIR/opencode-pty.sha256   its checksum
#   $OUT_DIR/pty-version.txt       version string that was built

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"

ANDROID_API="${ANDROID_API:-24}"
NDK_VERSION="${NDK_VERSION:-r28}"
OUT_DIR="${OUT_DIR:-$REPO_ROOT/dist}"
ZIG_VERSION=0.16.0
WORK="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/pty-build"
mkdir -p "$OUT_DIR"

log() { printf '→ %s\n' "$*" >&2; }

# --- zig 0.16.0 --------------------------------------------------------------
# Ghostty hard-requires 0.16.0 ("Your Zig version ... does not meet the
# required build version" otherwise).
ZIG_ROOT="$WORK/zig-$ZIG_VERSION"
if [ ! -x "$ZIG_ROOT/zig" ]; then
  log "installing zig $ZIG_VERSION"
  mkdir -p "$ZIG_ROOT"
  curl -fsSL --ipv4 --retry 5 --retry-all-errors --connect-timeout 20 \
    -o "$WORK/zig.tar.xz" \
    "https://ziglang.org/download/$ZIG_VERSION/zig-x86_64-linux-$ZIG_VERSION.tar.xz"
  tar -xJf "$WORK/zig.tar.xz" -C "$ZIG_ROOT" --strip-components=1
  rm -f "$WORK/zig.tar.xz"
fi
export PATH="$ZIG_ROOT:$PATH"
hash -r
test "$(zig version)" = "$ZIG_VERSION" || {
  echo "error: zig $(zig version) is not $ZIG_VERSION; ghostty will not configure" >&2
  exit 1
}

# --- Android NDK -------------------------------------------------------------
NDK_ROOT="$WORK/android-ndk-$NDK_VERSION"
if [ ! -d "$NDK_ROOT" ]; then
  log "downloading Android NDK $NDK_VERSION"
  # The .zip is ~700 MB; --ipv4 avoids stalls on hosts without a v6 route.
  curl -fsSL --ipv4 --retry 5 --retry-all-errors --connect-timeout 20 \
    -o "$WORK/ndk.zip" \
    "https://dl.google.com/android/repository/android-ndk-$NDK_VERSION-linux.zip"
  log "extracting NDK"
  unzip -q "$WORK/ndk.zip" -d "$WORK"
  rm -f "$WORK/ndk.zip"
fi

TOOLCHAIN="$NDK_ROOT/toolchains/llvm/prebuilt/linux-x86_64"
SYSROOT="$TOOLCHAIN/sysroot"
SYS_LIB="$SYSROOT/usr/lib/aarch64-linux-android"
# The NDK keeps a versioned directory per API level, and only that one holds
# crtbegin_dynamic.o plus the stub libc.so/libm.so/libdl.so for the level.
if [ -d "$SYS_LIB/$ANDROID_API" ]; then
  CRT_DIR="$SYS_LIB/$ANDROID_API"
else
  # Newer NDKs ship a single "latest" dir when no per-API split exists.
  CRT_DIR="$(ls -d "$SYS_LIB"/[0-9]* 2>/dev/null | sort -V | tail -1)"
fi
test -f "$CRT_DIR/crtbegin_dynamic.o" || {
  echo "error: no crtbegin_dynamic.o under $SYS_LIB" >&2
  ls -la "$SYS_LIB" >&2 || true
  exit 1
}

CC_BIN="$TOOLCHAIN/bin/aarch64-linux-android${ANDROID_API}-clang"
AR_BIN="$TOOLCHAIN/bin/llvm-ar"
test -x "$CC_BIN" || { echo "error: missing $CC_BIN" >&2; exit 1; }

# --- upstream source ---------------------------------------------------------
log "fetching anomalyco/opencode"
rm -rf "$WORK/src"
mkdir -p "$WORK/src"
VERSION="${OPENCODE_VERSION:-}"
if [ -z "$VERSION" ]; then
  VERSION="$(python3 -c \
    "import json;print(json.load(open('versions.json'))['opencode'])")"
fi
REF="${OPENCODE_UPSTREAM_REF:-}"

git_retry() {
  local attempt=1
  until "$@"; do
    if [ "$attempt" -ge 4 ]; then
      echo "error: git failed after $attempt attempts: $*" >&2
      return 1
    fi
    attempt=$((attempt + 1))
    echo "   git retry $attempt/4" >&2
    sleep $((attempt * 3))
  done
}

git -C "$WORK/src" init -q
git -C "$WORK/src" remote add origin https://github.com/anomalyco/opencode.git
if [ -n "$REF" ]; then
  git_retry git -C "$WORK/src" fetch -q --depth 1 origin "$REF"
  git -C "$WORK/src" checkout -q FETCH_HEAD
else
  git_retry git -C "$WORK/src" fetch -q --depth 1 origin "v${VERSION#v}"
  git -C "$WORK/src" checkout -q FETCH_HEAD
fi

DAEMON="$WORK/src/packages/process-daemon"
test -f "$DAEMON/Cargo.toml" || {
  echo "error: $DAEMON/Cargo.toml missing — upstream moved the crate" >&2
  exit 1
}

# --- patches -----------------------------------------------------------------
log "applying termux/pty-patches"
for patch_file in "$REPO_ROOT"/termux/pty-patches/*.patch; do
  log "  $(basename "$patch_file")"
  if ! patch -d "$DAEMON" -p1 --forward --batch -i "$patch_file"; then
    echo "error: $(basename "$patch_file") did not apply" >&2
    exit 1
  fi
done

# A patch that silently no-ops would ship a daemon that still uses /tmp and
# Android's mksh. Assert the code each patch must introduce.
python3 - "$DAEMON" <<'PYMARK'
import sys, pathlib
d = pathlib.Path(sys.argv[1])
checks = [
    ("build.rs", "OPENCODE_ZIG_API", 2),
    ("src/daemon/unix.rs", "socket_default_base", 3),
    ("src/service.rs", "apply_platform_env", 3),
    # Termux sizing: a patch that silently no-ops would ship desktop-sized
    # buffers again, which is paid per open terminal.
    ("src/service.rs", "REPLAY_CAPACITY: usize = 512 * 1024", 1),
    ("src/service.rs", "OUTPUT_BATCH_DELAY: Duration = Duration::from_millis(4)", 1),
]
bad = []
for name, needle, minimum in checks:
    n = (d / name).read_text().count(needle)
    print(f"   {name}: {needle} x{n} (need >= {minimum})")
    if n < minimum:
        bad.append(name)
if bad:
    sys.exit("error: patch markers missing in " + ", ".join(bad))
PYMARK

# --- zig libc paths file -----------------------------------------------------
# Zig ships no Bionic libc. Point it at the NDK sysroot: the crt objects and
# the stub libc.so/libm.so/libdl.so live there, which is what --libc needs.
#
# Zig does not turn the paths file into linker search paths, so -lc/-lm/-ldl
# would still fail. build.rs passes --search-prefix with this file's directory,
# and zig expands that to `-L <prefix>/lib`, so stage the stub libraries in a
# `lib/` subdirectory next to libc.txt.
LIBC_DIR="$WORK/android-libc"
rm -rf "$LIBC_DIR"
mkdir -p "$LIBC_DIR/lib"
cp "$CRT_DIR"/*.o "$LIBC_DIR/" 2>/dev/null || true
for lib in libc.so libm.so libdl.so liblog.so libunwindstack.so; do
  [ -f "$CRT_DIR/$lib" ] && cp "$CRT_DIR/$lib" "$LIBC_DIR/lib/"
done
# Some NDK revisions keep the stubs one level up.
for lib in libc.so libm.so libdl.so liblog.so; do
  if [ ! -f "$LIBC_DIR/lib/$lib" ] && [ -f "$SYS_LIB/$lib" ]; then
    cp "$SYS_LIB/$lib" "$LIBC_DIR/lib/"
  fi
done
test -f "$LIBC_DIR/lib/libc.so" || {
  echo "error: no libc.so stub found for API $ANDROID_API" >&2
  ls -la "$CRT_DIR" >&2 || true
  exit 1
}

LIBC_FILE="$LIBC_DIR/libc.txt"
cat > "$LIBC_FILE" <<EOF
include_dir=$SYSROOT/usr/include
sys_include_dir=$SYSROOT/usr/include
crt_dir=$LIBC_DIR
cc_dir=$LIBC_DIR
gcc_dir=$LIBC_DIR
msvc_lib_dir=
kernel32_lib_dir=
darwin_sdk_dir=
EOF
log "zig libc file: $LIBC_FILE"
log "zig search prefix: $LIBC_DIR (lib/ holds $(ls "$LIBC_DIR/lib" | wc -l) stubs)"

# --- cargo build -------------------------------------------------------------
log "building opencode-pty for aarch64-linux-android$ANDROID_API"
CRATE_VERSION="$(python3 -c '
import re,sys
for line in open(sys.argv[1]):
    m = re.match(r"\s*version\s*=\s*\"([^\"]+)\"", line)
    if m:
        print(m.group(1)); break
' "$DAEMON/Cargo.toml")"
VERSION_OUT="${PTY_VERSION:-$CRATE_VERSION}"
log "daemon crate version: $CRATE_VERSION (published as $VERSION_OUT)"

cd "$DAEMON"
# rust-toolchain.toml pins a rustup-only version; the runner toolchain is fine.
rm -f rust-toolchain.toml

export CC="$CC_BIN"
export AR="$AR_BIN"
export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$CC_BIN"
# build.rs turns this into `zig build --libc <file>`, which supplies the Bionic
# crt objects and libc/libm/libdl for the target link.
export OPENCODE_ZIG_LIBC="$LIBC_FILE"
# ZIG_LIBC is the compiler's own lookup, inherited by the nested zig processes
# ghostty spawns (they never see a command-line flag).
export ZIG_LIBC="$LIBC_FILE"
# The API level the daemon is built for; build.rs turns it into
# aarch64-linux-android<api> and must match the NDK stubs staged above.
export OPENCODE_ZIG_API="$ANDROID_API"

cargo build --release --locked --target aarch64-linux-android

BIN="$DAEMON/target/aarch64-linux-android/release/opencode-pty"
test -x "$BIN" || { echo "error: build produced no binary" >&2; exit 1; }

# --- validate it really is a Bionic aarch64 ELF ------------------------------
python3 - "$BIN" <<'PYELF'
import struct, sys
h = open(sys.argv[1], "rb").read(64)
assert h[:4] == b"\x7fELF", "not an ELF"
assert h[4] == 2, "not 64-bit"
assert h[5] == 1, "not little-endian"
machine = struct.unpack_from("<H", h, 18)[0]
assert machine == 183, f"not AArch64 (e_machine={machine})"
PYELF
log "ELF ok"

install -m 0755 "$BIN" "$OUT_DIR/opencode-pty"
printf '%s\n' "$VERSION_OUT" > "$OUT_DIR/pty-version.txt"
( cd "$OUT_DIR" && sha256sum opencode-pty > opencode-pty.sha256 )

log "artifact: $OUT_DIR/opencode-pty"
ls -la "$OUT_DIR/opencode-pty"
