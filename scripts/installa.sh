#!/bin/zsh
# Installa prodotti/Vocely.app in /Applications tenendo la stessa cartella dell'app.
# L'apertura al login ritrova l'app per cartella: se la cartella viene tolta e rifatta
# (rm + copia), al login successivo Vocely non parte finché non la si riapre a mano.
# I file dentro si sostituiscono uno a uno: la Vocely già aperta continua con i suoi.
set -euo pipefail
cd "$(dirname "$0")/.."
sorgente=prodotti/Vocely.app
destinazione=/Applications/Vocely.app

codesign --verify --deep --strict "$sorgente"
if [[ -d $destinazione ]]; then
  rsync -a --delete "$sorgente/" "$destinazione/"
else
  ditto "$sorgente" "$destinazione"
fi
codesign --verify --deep --strict "$destinazione"
echo "installa: Vocely $(defaults read "$destinazione/Contents/Info.plist" CFBundleShortVersionString) in $destinazione"
