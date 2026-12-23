#!/bin/bash
# Rebuilds the README images in docs/ from the English screenshots with fake data: scripts/immagini.sh <--anteprima folder> [image…]
# With names after the folder (recap, hero, …) only those images are rebuilt.
# Needs Google Chrome. The screenshots: STAYSAID_DATI=<test folder> Staysaid --anteprima <folder> -AppleLanguages "(en)"
set -euo pipefail
A="$(cd "${1:?uso: immagini.sh <cartella delle anteprime> [immagine…]}" && pwd)"
shift
SOLO=" $* "
cd "$(dirname "$0")/.."
B="$(mktemp -d)"
trap 'rm -rf "$B"' EXIT
una() {
    cat > "$B/$2.html" <<HTML
<!doctype html><meta charset=utf-8><style>
body{margin:0;width:1280px;height:860px;display:flex;align-items:center;justify-content:center;background:linear-gradient(135deg,#E9DCC8 0%,#E6B9A2 55%,#D9694C 100%)}
img{width:1080px;border-radius:14px;box-shadow:0 40px 90px rgba(60,25,10,.38),0 0 0 1px rgba(40,20,10,.18)}
</style><img src="file://$A/finestra-$1.png">
HTML
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new --disable-gpu --hide-scrollbars --user-data-dir="$B/p-$2" \
        --force-device-scale-factor=1.5 --window-size=1280,860 --virtual-time-budget=1500 --screenshot="$B/$2.png" "file://$B/$2.html" >/dev/null 2>&1
    cp "$B/$2.png" "docs/$2.png"
}
P=()
for c in lettore:hero riunioni:meetings dettature:dictations impostazioni:settings dizionario:dictionary cerca:search revisione:voices recap:recap; do
    [ "$SOLO" = "  " ] || [[ "$SOLO" == *" ${c##*:} "* ]] || continue
    una "${c%%:*}" "${c##*:}" & P+=($!)
done
for p in "${P[@]}"; do wait "$p"; done
