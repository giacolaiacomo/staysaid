#!/bin/bash
# Il numero di build di una versione, quello che Sparkle confronta: 0.11.0 -> 11000.
set -euo pipefail
v="${1:?uso: numero-build.sh MAGGIORE.MINORE.PATCH}"
[[ "$v" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]] || { echo "numero-build: «$v» non e' MAGGIORE.MINORE.PATCH" >&2; exit 2; }
echo $(( 10#${BASH_REMATCH[1]} * 1000000 + 10#${BASH_REMATCH[2]} * 1000 + 10#${BASH_REMATCH[3]} ))
