#!/bin/sh
# Child-process cleanup for ULTRAPROMPT (see lua/up/reaper.lua).
#
#   reaper.sh watch <nvim pid> <file>   every second, record every process
#       descended from Neovim (pid|start time) in <file>; once Neovim is gone,
#       end whatever is still running from the last record.
#   reaper.sh reap <file>               end the processes recorded in <file>
#
# A process is only signalled if its start time still matches the record, so
# a reused pid is never touched. TERM first, KILL after 2s for survivors.

set -u
MODE="$1"

# Descendants of $1 (excluding the subtree of $2): "pid|lstart" lines.
snapshot() {
  ps -A -o pid=,ppid=,lstart= 2>/dev/null | awk -v root="$1" -v skip="$2" '
    { pid[NR] = $1; ppid[NR] = $2; $1 = ""; $2 = ""; sub(/^ +/, ""); start[NR] = $0 }
    END {
      keep[root] = 1; grew = 1
      while (grew) {
        grew = 0
        for (i = 1; i <= NR; i++)
          if (!(pid[i] in keep) && (ppid[i] in keep) && pid[i] != skip) { keep[pid[i]] = 1; grew = 1 }
      }
      for (i = 1; i <= NR; i++) if (pid[i] != root && (pid[i] in keep)) print pid[i] "|" start[i]
    }'
}

# Signal every recorded process whose start time still matches.
# Prints the pids it signalled.
signal() {
  sig="$1"; file="$2"
  grep -v '^watchdog ' "$file" 2>/dev/null | while IFS='|' read -r pid start; do
    [ -n "$pid" ] || continue
    now=$(ps -o lstart= -p "$pid" 2>/dev/null | awk '{ $1 = $1; print }')
    [ "$now" = "$start" ] || continue
    kill -"$sig" "$pid" 2>/dev/null && echo "$pid"
  done
}

reap() {
  file="$1"
  [ -f "$file" ] || exit 0
  n=$(signal TERM "$file" | wc -l | tr -d ' ')
  if [ "$n" -gt 0 ]; then
    sleep 2
    signal KILL "$file" >/dev/null
  fi
  rm -f "$file"
  echo "$n"
}

case "$MODE" in
  watch)
    NVIM="$2"; FILE="$3"
    while kill -0 "$NVIM" 2>/dev/null; do
      { echo "watchdog $$"; snapshot "$NVIM" "$$"; } > "$FILE.tmp" && mv "$FILE.tmp" "$FILE"
      sleep 1
    done
    reap "$FILE" >/dev/null
    ;;
  reap) reap "$2" ;;
  *) echo "usage: reaper.sh watch <pid> <file> | reap <file>" >&2; exit 2 ;;
esac
