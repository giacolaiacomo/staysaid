#!/bin/zsh
# Measures what Staysaid costs on this Mac: disk, memory and CPU at rest,
# transcription speed and memory under load. Prints a Markdown report.
#
#   scripts/misura.sh [/path/to/Staysaid.app]
#   MINUTI=10 scripts/misura.sh        a shorter meeting, for a quick run
#
# The audio is a synthetic voice made on the spot with `say`: nothing of yours
# is read or recorded. The engine is run on its own, next to a Staysaid that
# may be open; close other heavy apps for steadier numbers.
set -eu

APP=${1:-/Applications/Staysaid.app}
MOTORE="$APP/Contents/MacOS/staysaid-engine"
MODELLI="$HOME/Library/Application Support/Staysaid/modelli"
MODELLO="$MODELLI/cohere-transcribe-2.0-Q8_0.gguf"
PARLANTI="$MODELLI/Nemotron-3-Diarization-Q8_0.gguf"
[[ -x "$MOTORE" ]] || { echo "No engine at $MOTORE" >&2; exit 1 }
[[ -f "$MODELLO" ]] || { echo "Model missing: open Staysaid once so it downloads it." >&2; exit 1 }

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

mb() { echo $(( ($1 + 524288) / 1048576 )) }
# System memory that cannot be paged out, in MB: the model lands here while an engine is alive.
bloccata() { vm_stat | awk '/Pages wired/ { gsub("\\.", "", $NF); printf "%d", $NF * 16384 / 1048576 }' }
millisecondi() { grep -o '"millisecondi":[0-9]*' "$1" | cut -d: -f2 }
richiesta() { # id, wav, extra fields
  printf '{"id":"00000000-0000-0000-0000-0000000000%s","audio":"%s","stile":"pulito","lingua":"en"%s}\n' "$1" "$2" "${3:-}"
}
picco() { awk '/peak memory footprint/ { print $1 }' "$1" }

# --- audio ------------------------------------------------------------------
FRASE="The meeting starts at ten and the first point is the plan for next week. We have three new requests and two are already assigned. Please update the shared calendar after every change, and send me the draft before Friday."
say -o "$T/breve.aiff" "$FRASE $FRASE"
: > "$T/lungo.txt"
# About an hour of speech, unless MINUTI asks for less.
for i in {1..$(( ${MINUTI:-60} * 5 ))}; do echo "$FRASE" >> "$T/lungo.txt"; done
say -o "$T/lungo.aiff" -f "$T/lungo.txt"
for n in breve lungo; do afconvert -f WAVE -d LEI16@16000 -c 1 "$T/$n.aiff" "$T/$n.wav"; done
secondi() { echo $(( ($(stat -f %z "$1") - 44) / 32000 )) }
S_BREVE=$(secondi "$T/breve.wav"); S_LUNGO=$(secondi "$T/lungo.wav")

# --- report -----------------------------------------------------------------
echo "## Staysaid $(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")"
echo
echo "$(sysctl -n machdep.cpu.brand_string), $(( $(sysctl -n hw.memsize) / 1073741824 )) GB, macOS $(sw_vers -productVersion), $(date +%Y-%m-%d)"
echo
echo "| | |"
echo "|---|---|"
echo "| App on disk | $(du -sm "$APP" | cut -f1) MB |"
echo "| Models on disk | $(du -sm "$MODELLI" | cut -f1) MB |"

# At rest: every process of an open Staysaid, as Activity Monitor counts them.
PIDS=($(ps -Ao pid=,comm= | awk -v app="$APP/Contents/MacOS/" 'index($0, app) { print $1 }'))
if (( ${#PIDS} )); then
  FILTRO=(); for p in $PIDS; do FILTRO+=(-pid $p); done
  top -l 2 -s 5 $FILTRO -stats command,cpu,mem 2>/dev/null |
    awk '/^COMMAND/ { giro++; next } giro == 2 && NF == 3 { sub(/[+-]$/, "", $3); printf "| At rest: %s | %s, %s%% CPU |\n", $1, $3, $2 }'
else
  echo "| At rest | Staysaid is not open: not measured |"
fi

# Dictation: five in a row in one engine, the first also loads the model.
# The engine is kept alive through a pipe until system memory has been read.
PRIMA=$(bloccata)
mkfifo "$T/canale"
/usr/bin/time -l "$MOTORE" "$MODELLO" < "$T/canale" > "$T/dettature.json" 2> "$T/dettature.txt" &
exec 3> "$T/canale"
for i in 11 12 13 14 15; do richiesta $i "$T/breve.wav" >&3; done
for giro in {1..240}; do
  (( $(grep -c millisecondi "$T/dettature.json" 2>/dev/null || true) >= 5 )) && break
  sleep 0.5
done
sleep 2
DURANTE=$(bloccata)
exec 3>&-
wait
MEDIANA=$(millisecondi "$T/dettature.json" | sort -n | sed -n 3p)
echo "| Dictation of $S_BREVE s, model loaded | $MEDIANA ms (median of 5) |"
echo "| Engine memory while dictating | $(mb $(picco "$T/dettature.txt")) MB peak |"
echo "| Model memory while the engine is alive | about $(( DURANTE - PRIMA )) MB, held by the system for the GPU and not listed under Staysaid |"

# A meeting: every word with its time, then who speaks.
ARGOMENTI=("$MODELLO"); [[ -f "$PARLANTI" ]] && ARGOMENTI+=("$PARLANTI")
{ richiesta 21 "$T/lungo.wav" ',"compito":"parole"'; [[ -f "$PARLANTI" ]] && richiesta 22 "$T/lungo.wav" ',"compito":"turni"' } |
  /usr/bin/time -l "$MOTORE" $ARGOMENTI > "$T/riunione.json" 2> "$T/riunione.txt"
MS=($(millisecondi "$T/riunione.json"))
echo "| $(( S_LUNGO / 60 )) minutes of meeting, words with their times | $(( MS[1] / 1000 )) s ($(( S_LUNGO * 1000 / MS[1] ))× real time) |"
(( ${#MS} > 1 )) && echo "| Speakers on the same audio | $(( MS[2] / 1000 )).$(( MS[2] % 1000 / 100 )) s |"
echo "| Engine memory on the meeting | $(mb $(picco "$T/riunione.txt")) MB peak |"
CPU=$(awk '/ real / { printf "%d", ($3 + $5) * 100 / $1 }' "$T/riunione.txt")
echo "| CPU on the meeting | $CPU% of one core; the rest is done by the GPU |"
