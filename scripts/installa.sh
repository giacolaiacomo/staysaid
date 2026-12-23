#!/bin/zsh
# Installs prodotti/Staysaid.app into /Applications keeping the same app folder.
# Open at login finds the app by folder: if the folder is removed and recreated
# (rm + copy), at the next login Staysaid does not start until you reopen it by hand.
# The files inside are replaced one by one: an already open Staysaid carries on with its own.
set -euo pipefail
cd "$(dirname "$0")/.."
sorgente=prodotti/Staysaid.app
# Whoever already has the app under the old name updates it there: permissions and open at login follow that folder.
destinazione=/Applications/Staysaid.app
[[ -d /Applications/Vocely.app ]] && destinazione=/Applications/Vocely.app

codesign --verify --deep --strict "$sorgente"
if [[ -d $destinazione ]]; then
  rsync -a --delete "$sorgente/" "$destinazione/"
else
  ditto "$sorgente" "$destinazione"
fi
codesign --verify --deep --strict "$destinazione"
echo "installa: Staysaid $(defaults read "$destinazione/Contents/Info.plist" CFBundleShortVersionString) in $destinazione"
