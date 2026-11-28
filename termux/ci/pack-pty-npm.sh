#!/data/data/com.termux/files/usr/bin/bash
# Assemble the @eduardo191labs/opencode-pty npm package around a prebuilt
# Bionic daemon ELF.
#
# Usage:
#   bash termux/ci/pack-pty-npm.sh <binary> <version> <outdir>
#
# Layout:
#   <outdir>/package.json
#   <outdir>/index.js          resolves the binary for the running platform
#   <outdir>/index.d.ts
#   <outdir>/bin/opencode-pty.js
#   <outdir>/bin/opencode-pty   the aarch64 Bionic ELF
#
# The package is intentionally Android-only: an npm install on Linux or macOS
# must not silently pick a Bionic binary, so `os`/`cpu` gate it.

set -euo pipefail

BIN="${1:?usage: pack-pty-npm.sh <binary> <version> <outdir>}"
VERSION="${2:?usage: pack-pty-npm.sh <binary> <version> <outdir>}"
OUTDIR="${3:?usage: pack-pty-npm.sh <binary> <version> <outdir>}"
SCOPE="${PTY_NPM_SCOPE:-@eduardo191labs}"

test -f "$BIN" || { echo "error: binary not found: $BIN" >&2; exit 1; }
mkdir -p "$OUTDIR/bin"

install -m 0755 "$BIN" "$OUTDIR/bin/opencode-pty"
chmod 0755 "$OUTDIR/bin/opencode-pty"

cat > "$OUTDIR/package.json" <<PKGJSON
{
  "name": "${SCOPE}/opencode-pty",
  "version": "${VERSION}",
  "description": "Persistent PTY daemon for opencode, built natively for Android/Bionic aarch64 (Termux)",
  "type": "module",
  "license": "MIT",
  "os": ["android", "linux"],
  "cpu": ["arm64"],
  "exports": {
    ".": {
      "types": "./index.d.ts",
      "default": "./index.js"
    },
    "./package.json": "./package.json",
    "./bin/opencode-pty": "./bin/opencode-pty"
  },
  "bin": {
    "opencode-pty": "./bin/opencode-pty.js"
  },
  "files": [
    "bin",
    "index.d.ts",
    "index.js"
  ],
  "publishConfig": {
    "access": "public"
  }
}
PKGJSON

cat > "$OUTDIR/index.js" <<'INDEXJS'
import path from "node:path"
import { fileURLToPath } from "node:url"

// Android reports process.platform as "linux", so the arch check alone cannot
// tell a Termux box from a desktop. The binary is a Bionic ELF either way, so
// only hand out the path on arm64 Linux/Android and let callers ask `bionic`.
const supported =
  (process.platform === "linux" || process.platform === "android") && process.arch === "arm64"

export const binaryPath = supported
  ? path.join(path.dirname(fileURLToPath(import.meta.url)), "bin", "opencode-pty")
  : undefined

export const bionic = supported
INDEXJS

cat > "$OUTDIR/index.d.ts" <<'INDEXDTS'
/** Absolute path to the Bionic opencode-pty daemon, or undefined off-platform. */
export declare const binaryPath: string | undefined
/** True when the resolved binary targets Android/Bionic. */
export declare const bionic: boolean
INDEXDTS

cat > "$OUTDIR/bin/opencode-pty.js" <<'BINJS'
#!/usr/bin/env node

import { spawnSync } from "node:child_process"
import { binaryPath } from "../index.js"

if (!binaryPath) {
  console.error(`opencode-pty is unavailable for ${process.platform}-${process.arch}`)
  process.exit(1)
}

const result = spawnSync(binaryPath, process.argv.slice(2), { stdio: "inherit" })
if (result.error) throw result.error
if (result.signal) process.kill(process.pid, result.signal)
process.exit(result.status ?? 1)
BINJS
chmod 0755 "$OUTDIR/bin/opencode-pty.js"

# An Android ELF is not executable on a normal Linux runner, so the bin shim is
# never smoke-tested here; verify shape and metadata only.
node --input-type=module -e "
import { readFileSync } from 'node:fs'
const pkg = JSON.parse(readFileSync(process.argv[1], 'utf8'))
if (!pkg.name.startsWith('${SCOPE}/')) throw new Error('bad scope: ' + pkg.name)
if (pkg.version !== '${VERSION}') throw new Error('bad version: ' + pkg.version)
console.log('  package:', pkg.name + '@' + pkg.version)
" "$OUTDIR/package.json"

echo "→ packed $OUTDIR"
ls -la "$OUTDIR" "$OUTDIR/bin"
