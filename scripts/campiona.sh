#!/bin/zsh
# Samples what a running Staysaid costs: CPU, memory, energy impact.
# Reads numbers only (the same ones Activity Monitor shows), never audio or text.
#
#   scripts/campiona.sh <output.csv> [hours]
#
# One line every 3 seconds for each Staysaid process:
#   time, process, pid, cpu %, memory footprint, resident size, energy impact,
#   idle wake-ups, cpu time
set -u

USCITA=${1:?usage: campiona.sh <output.csv> [hours]}
ORE=${2:-8}
FINE=$(( $(date +%s) + ORE * 3600 ))

mkdir -p "$(dirname "$USCITA")"
[[ -s "$USCITA" ]] || echo "time,process,pid,cpu,footprint,resident,power,idle_wakeups,cpu_time" > "$USCITA"

while (( $(date +%s) < FINE )); do
  # The engine can be restarted by the app, so the list is read again every minute.
  # Matched on the executable path, so a shell that only mentions the app is left out.
  PIDS=($(ps -Ao pid=,comm= | awk '$2 ~ /Staysaid\.app\/Contents\/MacOS\// { print $1 }'))
  if (( ${#PIDS} == 0 )); then
    sleep 30
    continue
  fi
  FILTRO=()
  for p in $PIDS; do FILTRO+=(-pid $p); done
  # The first sample of every run has no CPU delta yet: it is dropped.
  top -l 21 -s 3 $FILTRO -stats pid,command,cpu,mem,rsize,power,idlew,time 2>/dev/null |
    awk -v OFS=, '
      /^20[0-9][0-9]\/[0-9][0-9]\/[0-9][0-9] / { ora = $1 " " $2; campione++ ; next }
      campione > 1 && $1 ~ /^[0-9]+$/ && NF >= 8 {
        gsub(/[+-]$/, "", $4); gsub(/[+-]$/, "", $5); gsub(/[+-]$/, "", $7)
        print ora, $2, $1, $3, $4, $5, $6, $7, $8
      }' >> "$USCITA"
done
