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

docker run --rm \
  -v "$GITHUB_WORKSPACE:/workspace" \
  -v "$OUT_HOST:/out" \
  -w /workspace \
  termux/termux-docker:aarch64 \
  bash /workspace/termux/ci/build-pty-in-container.sh

test -x "$OUT_HOST/opencode-pty" || {
  echo "error: build produced no opencode-pty" >&2
  exit 1
}

echo "$OUT_HOST"
