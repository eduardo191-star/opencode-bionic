#!/data/data/com.termux/files/usr/bin/bash
# fix-termux-dns.sh — make DNS work on Termux without a proxy or a custom build.
#
# Bionic ships no /etc/resolv.conf and no nsswitch, and Android hides its DNS
# inside netd (net.dns1..4 are empty on modern releases). Tools fall back to
# 8.8.8.8, which many mobile carriers block, so lookups hang and time out.
#
# Usage:
#   bash fix-termux-dns.sh            # write resolv.conf if missing
#   bash fix-termux-dns.sh --force    # rewrite even if present
#   bash fix-termux-dns.sh --test     # report which resolvers answer
set -euo pipefail

PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"
TARGET="$PREFIX/etc/resolv.conf"
FORCE=0
TEST_ONLY=0
for arg in "$@"; do
  case "$arg" in
    --force) FORCE=1 ;;
    --test) TEST_ONLY=1 ;;
    --help|-h) sed -n "2,16p" "$0"; exit 0 ;;
    *) echo "unknown argument: $arg" >&2; exit 2 ;;
  esac
done

CANDIDATES=("1.1.1.1" "8.8.8.8" "9.9.9.9" "1.0.0.1" "8.8.4.4")

# A plain UDP A-query; avoids depending on drill/dig being installed and on
# their per-version flag syntax.
probe() {
  python3 - "$1" <<'PYEOF' >/dev/null 2>&1
import socket, sys
server = sys.argv[1]
q = bytearray([0x12, 0x34, 0x01, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
for label in "api.github.com".split("."):
    q.append(len(label))
    q.extend(label.encode())
q.extend([0x00, 0x00, 0x01, 0x00, 0x01])
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.settimeout(2.5)
s.sendto(bytes(q), (server, 53))
data, _ = s.recvfrom(512)
sys.exit(0 if len(data) > 20 else 1)
PYEOF
}

echo "== DNS check =="
WORKING=()
for ns in "${CANDIDATES[@]}"; do
  if probe "$ns"; then
    echo "  ok    $ns"
    WORKING+=("$ns")
  else
    echo "  fail  $ns"
  fi
done

if [ "$TEST_ONLY" = "1" ]; then
  if [ ${#WORKING[@]} -eq 0 ]; then
    echo "no resolver answered" >&2
    exit 1
  fi
  exit 0
fi

if [ ${#WORKING[@]} -eq 0 ]; then
  echo "error: no public resolver answered; check the network first" >&2
  exit 1
fi

if [ -s "$TARGET" ] && [ "$FORCE" != "1" ]; then
  echo "== $TARGET exists (use --force to rewrite) =="
  cat "$TARGET"
  exit 0
fi

mkdir -p "$(dirname "$TARGET")"
{
  echo "# Written by opencode-bionic fix-termux-dns.sh"
  for ns in "${WORKING[@]}"; do
    echo "nameserver $ns"
  done
  echo "options timeout:2 attempts:2"
} > "$TARGET.tmp"
mv "$TARGET.tmp" "$TARGET"
chmod 0644 "$TARGET"
echo "== wrote $TARGET =="
cat "$TARGET"

if [ -d /etc ] && [ -w /etc ] && [ ! -s /etc/resolv.conf ]; then
  cp "$TARGET" /etc/resolv.conf 2>/dev/null && echo "== also wrote /etc/resolv.conf ==" || true
fi
