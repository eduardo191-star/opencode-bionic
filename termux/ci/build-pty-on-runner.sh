#!/usr/bin/env bash
# Runs on the GitHub Actions runner. Sets up a world-writable /out dir, then
# builds the opencode PTY daemon inside termux-docker for Android/Bionic.
#
# Env inputs:
#   GITHUB_WORKSPACE        set by Actions; the checked-out repo
#   OPENCODE_VERSION        optional; upstream tag to build against
#   OPENCODE_UPSTREAM_REF   optional; commit/branch instead of the tag
#   PTY_VERSION             optional; version stamped into the artifact
#
# Output (both on the host):
#   $OUT_HOST/opencode-pty          the aarch64 Bionic daemon
#   $OUT_HOST/opencode-pty.sha256   checksum
#   $OUT_HOST/pty-version.txt       version that was built
#
# OUT_HOST is echoed last so callers can capture it with `tail -n1`.

set -euo pipefail

: "${GITHUB_WORKSPACE:?GITHUB_WORKSPACE must be set}"

# termux-docker drops privileges to `system` and /workspace is read-only for
# it, so a second world-writable mount carries both inputs and outputs.
mkdir -p "$GITHUB_WORKSPACE/../pty-out"
OUT_HOST="$(cd "$GITHUB_WORKSPACE/../pty-out" && pwd)"
chmod 0777 "$OUT_HOST"
echo "OUT_HOST=$OUT_HOST" >&2

# docker -e never reaches the container user, so settings travel via the mount.
cat > "$OUT_HOST/build-env.sh" <<EOF
export OPENCODE_VERSION='${OPENCODE_VERSION:-}'
export OPENCODE_UPSTREAM_REF='${OPENCODE_UPSTREAM_REF:-}'
export PTY_VERSION='${PTY_VERSION:-}'
EOF
chmod 0644 "$OUT_HOST/build-env.sh"

# Keep the full container log on the host and echo it to stderr: the workflow
# captures this script with `| tail -n1` to read OUT_HOST, which would otherwise
# throw away every diagnostic the container prints on stdout (zig version, libc
# file contents, patch markers). stderr survives and lands in the Actions log.
CONTAINER_LOG="$OUT_HOST/container.log"
: > "$CONTAINER_LOG"

set +e
docker run --rm \
  -v "$GITHUB_WORKSPACE:/workspace" \
  -v "$OUT_HOST:/out" \
  -w /workspace \
  termux/termux-docker:aarch64 \
  bash /workspace/termux/ci/build-pty-in-container.sh 2>&1 | tee -a "$CONTAINER_LOG"
DOCKER_RC="${PIPESTATUS[0]}"
set -e

# Mirror the interesting parts to stderr so they show up even when stdout is
# consumed by the caller's `tail -n1`.
if [ -s "$CONTAINER_LOG" ]; then
  {
    echo "───── container log (filtered) ─────"
    grep -aE 'zig|libc|crt|aosp|getprop|patch|marker|error|warning: ' "$CONTAINER_LOG" | tail -n 80 || true
    echo "───── end container log ─────"
  } >&2
fi

if [ "$DOCKER_RC" -ne 0 ]; then
  echo "error: PTY container exited with $DOCKER_RC" >&2
  exit "$DOCKER_RC"
fi

test -x "$OUT_HOST/opencode-pty" || {
  echo "error: build produced no opencode-pty" >&2
  exit 1
}

echo "$OUT_HOST"
