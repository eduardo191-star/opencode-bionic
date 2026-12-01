#!/data/data/com.termux/files/usr/bin/bash
# opencode launcher (Termux) — Android/Bionic workarounds before exec.
#
# Fixes applied here (all found in real device logs):
#   1. TLS: Bun trusts Linux CA paths; Android keeps roots in
#      /system/etc/security/cacerts (+ Conscrypt APEX + user store).
#      NODE_EXTRA_CA_CERTS=<bundle> makes Bun append them — no proxy needed.
#   2. TMPDIR: with TMPDIR unset, Bun's os.tmpdir() falls back to
#      /data/local/tmp, which the app sandbox cannot write
#      ("EACCES: permission denied, mkdir '/data/local/tmp/opencode'").
#   3. TUI: opentui extracts its native lib into the CWD
#      ("./libopentui-<hash>.so"); from a read-only CWD the CLI dies with
#      "Failed to initialize OpenTUI render library". Fall back to $HOME.
#   4. pty daemon: the embedded daemon may not resolve from $PATH on older
#      builds ("Executable not found in $PATH: opencode-pty"); the .deb also
#      ships a real binary under lib/opencode/bin, prepended to PATH here.
#   5. pty socket: the daemon defaults its socket to /tmp or /dev/shm, and
#      BOTH are unwritable in the Android sandbox, so it dies at startup with
#      "error: Permission denied (os error 13)" and every terminal falls back
#      to spawn-per-command. OPENCODE_PTY_SOCKET_DIR points it at $PREFIX/tmp.
#   6. ICU 78: bundled runtime under lib/opencode/lib (stock Termux bun
#      links libicui18n.so.78, absent from every repository).
set -euo pipefail

PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"
OC_HOME="$PREFIX/lib/opencode"

# --- 0. PATH ----------------------------------------------------------------
# Termux:Widget and some Android launchers start the TUI with a minimal PATH
# that lacks $PREFIX/bin. opencode still runs (it is exec'd by absolute path),
# but its tools cannot find rg, git or bash, so glob/grep and every subagent
# that explores a repo fail with "unsupported platform for ripgrep" or a
# missing-command error. Make the packages we depend on reachable for the
# server and for the children it spawns.
case ":${PATH:-}:" in
  *:"$PREFIX/bin":*) ;;
  *) export PATH="$PREFIX/bin${PATH:+:$PATH}" ;;
esac

# Export the prefix itself: opencode reads $PREFIX for system config
# ($PREFIX/etc/opencode), git's system config and its temp fallback. A
# minimal launcher environment (Termux:Widget, desktop shortcuts, detached
# services) does not necessarily define it, and `export` keeps server and
# subagent children consistent with this process.
export PREFIX

# The shell tool and every spawned terminal resolve $SHELL first. Android's
# /bin/sh is toybox and lacks the bash features the model is told to use, so
# fall back to the Termux prefix when the inherited value is missing or dead.
if [ -z "${SHELL:-}" ] || [ ! -x "${SHELL:-}" ]; then
  for candidate in "$PREFIX/bin/bash" "$PREFIX/bin/sh"; do
    if [ -x "$candidate" ]; then
      export SHELL="$candidate"
      break
    fi
  done
fi

# --- 1. colour depth --------------------------------------------------------
# OpenTUI picks a colour depth from TERM/COLORTERM: a *-256color TERM with no
# COLORTERM is downsampled to 256 colours, so the theme's exact values are
# lost. Termux's terminal is truecolor and normally exports COLORTERM, but a
# minimal launcher (Termux:Widget, `env -i`, a detached service) does not.
# Skip multiplexers, where the outer terminal decides the depth: GNU screen
# drops 24-bit colours by default.
if [ -z "${TERM:-}" ]; then
  export TERM=xterm-256color
fi
case "${TERM:-}" in
  screen* | tmux*) ;;
  *)
    if [ -z "${COLORTERM:-}" ] && [ -z "${NO_COLOR:-}" ]; then
      export COLORTERM=truecolor
    fi
    ;;
esac

# --- 2. TMPDIR --------------------------------------------------------------
if [ -z "${TMPDIR:-}" ] || [ ! -d "$TMPDIR" ] || [ ! -w "$TMPDIR" ]; then
  export TMPDIR="$PREFIX/tmp"
fi

# --- 3. unwritable CWD breaks opentui lib extraction ------------------------
if [ ! -w "${PWD:-$HOME}" ]; then
  echo "opencode: CWD is not writable; opentui cannot extract its native lib there." >&2
  echo "          continuing from $HOME (cd back in a writable shell if needed)" >&2
  cd "$HOME"
fi

# --- 1. TLS: Android trust store --------------------------------------------
BUNDLE="$PREFIX/etc/tls/android-cacerts.pem"
if [ -r "$BUNDLE" ] && [ -z "${NODE_EXTRA_CA_CERTS:-}" ]; then
  export NODE_EXTRA_CA_CERTS="$BUNDLE"
fi

# --- 4. bundled pty daemon on PATH -------------------------------------------
if [ -d "$OC_HOME/bin" ]; then
  case ":${PATH:-}:" in
    *:"$OC_HOME/bin":*) ;;
    *) export PATH="$OC_HOME/bin:$PATH" ;;
  esac
fi

# --- 5. pty socket dir (both /tmp and /dev/shm are unwritable on Android) -----
if [ -z "${OPENCODE_PTY_SOCKET_DIR:-}" ]; then
  export OPENCODE_PTY_SOCKET_DIR="$PREFIX/tmp"
fi

# --- 6. bundled ICU 78 runtime -----------------------------------------------
if [ -d "$OC_HOME/lib" ]; then
  case ":${LD_LIBRARY_PATH:-}:" in
    *:"$OC_HOME/lib":*) ;;
    *) export LD_LIBRARY_PATH="$OC_HOME/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" ;;
  esac
fi

# --- 7. memory limits for JavaScriptCore -------------------------------------
# Measured on a Termux device (peak RSS of a real `opencode run`):
#   baseline                        139 MB
#   BUN_JSC_forceRAMSize=512        128 MB   (-8%)
#   BUN_JSC_forceRAMSize=256        124 MB   (-11%)
#   ... + BUN_JSC_useJIT=false      103 MB   (-26%)
# Startup time stayed within noise (5.4-6.4 s across runs), so the extra
# collection work is not visible; the saved RAM is, because Android kills
# background apps when the phone starts swapping.
#
# forceRAMSize tells JSC how much RAM it may assume, which makes it collect
# earlier instead of letting the heap grow towards the device total.
if [ -z "${BUN_JSC_forceRAMSize:-}" ]; then
  export BUN_JSC_forceRAMSize=512
fi
# Opt-in maximum saving: trades JIT warm-up for ~25% less resident memory.
# Useful on low-RAM phones; off by default because heavy sessions do benefit
# from the JIT once warmed.
if [ "${OPENCODE_TERMUX_LOW_RAM:-0}" = "1" ]; then
  export BUN_JSC_forceRAMSize=256
  export BUN_JSC_useJIT=false
fi

# --- 7b. TUI frame rate ------------------------------------------------------
# Patches 0016 make the renderer adaptive: it caps any frame at
# OPENCODE_TUI_MAX_FPS (default 120) and drops the steady clock to
# OPENCODE_TUI_IDLE_FPS (default 30) while nothing animates. Do not pin
# OPENCODE_TUI_FPS here: that is the older single, fixed cap and it would
# disable the adaptive path (120 Hz panels would stay at the pinned value).
# Both new knobs can still be overridden from the environment.

# --- 8. reap orphaned service processes --------------------------------------
# Every `opencode` start spawns `opencode serve --service` detached, and it
# outlives the TUI if that exits without running its finalizers. Measured on a
# device with three of them left behind: ~888 MB RSS total, with a single
# service process holding ~400 MB. Android then swaps and starts killing apps.
#
# A service is orphaned when no client has an open connection to it. Cheap and
# safe: only processes with our own uid, only the exact `serve --service`
# command line, and never the one this invocation will use.
reap_orphan_services() {
  command -v pgrep >/dev/null 2>&1 || return 0
  self=$$
  for pid in $(pgrep -f "opencode serve --service" 2>/dev/null); do
    [ "$pid" = "$self" ] && continue
    [ -r "/proc/$pid/status" ] || continue
    # Skip anything already owned by a live client: an established socket to
    # the service means someone is using it.
    if command -v ss >/dev/null 2>&1; then
      if ss -xp 2>/dev/null | grep -q "pid=$pid,"; then
        continue
      fi
    fi
    # No listener sockets either: it never finished starting up.
    started=$(awk '/^VmRSS/{print $2}' "/proc/$pid/status" 2>/dev/null)
    [ -n "${started:-}" ] || continue
    kill -TERM "$pid" 2>/dev/null || true
  done
}

# Only when explicitly asked: silently killing processes a user may be relying
# on across terminals would be worse than the memory it saves.
if [ "${OPENCODE_REAP_ORPHANS:-0}" = "1" ]; then
  reap_orphan_services
fi

# --- 9. prune stale PTY runtime directories ----------------------------------# A daemon that spoke an older protocol left its `<root>/<uuid>` directory
# behind, and the client retries in a fresh one instead of cleaning up. Those
# directories pin a socket path and a service.json per failed attempt.
prune_pty_runtime() {
  root="${XDG_STATE_HOME:-$HOME/.local/state}/opencode/pty"
  [ -d "$root" ] || return 0
  sock_dir="${OPENCODE_PTY_SOCKET_DIR:-$PREFIX/tmp}"
  for dir in "$root"/*; do
    [ -d "$dir" ] || continue
    reg="$dir/service.json"
    # Keep anything that still has a running pid; drop the rest.
    if [ -r "$reg" ]; then
      pid=$(sed -n 's/.*"pid"[[:space:]]*:[[:space:]]*\([0-9]\+\).*/\1/p' "$reg" 2>/dev/null | head -1)
      if [ -n "${pid:-}" ] && kill -0 "$pid" 2>/dev/null; then
        continue
      fi
    fi
    rm -rf "$dir" 2>/dev/null || true
  done
  # Socket dirs from earlier runs that no longer have a daemon.
  if [ -d "$sock_dir" ]; then
    find "$sock_dir" -maxdepth 1 -name 'opencode-pty-*' -type d 2>/dev/null | while read -r d; do
      [ -n "$(ls -A "$d" 2>/dev/null)" ] || rmdir "$d" 2>/dev/null || true
    done
  fi
}
prune_pty_runtime

# --- 10. keep the log and the databases from growing without bound -----------
# Measured on a device after one day: opencode.log 15 MB (never rotated) and
# the two SQLite files at 209 MB combined, of which 76 MB was session_part.
# Neither is a leak, but on a phone this space is scarce and Android has no
# periodictrim of it.
data_dir="${XDG_DATA_HOME:-$HOME/.local/share}/opencode"

# Rotate the log once it passes 5 MB, keeping a single previous copy.
log_file="$data_dir/log/opencode.log"
if [ -f "$log_file" ]; then
  size=$(wc -c < "$log_file" 2>/dev/null || echo 0)
  if [ "${size:-0}" -gt 5242880 ]; then
    mv -f "$log_file" "$log_file.1" 2>/dev/null || true
  fi
fi

# VACUUM only runs on request: it rewrites the whole file, so it is slow and
# needs free space equal to the database size.
if [ "${OPENCODE_TERMUX_VACUUM:-0}" = "1" ] && command -v sqlite3 >/dev/null 2>&1; then
  for db in "$data_dir"/*.db; do
    [ -f "$db" ] || continue
    echo "opencode: compacting $(basename "$db")" >&2
    sqlite3 "$db" "PRAGMA wal_checkpoint(TRUNCATE); VACUUM;" 2>/dev/null || true
  done
fi

exec "$OC_HOME/opencode" "$@"
