#!/usr/bin/env bash
# ghidra-worker コンテナ内で実行する検証（verify-ghidra-worker から呼ばれる）。
#
# このファイルは workspaces 経由でコンテナに見えるので、クォートの
# 二重展開に悩まされずに書ける。コンテナ内は PATH が通っていないので
# SW を明示する。root ではなく worker (uid 1000) で走らせる:
# ghidra-cache の所有が uid 1000 になることを確認するのが目的。
set -uo pipefail
SW=/run/current-system/sw/bin
fail=0
ok()   { printf 'PASS  %s\n' "$*"; }
bad()  { printf 'FAIL  %s\n' "$*"; fail=$((fail + 1)); }
info() { printf '      %s\n' "$*"; }

echo "=== identity ==="
$SW/id worker

echo "=== mounts ==="
for m in /workspaces /artifacts /ghidra-cache; do
  if $SW/mountpoint -q "$m"; then
    printf 'PASS  %s (%s)\n' "$m" "$($SW/stat -c %U:%G:%a "$m")"
  else
    bad "$m is not mounted"
  fi
done

echo "=== artifact ==="
target=$($SW/find /artifacts -type f -name '*.dll' -print -quit)
if [ -n "$target" ]; then
  ok "$($SW/stat -c '%n %s bytes' "$target")"
else
  bad "no artifact under /artifacts"
  printf 'pass=%d fail=%d\n' 0 "$fail"
  exit 3
fi

echo "=== egress must be blocked (TCP, not DNS) ==="
egress=$($SW/python3 - <<'EOF'
import socket
try:
    s = socket.socket(); s.settimeout(5)
    s.connect(('93.184.216.34', 80))
    print('OPEN')
except OSError as e:
    print('BLOCKED', type(e).__name__)
EOF
)
case "$egress" in
  *BLOCKED*) ok "egress blocked ($egress)" ;;
  *OPEN*)    bad "egress is OPEN" ;;
  *)         bad "egress test inconclusive: $egress" ;;
esac

echo "=== internal names ==="
for pair in mcp:10.42.225.254 ghidra:10.42.225.3 wine:10.42.225.4; do
  n=${pair%%:*}; want=${pair##*:}
  got=$($SW/getent hosts "$n.syoch.org" | $SW/awk '{print $1}' | $SW/head -1)
  if [ "$got" = "$want" ]; then
    ok "$n.syoch.org -> $want"
  else
    bad "$n.syoch.org -> '${got}' (want $want)"
  fi
done

echo "=== pyGhidra (warm/cold) ==="
export GHIDRA_INSTALL_DIR=$($SW/dirname $($SW/readlink -f $SW/ghidra))
printf '      GHIDRA_INSTALL_DIR=%s\n' "$GHIDRA_INSTALL_DIR"
if [ ! -f "$GHIDRA_INSTALL_DIR/Ghidra/application.properties" ]; then
  bad "application.properties not found under GHIDRA_INSTALL_DIR"
  printf '\npass/fail summary: fail=%d\n' "$fail"
  exit 1
fi

start=$($SW/date +%s)
$SW/python3 /workspaces/ghidra-selftest.py "$target" /ghidra-cache
cold=$($SW/date +%s)

$SW/python3 /workspaces/ghidra-selftest.py "$target" /ghidra-cache
warm=$($SW/date +%s)

cold_s=$((cold - start))
warm_s=$((warm - cold))
if [ "$warm_s" -le "$cold_s" ]; then
  ok "cold ${cold_s}s, warm ${warm_s}s (cache reuse did not regress)"
else
  info "cold ${cold_s}s, warm ${warm_s}s (timing only)"
fi

echo "=== cache ownership (must be uid 1000, not root) ==="
owner=$($SW/stat -c %u /ghidra-cache)
if [ "$owner" = "1000" ]; then
  ok "ghidra-cache owned by uid 1000"
else
  bad "ghidra-cache owned by uid $owner"
fi

printf 'fail=%d\n' "$fail"
[ "$fail" -eq 0 ]
