#!/bin/sh
# Benchmark ULTRAPROMPT scenarios in the real Neovim TUI (tmux, 180x50, muted).
#   poc/tests/bench.sh [secs] [scenario ...]
# Prints one row per scenario: nvim CPU %, CPU % of child processes it
# spawned, main-loop lag, Lua heap. Plus startup time.
set -e
DIR="$(cd "$(dirname "$0")/.." && pwd)"
SECS="${1:-10}"; [ $# -gt 0 ] && shift
SCENARIOS="${*:-idle agents banner head slots juice donut dashboard}"
TMP="${TMPDIR:-/tmp}/up-bench-$$"
mkdir -p "$TMP"

# startup: best of 5, headless, to the end of startup
best=""
for i in 1 2 3 4 5; do
  UP_MUTE=1 UP_NO_IDE=1 NVIM_APPNAME=ultraprompt-poc-test nvim --headless --startuptime "$TMP/st" -u "$DIR/init.lua" -c 'qa!' >/dev/null 2>&1
  ms=$(grep 'NVIM STARTED' "$TMP/st" | tail -1 | awk '{print $1+0}')
  rm -f "$TMP/st"
  if [ -z "$best" ] || [ "$(echo "$ms < $best" | bc)" = 1 ]; then best=$ms; fi
done
printf '%-10s %s ms\n' startup "$best"

printf '%-10s %8s %9s %8s %8s %8s\n' scenario nvim% children% lag-p50 lag-p99 lua-KB
for sc in $SCENARIOS; do
  NAME="up-bench-$$-$sc"
  OUT="$TMP/$sc.json"
  tmux new-session -d -s "$NAME" -x 180 -y 50 \
    "UP_MUTE=1 UP_NO_IDE=1 UP_BENCH=$sc UP_BENCH_SECS=$SECS UP_BENCH_OUT=$OUT NVIM_APPNAME=ultraprompt-poc-test nvim -u '$DIR/init.lua' -c 'luafile $DIR/tests/bench.lua'"
  while tmux has-session -t "$NAME" 2>/dev/null; do sleep 0.3; done
  if [ -f "$OUT" ]; then
    python3 -I -c 'import json,sys; r=json.load(open(sys.argv[1])); print("%-10s %8.2f %9.2f %8.2f %8.2f %8d" % (r["scenario"], r["nvim_cpu_pct"], r["children_cpu_pct"], r["lag_p50_ms"], r["lag_p99_ms"], r["lua_kb"]))' "$OUT"
  else
    printf '%-10s failed\n' "$sc"
  fi
done
rm -rf "$TMP"
