#!/bin/sh
# Run tests/stress.lua in the real Neovim TUI inside a detached tmux session
# (180x50), sample nvim's CPU, print results + a screen capture.
set -e
DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${TMPDIR:-/tmp}/up-stress-$$.json"
NAME="up-stress-$$"
SECS="${1:-10}"
tmux new-session -d -s "$NAME" -x 180 -y 50 \
  "UP_MUTE=1 UP_NO_IDE=1 UP_TMUX=$NAME UP_STRESS_OUT=$OUT UP_STRESS_SECS=$SECS NVIM_APPNAME=ultraprompt-poc-test nvim -u '$DIR/init.lua' -c 'luafile $DIR/tests/stress.lua'"
sleep 2
PID=$(pgrep -f "luafile $DIR/tests/stress.lua" | head -1)
CPU=""
i=0
while [ $i -lt $((SECS - 3)) ] && kill -0 "$PID" 2>/dev/null; do
  CPU="$CPU $(ps -o %cpu= -p "$PID" | tr -d ' ')"
  sleep 1; i=$((i+1))
done
while tmux has-session -t "$NAME" 2>/dev/null; do sleep 0.5; done
echo "nvim CPU% samples:$CPU"
cat "$OUT"; echo
echo "---- screen at t=$((SECS/2))s ----"
cat "$OUT.screen"
rm -f "$OUT" "$OUT.screen"
