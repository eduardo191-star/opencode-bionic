#!/usr/bin/env bash
# Downloads the opencode-pty daemon built by the separate `pty` workflow.
#
# Usage: fetch-pty-artifact.sh <outdir>
#
# Order of preference:
#   1. artifact `opencode-pty` from the latest SUCCESSFUL run of pty.yml
#   2. the release asset / npm package pinned in versions.json
#
# Exit status:
#   0  a daemon was placed at <outdir>/opencode-pty
#   1  nothing available (caller should build without an embedded daemon)
#
# Requires gh (authenticated via GH_TOKEN) for step 1; step 2 only needs curl.

set -uo pipefail

OUT="${1:?usage: fetch-pty-artifact.sh <outdir>}"
mkdir -p "$OUT"

REPO="$(gh repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null \
  || echo "${GITHUB_REPOSITORY:-}")"

log() { printf '→ %s\n' "$*" >&2; }

# --- 1. artifact from the latest successful pty run ---------------------------
if [ -n "$REPO" ] && command -v gh >/dev/null 2>&1; then
  RUN_ID="$(gh run list --repo "$REPO" --workflow pty.yml --status success \
      --limit 1 --json databaseId --jq '.[0].databaseId' 2>/dev/null || true)"
  if [ -n "$RUN_ID" ] && [ "$RUN_ID" != "null" ]; then
    log "downloading artifact from pty run $RUN_ID"
    TMP="$(mktemp -d)"
    if gh run download "$RUN_ID" --repo "$REPO" -n opencode-pty -D "$TMP" >/dev/null 2>&1 \
       && [ -f "$TMP/opencode-pty" ]; then
      cp "$TMP/opencode-pty" "$OUT/opencode-pty"
      [ -f "$TMP/opencode-pty.sha256" ] && cp "$TMP/opencode-pty.sha256" "$OUT/"
      [ -f "$TMP/pty-version.txt" ] && cp "$TMP/pty-version.txt" "$OUT/"
      rm -rf "$TMP"
      log "got opencode-pty from the pty workflow artifact"
      exit 0
    fi
    rm -rf "$TMP"
    log "pty run $RUN_ID had no usable artifact"
  else
    log "no successful pty workflow run yet"
  fi
fi

# --- 2. pinned npm package or release asset ----------------------------------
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
    if [ -n "$TGZ" ] && tar -xzf "$TGZ" -C "$TMP" 2>/dev/null; then
      if [ -f "$TMP/package/bin/opencode-pty" ]; then
        cp "$TMP/package/bin/opencode-pty" "$OUT/opencode-pty"
        printf '%s\n' "$VER" > "$OUT/pty-version.txt"
        rm -rf "$TMP"
        log "got opencode-pty from npm $PKG@$VER"
        exit 0
      fi
    fi
  fi
  rm -rf "$TMP"
fi

if [ -n "${URL:-}" ]; then
  log "falling back to release asset $URL"
  if curl -fsSL --ipv4 --retry 3 --retry-all-errors -o "$OUT/opencode-pty" "$URL"; then
    [ -n "${VER:-}" ] && printf '%s\n' "$VER" > "$OUT/pty-version.txt"
    log "got opencode-pty from the release asset"
    exit 0
  fi
fi

log "no PTY artifact, npm package or release asset available"
exit 1
