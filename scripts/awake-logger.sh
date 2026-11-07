#!/bin/sh
# Awake logger for the M0 proof spike (docs/spike/m0-proof-runbook.md).
#
# Appends one line every 10 s: epoch seconds, local time, lid state, power
# source and battery level. A sleeping Mac writes nothing, so any gap much
# longer than 10 s means it slept. Everything it runs is read-only, and it holds
# no keep-awake request, so it can't keep the Mac awake itself.
#
# usage: awake-logger.sh [log-file]          log until Ctrl-C
#        awake-logger.sh --gaps [log-file]   list gaps longer than 30 s
#
# The log file defaults to ~/wns-awake.log.

set -eu

if [ "${1:-}" = "--gaps" ]; then
  log="${2:-$HOME/wns-awake.log}"
  awk 'NR > 1 && $1 - prev > 30 { printf "gap of %d s before %s\n", $1 - prev, $2; gaps++ }
       { prev = $1 }
       END { if (!gaps) print "no gaps over 30 s in " NR " lines" }' "$log"
  exit 0
fi

log="${1:-$HOME/wns-awake.log}"
echo "logging to $log every 10 s; Ctrl-C to stop"

while :; do
  lid=$(ioreg -r -k AppleClamshellState -d 1 | awk '/"AppleClamshellState"/ { print ($3 == "Yes") ? "closed" : "open" }')
  batt=$(pmset -g batt)
  case "$batt" in
    *"AC Power"*) power=AC ;;
    *"Battery Power"*) power=battery ;;
    *) power=unknown ;;
  esac
  percent=$(printf '%s\n' "$batt" | grep -Eo '[0-9]+%' | head -n 1)
  printf '%s %s lid=%s power=%s battery=%s\n' \
    "$(date +%s)" "$(date +%Y-%m-%dT%H:%M:%S%z)" "${lid:-unknown}" "$power" "${percent:-unknown}" >>"$log"
  sleep 10
done
