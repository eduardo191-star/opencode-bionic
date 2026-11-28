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

exec "$OC_HOME/opencode" "$@"
