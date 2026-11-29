#!/data/data/com.termux/files/usr/bin/bash
# Runs INSIDE termux-docker (aarch64). Builds the opencode PTY daemon
# (packages/process-daemon) natively for Android/Bionic, instead of relying on
# the prebuilt musl wheel. Publishes the ELF to /out/opencode-pty.
#
# Why this exists: the official @opencode/pty wheels cannot serve Termux.
#   - gnu wheel links glibc (Bionic has no ld-linux)
#   - musl wheel hardcodes its socket under /tmp, unwritable in the sandbox
# Building here also applies termux/pty-patches, which fix the socket root,
# the shell selection, the child environment and the /proc foreground scan.
#
# Env inputs (sourced from /out/build-env.sh, because termux-docker drops -e):
#   OPENCODE_VERSION   upstream tag to build against (default: versions.json)
#   OPENCODE_UPSTREAM_REF  commit/branch instead of the tag
#   PTY_VERSION        overrides the daemon crate version stamp
#
# Output:
#   /out/opencode-pty          the aarch64 Bionic daemon
#   /out/opencode-pty.sha256   its checksum
#   /out/pty-version.txt       version string that was built

set -euo pipefail

if [ -f /out/build-env.sh ]; then
  # shellcheck disable=SC1091
  . /out/build-env.sh
fi

PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"
WORK="${HOME:-/tmp}/pty-build"

echo "=== diag ==="
id || true
echo "HOME=$HOME PREFIX=$PREFIX"
echo "OPENCODE_VERSION=${OPENCODE_VERSION:-<from versions.json>}"
echo "OPENCODE_UPSTREAM_REF=${OPENCODE_UPSTREAM_REF:-<none, using tag>}"
(touch /out/.write_test && rm -f /out/.write_test && echo "/out: WRITABLE") \
  || { echo "/out: NOT WRITABLE — abort"; exit 1; }
echo "==========="

echo "deb https://packages.termux.dev/apt/termux-main stable main" \
  > "$PREFIX/etc/apt/sources.list"

# apt update is retried: the extra repos (TUR, glibc) sit behind Cloudflare and
# intermittently fail to deliver their index, which aborts the whole build with
# exit 100 before any compilation starts.
apt_update() {
  local attempt=1
  while [ "$attempt" -le 4 ]; do
    if apt update -y; then
      return 0
    fi
    echo "   apt update failed (attempt $attempt/4); retrying" >&2
    attempt=$((attempt + 1))
    sleep $((attempt * 3))
  done
  # A stale-but-present index still lets apt resolve termux-main packages, so
  # only warn: the package install below is the real gate.
  echo "warning: apt update kept failing; continuing with the cached index" >&2
}
apt_update

# Step 1: extra repositories first, separately, so the toolchain below can
# resolve packages that live outside termux-main (glibc comes from
# glibc-repo; TUR hosts additional builds).
apt install -y tur-repo glibc-repo
apt_update

# Step 2: the toolchain itself.
# clang is not optional: Zig locates the native Bionic libc by asking a C
# compiler for crtbegin_dynamic.o. Without it the Ghostty build dies with
# "error: failed to create compilation: failed to find libc installation:
# LibCRuntimeNotFound", which looks like a Zig bug but is a missing package.
# aosp-libs provides the actual Bionic shared libraries (libc.so, libm.so,
# libdl.so, liblog.so in $PREFIX/opt/aosp/lib64) that the zig libc paths file
# links against. build-essential brings make; cmake, nodejs/npm, git and curl
# cover cargo build scripts and any node-shebang steps. glibc (from
# glibc-repo) is installed alongside so tooling that assumes a GNU userland
# can run without a proot layer.
apt install -y git python curl dpkg rust clang aosp-libs build-essential \
  cmake make nodejs npm glibc

# Ghostty requires zig 0.16.0 exactly and refuses to configure on anything else
# ("Your Zig version ... does not meet the required build version"). Termux's
# zig package is 0.17.1, so install the official 0.16.0 tarball and put it first
# on PATH instead of using apt's zig.
# Install under $PREFIX/opt: the container user owns $PREFIX, while /opt is
# root-owned and mkdir there fails with "Permission denied".
ZIG_VERSION=0.16.0
ZIG_ROOT="$PREFIX/opt/zig-$ZIG_VERSION"
if [ ! -x "$ZIG_ROOT/zig" ]; then
  echo "→ installing zig $ZIG_VERSION (official tarball)"
  mkdir -p "$ZIG_ROOT"
  # Download into $PREFIX/tmp, never /tmp: termux-docker has no /tmp, and
  # curl then fails with "client returned ERROR on write" (exit 23).
  ZIG_TARBALL="$PREFIX/tmp/zig-$ZIG_VERSION.tar.xz"
  # --ipv4 + retries: IPv6 is unreachable on many Termux networks (and in
  # termux-docker), and without this curl sits on a dead AAAA record until it
  # times out instead of using the working IPv4 route.
  curl -fsSL --ipv4 --retry 5 --retry-delay 2 --retry-all-errors \
    --connect-timeout 20 --max-time 900 -o "$ZIG_TARBALL" \
    "https://ziglang.org/download/$ZIG_VERSION/zig-aarch64-linux-$ZIG_VERSION.tar.xz"
  tar -xJf "$ZIG_TARBALL" -C "$ZIG_ROOT" --strip-components=1
  rm -f "$ZIG_TARBALL"
fi
export PATH="$ZIG_ROOT:$PATH"
hash -r

# Zig's build runner is compiled for the host (aarch64 Android here) and that
# target implies libc, so std.posix routes every call through std.c. Bionic
# headers declare no fanotify_init/fanotify_mark/name_to_handle_at at any API
# level (checked at 24/26/30/35), yet std.Build.Watch uses exactly those three
# for .linux, so every ghostty build died with:
#   error: root source file struct 'c' has no member named 'fanotify_init'
# Passing --libc never helped: the runner is a separate compilation and it is
# always linked against libc on Android.
# The kernel syscalls do exist in Bionic, they are just not exposed by the
# headers, so point those three calls at zig's raw linux implementation when
# the target is Android. Everything else keeps using std.c as before.
if ! grep -q 'android has no fanotify in its headers' "$ZIG_ROOT/lib/std/posix.zig"; then
  echo "→ patching zig's posix.zig so fanotify uses raw syscalls on Android"
  python3 - "$ZIG_ROOT/lib/std/posix.zig" <<'PYFX'
import sys
path = sys.argv[1]
src = open(path).read()

pairs = [
    (
        "    const rc = system.fanotify_init(flags, event_f_flags);",
        "    // android has no fanotify in its headers, but the syscall exists.\n"
        "    const rc = if (builtin.abi.isAndroid())\n"
        "        linux.fanotify_init(flags, event_f_flags)\n"
        "    else\n"
        "        system.fanotify_init(flags, event_f_flags);",
    ),
    (
        "    const rc = system.fanotify_mark(fanotify_fd, flags, mask, dirfd, pathname);",
        "    // android has no fanotify in its headers, but the syscall exists.\n"
        "    const rc = if (builtin.abi.isAndroid())\n"
        "        linux.fanotify_mark(fanotify_fd, flags, mask, dirfd, pathname)\n"
        "    else\n"
        "        system.fanotify_mark(fanotify_fd, flags, mask, dirfd, pathname);",
    ),
    (
        "    switch (errno(system.name_to_handle_at(dirfd, pathname_z, handle, mount_id, flags))) {",
        "    // android has no name_to_handle_at in its headers either.\n"
        "    const rc = if (builtin.abi.isAndroid())\n"
        "        linux.name_to_handle_at(dirfd, pathname_z, handle, mount_id, flags)\n"
        "    else\n"
        "        system.name_to_handle_at(dirfd, pathname_z, handle, mount_id, flags);\n"
        "    switch (errno(rc)) {",
    ),
]

for old, new in pairs:
    assert src.count(old) == 1, "posix.zig changed upstream: " + old.strip()
    src = src.replace(old, new, 1)

open(path, "w").write(src)
print("patched posix.zig")
PYFX
fi

rustc -vV | sed -n 's/^host: /  rust host: /p'
zig version | sed 's/^/  zig: /'
case "$(zig version)" in
  "$ZIG_VERSION") ;;
  *)
    echo "error: zig $(zig version) is not $ZIG_VERSION; ghostty will not configure" >&2
    exit 1
    ;;
esac

# --- network hardening -------------------------------------------------------
# Must run before the first git/Ghostty download. Measured on a real Termux
# device and confirmed in termux-docker: IPv6 has no route (curl -6 fails in
# ~0.15 s while -4 completes), and the image has no /etc/resolv.conf at the
# path most tools expect (Termux keeps its own at $PREFIX/etc/resolv.conf).
# Without this, git waits on a dead AAAA record before falling back, and one
# timeout aborts the whole build.
if [ ! -s /etc/resolv.conf ] && [ -s "$PREFIX/etc/resolv.conf" ]; then
  cp "$PREFIX/etc/resolv.conf" /etc/resolv.conf 2>/dev/null \
    && echo "→ /etc/resolv.conf copied from \$PREFIX/etc/resolv.conf"
fi
# getaddrinfo precedence, where the libc honours gai.conf: rank IPv4 above IPv6.
if [ -w /etc ] 2>/dev/null; then
  grep -qs '^precedence ::ffff:0:0/96' /etc/gai.conf 2>/dev/null \
    || printf 'precedence ::ffff:0:0/96 100\n' >> /etc/gai.conf 2>/dev/null || true
fi
# Fail slow git transfers instead of hanging on a half-dead connection.
export GIT_HTTP_LOW_SPEED_LIMIT=1000
export GIT_HTTP_LOW_SPEED_TIME=60

rm -rf "$WORK"
mkdir -p "$WORK"

# --- fetch upstream at the pinned tree ---------------------------------------
VERSION="${OPENCODE_VERSION:-}"
if [ -z "$VERSION" ]; then
  VERSION="$(python3 -c \
    "import json;print(json.load(open('/workspace/versions.json'))['opencode'])")"
fi
REF="${OPENCODE_UPSTREAM_REF:-}"

# Retries around git transfers: a transient DNS/TLS hiccup on the runner should
# not fail the whole build, and git leaves no resumable state for --depth 1.
git_retry() { # command...
  local attempt=1
  until "$@"; do
    if [ "$attempt" -ge 4 ]; then
      echo "error: git failed after $attempt attempts: $*" >&2
      return 1
    fi
    attempt=$((attempt + 1))
    echo "   git retry $attempt/4 after a network failure" >&2
    sleep $((attempt * 3))
  done
}

if [ -n "$REF" ]; then
  echo "→ cloning anomalyco/opencode at $REF"
  git -C "$WORK" init -q
  git -C "$WORK" remote add origin https://github.com/anomalyco/opencode.git
  git_retry git -C "$WORK" fetch -q --depth 1 origin "$REF"
  git -C "$WORK" checkout -q FETCH_HEAD
else
  echo "→ cloning anomalyco/opencode v$VERSION"
  git_retry git clone -q --depth 1 -b "v${VERSION#v}" \
    https://github.com/anomalyco/opencode.git "$WORK"
fi

DAEMON="$WORK/packages/process-daemon"
test -f "$DAEMON/Cargo.toml" || {
  echo "error: $DAEMON/Cargo.toml missing — upstream moved the crate" >&2
  exit 1
}

# --- apply our Bionic patches ------------------------------------------------
echo "→ applying termux/pty-patches to $DAEMON"
for patch_file in /workspace/termux/pty-patches/*.patch; do
  echo "   $(basename "$patch_file")"
  if ! patch -d "$DAEMON" -p1 --forward --batch -i "$patch_file"; then
    echo "error: $(basename "$patch_file") did not apply; refusing to build unpatched" >&2
    exit 1
  fi
done

# A patch that silently no-ops (upstream drift, already-applied hunk) would
# produce a daemon that builds but still uses /tmp and Android's mksh. Assert
# the actual code each patch is supposed to introduce.
echo "→ patched markers"
expect_marker() { # file pattern minimum
  local found
  found="$(grep -c "$2" "$DAEMON/$1" 2>/dev/null || true)"
  printf '   %-28s %s (need >= %s)\n' "$1 $2" "${found:-0}" "$3"
  if [ "${found:-0}" -lt "$3" ]; then
    echo "error: $1 is missing '$2'; patch did not take effect" >&2
    exit 1
  fi
}
expect_marker build.rs 'aarch64-linux-android' 1
expect_marker build.rs 'aarch64-linux-android.24' 1
expect_marker src/daemon/unix.rs 'socket_default_base' 1
expect_marker src/service.rs 'apply_platform_env' 1
expect_marker src/service.rs 'target_os = "android"' 1
test -z "$(find "$DAEMON" -name '*.rej' -print -quit)" || {
  echo "error: rejected hunks left behind" >&2
  exit 1
}

# --- build natively for Bionic ----------------------------------------------
CRATE_VERSION="$(python3 -c '
import re,sys
for line in open(sys.argv[1]):
    m = re.match(r"\s*version\s*=\s*\"([^\"]+)\"", line)
    if m:
        print(m.group(1)); break
' "$DAEMON/Cargo.toml")"
VERSION_OUT="${PTY_VERSION:-$CRATE_VERSION}"
echo "→ daemon crate version: $CRATE_VERSION (published as $VERSION_OUT)"

cd "$DAEMON"
export CC="$PREFIX/bin/clang"
export AR="$PREFIX/bin/llvm-ar"
export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$PREFIX/bin/clang"

# rust-toolchain.toml pins 1.90.0, which rustup in Termux cannot install;
# the apt rust is newer and builds the crate fine.
rm -f rust-toolchain.toml

# Zig resolves the *host* target as well, even when -Dtarget is explicit.
# On a Bionic host it shells out to /system/bin/getprop to learn the Android
# API level. termux-docker has no such binary (/system is a symlink into
# $PREFIX/opt/aosp), so the Ghostty build aborts with:
#
#   error: spawning or reading from getprop failed (FileNotFound)
#   error: unable to resolve target: ApiLevelQueryFailed
#
# Provide the probe Zig expects, in whichever of the two locations is writable.
GETPROP_DIR=""
for candidate in /system/bin "$PREFIX/opt/aosp/bin"; do
  if [ -d "$candidate" ] && mkdir -p "$candidate" 2>/dev/null && [ -w "$candidate" ]; then
    GETPROP_DIR="$candidate"
    break
  fi
done
if [ -z "$GETPROP_DIR" ]; then
  echo "error: cannot install the getprop shim; Zig cannot resolve the host target" >&2
  exit 1
fi
# The shebang must be the absolute Termux path: termux-docker has no /bin/sh
# (`/bin` does not resolve), so `#!/bin/sh` makes execve fail with
# "bad interpreter: No such file or directory" and Zig still sees ENOENT.
printf '#!%s/bin/sh\ncase "$1" in\n  ro.build.version.sdk) echo 24 ;;\n  *) echo "" ;;\nesac\n' "$PREFIX" > "$GETPROP_DIR/getprop"
chmod 0755 "$GETPROP_DIR/getprop"
echo "→ getprop shim at $GETPROP_DIR/getprop (ro.build.version.sdk=$( "$GETPROP_DIR/getprop" ro.build.version.sdk ))"

# Zig verifies TLS against a hardcoded list of system paths and ignores the
# Termux layout entirely: on Linux it stops at the first of
#   /etc/ssl/certs/ca-certificates.crt, /etc/pki/tls/certs/ca-bundle.crt, ...
# and afterwards scans /etc/ssl/certs, /etc/pki/tls/certs and
# /system/etc/security/cacerts.
# termux-docker points /etc and /system at $PREFIX/opt/aosp, which ships no
# CA store, so Zig builds an empty bundle and every dependency fetch from
# Ghostty fails with "unable to connect to server: TlsInitializationFailed"
# (the handshake cannot verify the peer). curl is unaffected because it reads
# Termux's own $PREFIX/etc/tls/cert.pem.
# Publish that same bundle on the path Zig looks at first.
CERT_SRC="$PREFIX/etc/tls/cert.pem"
if [ ! -s "$CERT_SRC" ]; then
  echo "→ installing ca-certificates for the zig TLS store"
  apt install -y ca-certificates
fi
if [ ! -s "$CERT_SRC" ]; then
  echo "error: no CA bundle at $CERT_SRC; zig cannot verify HTTPS" >&2
  exit 1
fi
CERT_DST_DIR=/etc/ssl/certs
if mkdir -p "$CERT_DST_DIR" 2>/dev/null && [ -w "$CERT_DST_DIR" ]; then
  cp "$CERT_SRC" "$CERT_DST_DIR/ca-certificates.crt"
  cp "$CERT_SRC" "$CERT_DST_DIR/ca-bundle.crt" 2>/dev/null || true
  echo "→ zig CA store at $CERT_DST_DIR/ca-certificates.crt ($(grep -c 'BEGIN CERTIFICATE' "$CERT_SRC") certs)"
else
  echo "error: cannot provide a CA store for zig at $CERT_DST_DIR" >&2
  exit 1
fi

# Zig ships no Bionic libc, and its native detection cannot assemble one from
# the Termux layout (headers in $PREFIX/include, crt objects in $PREFIX/lib,
# the actual libc.so/libm.so in $PREFIX/opt/aosp/lib64). Without help it dies
# with "failed to find libc installation: LibCRuntimeNotFound". Build a libc
# paths file from those pieces — the layout was verified end to end with a
# hello-world linked against it — and hand it over through ZIG_LIBC below.
#
# Never pass it as `zig build --libc <file>`: that links libc into the build
# runner as well, and on Android the runner then routes std.posix through
# std.c, where Bionic declares no fanotify_init/fanotify_mark/
# name_to_handle_at. Ghostty's build.zig compiles std.Build.Watch and the
# whole build dies with:
#   error: root source file struct 'c' has no member named 'fanotify_init'
# ZIG_LIBC is read by the compiler for target compilations and is also
# inherited by the nested `zig` processes ghostty spawns, while leaving the
# build runner on raw syscalls. Verified with zig 0.16.0 on aarch64 Bionic.
AOSP_LIB="$PREFIX/opt/aosp/lib64"
STAGING="$PWD/zig-bionic-libc"
rm -rf "$STAGING"
# Zig only understands a library search path through `--search-prefix <prefix>`,
# which it expands to `-L <prefix>/lib` and `-I <prefix>/include`. A bare `-L`
# on the `zig build` command line is not parsed by the build runner and is
# silently dropped, which is why -lc/-lm/-ldl kept failing. Keep the crt
# objects and libc.txt at $STAGING (that is what crt_dir points at) and place
# a `lib/` subdirectory there with the shared objects for the linker.
mkdir -p "$STAGING/lib"
for crt in "$PREFIX"/lib/crt*.o; do
  cp "$crt" "$STAGING/"
done
for lib in libc libm libdl liblog; do
  if [ -f "$AOSP_LIB/$lib.so" ]; then
    cp "$AOSP_LIB/$lib.so" "$STAGING/lib/"
  else
    echo "error: missing $AOSP_LIB/$lib.so (aosp-libs not installed?)" >&2
    exit 1
  fi
done
LIBC_FILE="$STAGING/libc.txt"
# zig 0.16 (the version termux apt ships) requires the gcc_dir field; 0.17
# does not. Provide it unconditionally — pointing at the staging dir with the
# crt objects is as good a place as any, it is only used for compiler lookup.
cat > "$LIBC_FILE" <<EOF
include_dir=$PREFIX/include
sys_include_dir=$PREFIX/include
crt_dir=$STAGING
cc_dir=$STAGING
gcc_dir=$STAGING
msvc_lib_dir=
kernel32_lib_dir=
darwin_sdk_dir=
EOF
echo "→ zig libc file:"
sed 's/^/   /' "$LIBC_FILE"
# build.rs turns this into `zig build --libc <file>`, which is what gives the
# *target* compilation the Bionic crt objects and libc/libm/libdl. It is safe
# now that posix.zig above sends fanotify through raw syscalls on Android.
export OPENCODE_ZIG_LIBC="$LIBC_FILE"
# ZIG_LIBC is the compiler's own lookup, used for every target compilation and
# inherited by the nested `zig` processes ghostty spawns (which would not see a
# flag passed on our command line). Verified locally with zig 0.16.0:
#   ZIG_LIBC=<file> zig build-exe -lc -target aarch64-linux-android.24 hello.zig
# links and runs against this file.
export ZIG_LIBC="$LIBC_FILE"

cargo build --release --locked

BIN="$DAEMON/target/release/opencode-pty"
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
echo "→ ELF ok"

install -m 0755 "$BIN" /out/opencode-pty
printf '%s\n' "$VERSION_OUT" > /out/pty-version.txt
( cd /out && sha256sum opencode-pty > opencode-pty.sha256 )

echo "=== artifact ==="
ls -la /out/opencode-pty
cat /out/opencode-pty.sha256
