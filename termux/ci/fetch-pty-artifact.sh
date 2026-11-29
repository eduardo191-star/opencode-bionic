#!/usr/bin/env bash
# Downloads the opencode-pty daemon built by the separate `pty` workflow.
#
# Usage: fetch-pty-artifact.sh <outdir>
#
# Order of preference:
#   1. artifact `opencode-pty` from a SUCCESSFUL pty.yml run of THIS commit
#      (so a stale artifact built from older, broken patches is never used)
#   2. artifact from the newest successful pty.yml run overall
#   3. the release asset / npm package pinned in versions.json
#
# Every candidate is validated: it must be an aarch64 Android ELF that the
# Termux linker can load, so a glibc/musl/x86 binary is rejected outright
# instead of being embedded in the .deb.
#
# Exit status:
#   0  a daemon was placed at <outdir>/opencode-pty
#   1  nothing usable (caller builds without an embedded daemon)

set -uo pipefail

OUT="${1:?usage: fetch-pty-artifact.sh <outdir>}"
mkdir -p "$OUT"

REPO="${GITHUB_REPOSITORY:-$(gh repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null || true)}"

log() { printf '→ %s\n' "$*" >&2; }

# An Android aarch64 ELF inside a Termux install: ET_DYN or ET_EXEC, EM_AARCH64,
# and no glibc loader (ld-linux), which Android cannot run.
valid_bionic_elf() { # file
  python3 - "$1" <<'PYELF'
import struct, sys
try:
    data = open(sys.argv[1], "rb").read()
except OSError:
    sys.exit(1)
if len(data) < 64 or data[:4] != b"\x7fELF":
    sys.exit("not an ELF")
if data[4] != 2 or data[5] != 1:
    sys.exit("not a 64-bit little-endian ELF")
etype, machine = struct.unpack_from("<HH", data, 16)
if machine != 183:
    sys.exit(f"wrong architecture (e_machine={machine}, want 183/aarch64)")
if etype not in (2, 3):
    sys.exit(f"unexpected ELF type {etype}")
if b"ld-linux" in data:
    sys.exit("glibc binary (wants ld-linux); Android cannot load it")
sys.exit(0)
PYELF
}

try_artifact() { # run_id label
  local run_id="$1" label="$2"
  [ -n "$run_id" ] && [ "$run_id" != "null" ] || return 1
  local tmp
  tmp="$(mktemp -d)"
  if gh run download "$run_id" --repo "$REPO" -n opencode-pty -D "$tmp" >/dev/null 2>&1 \
     && [ -f "$tmp/opencode-pty" ]; then
    if valid_bionic_elf "$tmp/opencode-pty"; then
      cp "$tmp/opencode-pty" "$OUT/opencode-pty"
      [ -f "$tmp/opencode-pty.sha256" ] && cp "$tmp/opencode-pty.sha256" "$OUT/"
      [ -f "$tmp/pty-version.txt" ] && cp "$tmp/pty-version.txt" "$OUT/"
      rm -rf "$tmp"
      log "got opencode-pty from $label (run $run_id)"
      return 0
    fi
    log "run $run_id artifact rejected by validation"
  fi
  rm -rf "$tmp"
  return 1
}

if [ -n "$REPO" ] && command -v gh >/dev/null 2>&1; then
  # 1. A pty run for the same commit that this workflow is building.
  SHA="${GITHUB_SHA:-}"
  if [ -n "$SHA" ]; then
    SAME="$(gh run list --repo "$REPO" --workflow pty.yml --status success \
        --commit "$SHA" --limit 1 --json databaseId --jq '.[0].databaseId // ""' \
        2>/dev/null || true)"
    try_artifact "$SAME" "this commit" && exit 0
  fi

  # 2. Newest successful pty run overall (may be from an older commit).
  LATEST="$(gh run list --repo "$REPO" --workflow pty.yml --status success \
      --limit 1 --json databaseId --jq '.[0].databaseId // ""' 2>/dev/null || true)"
  try_artifact "$LATEST" "latest pty run" && exit 0
fi

# --- 3. pinned npm package or release asset ----------------------------------
if [ -f versions.json ]; then
  read -r PKG VER URL <<EOF
$(python3 -c '
import json
v = json.load(open("versions.json")).get("ptyService", {})
print(v.get("package", ""), v.get("version", ""), v.get("assetUrl", ""))
')
EOF
else
  PKG=""; VER=""; URL=""
fi

if [ -n "${PKG:-}" ] && [ -n "${VER:-}" ] && command -v npm >/dev/null 2>&1; then
  log "falling back to $PKG@$VER from npm"
  TMP="$(mktemp -d)"
  if ( cd "$TMP" && npm pack "$PKG@$VER" --silent >/dev/null 2>&1 ); then
    TGZ="$(ls "$TMP"/*.tgz 2>/dev/null | head -n1)"
    if [ -n "$TGZ" ] && tar -xzf "$TGZ" -C "$TMP" 2>/dev/null \
       && [ -f "$TMP/package/bin/opencode-pty" ]; then
      if valid_bionic_elf "$TMP/package/bin/opencode-pty"; then
        cp "$TMP/package/bin/opencode-pty" "$OUT/opencode-pty"
        printf '%s\n' "$VER" > "$OUT/pty-version.txt"
        rm -rf "$TMP"
        log "got opencode-pty from npm $PKG@$VER"
        exit 0
      fi
      log "npm $PKG@$VER rejected by validation"
    fi
  fi
  rm -rf "$TMP"
fi

if [ -n "${URL:-}" ]; then
  log "falling back to release asset $URL"
  TMP="$(mktemp -d)"
  if curl -fsSL --ipv4 --retry 3 --retry-all-errors -o "$TMP/opencode-pty" "$URL"; then
    if valid_bionic_elf "$TMP/opencode-pty"; then
      cp "$TMP/opencode-pty" "$OUT/opencode-pty"
      [ -n "${VER:-}" ] && printf '%s\n' "$VER" > "$OUT/pty-version.txt"
      rm -rf "$TMP"
      log "got opencode-pty from the release asset"
      exit 0
    fi
    log "release asset rejected by validation"
  fi
  rm -rf "$TMP"
fi

log "no usable PTY artifact, npm package or release asset"
exit 1
