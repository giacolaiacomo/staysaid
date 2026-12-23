#!/bin/bash
# Puts servizio/ online on Cloudflare. The first time it also creates the GitHub App and the secrets; afterwards: --solo-codice.
set -euo pipefail
cd "$(dirname "$0")/../servizio"
# Cloudflare login kept apart: it doesn't touch that of other projects on this Mac.
CASA="$HOME/.vocely-cloudflare"
mkdir -p "$CASA"; chmod 700 "$CASA"
cf() { HOME="$CASA" npm_config_cache="$HOME/.npm" WRANGLER_SEND_METRICS=false npx -y wrangler@4 "$@"; }

if [ "${1:-}" != "--solo-codice" ]; then
    clear
    echo "Staysaid: il servizio che riceve le segnalazioni (si fa una volta sola)"
    echo
    echo "1. Cloudflare: si apre il browser. Entra con il TUO account, quello di gianlucola.it (non Pappa), e premi «Allow»."
    # Cloudflare waits for the yes only two minutes: start when the person is ready and retry until it goes through.
    until cf whoami 2>&1 | grep -q "You are logged in"; do
        echo
        read -r -p "   Premi Invio quando sei pronto: hai due minuti per premere «Allow» nel browser. "
        cf login >/dev/null 2>&1 || echo "   Tempo scaduto o accesso non riuscito: riproviamo."
    done
    cf whoami 2>&1 | grep -E "associated with|│" || true
    read -r -p "   E' l'account giusto? [s/n] " R
    if [ "$R" != "s" ]; then cf logout >/dev/null 2>&1 || true; echo "   Uscito. Cambia account su dash.cloudflare.com e riapri questo script."; exit 1; fi
    T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
    echo
    echo "2. GitHub: devi essere entrato come giacolaiacomo."
    python3 ../scripts/app-github.py "$T/segreti.json" giacolaiacomo vocely-segnalazioni
fi
echo
echo "3. Metto in linea il servizio…"
cf deploy
if [ -n "${T:-}" ]; then cf secret bulk "$T/segreti.json"; fi
echo
echo "Fatto. Puoi chiudere questa finestra e dire a Claude «fatto»."
