#!/bin/bash
# Fa prodotti/Staysaid.dmg da dare ad altri (firma Developer ID, notarizzazione di Apple, ricevuta attaccata)
# e prodotti/appcast.xml, l'elenco che l'app legge per aggiornarsi. I due file vanno nel rilascio v<versione> su GitHub.
# Non installa niente su questo Mac e non pubblica niente.
#
# Una volta sola, a mano (chiede la password per le app di appleid.apple.com e la tiene nel portachiavi):
#   xcrun notarytool store-credentials voce-notary --apple-id <la tua mail Apple> --team-id 853ZZ3CH23
set -euo pipefail
cd "$(dirname "$0")/.."

PROFILO=voce-notary
FIRMA="Developer ID Application" scripts/pacchetto.sh
APP=${PRODOTTI:-prodotti}/Staysaid.app
VERSIONE="$(defaults read "$PWD/$APP/Contents/Info" CFBundleShortVersionString)"
DMG="${PRODOTTI:-prodotti}/Staysaid.dmg"

# Le novita' di questa versione, da CHANGELOG.md: vanno nella finestra di aggiornamento e nel rilascio su GitHub.
awk -v v="## $VERSIONE" '$0 == v { dentro = 1; next } /^## / { dentro = 0 } dentro && NF' CHANGELOG.md > ${PRODOTTI:-prodotti}/novita.md
[ -s ${PRODOTTI:-prodotti}/novita.md ] || { echo "rilascio: manca la sezione «## $VERSIONE» in CHANGELOG.md" >&2; exit 1; }
NOVITA="<ul>$(sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's|^- \(.*\)$|<li>\1</li>|' ${PRODOTTI:-prodotti}/novita.md)</ul>"

if ! xcrun notarytool history --keychain-profile "$PROFILO" >/dev/null 2>&1; then
    echo "rilascio: mancano le credenziali «${PROFILO}» per la notarizzazione (vedi in testa a questo script)." >&2
    exit 2
fi

# Prima l'app, con la ricevuta attaccata: si apre anche senza rete.
BANCO="$(mktemp -d)"
trap 'rm -rf "$BANCO"' EXIT
ditto -c -k --keepParent "$APP" "$BANCO/Staysaid.zip"
xcrun notarytool submit "$BANCO/Staysaid.zip" --keychain-profile "$PROFILO" --wait
xcrun stapler staple "$APP"

# La DMG con la sua finestra: sfondo, app a sinistra, Applicazioni a destra.
rm -f "$DMG"
VENV=.build/dmgvenv
[ -x "$VENV/bin/dmgbuild" ] || { python3 -m venv "$VENV" && "$VENV/bin/pip" -q install dmgbuild; }
"$VENV/bin/dmgbuild" -s scripts/dmg-finestra.py -D app="$PWD/$APP" -D background="$PWD/risorse/dmg/background.png" "Staysaid" "$DMG" >/dev/null

IDENTITA="$(security find-identity -v -p codesigning | awk 'index($0, "Developer ID Application") && $2 ~ /^[0-9A-F]{40}$/ { print $2; exit }')"
codesign --force --timestamp --sign "$IDENTITA" "$DMG"

xcrun notarytool submit "$DMG" --keychain-profile "$PROFILO" --wait
xcrun stapler staple "$DMG"
spctl -a -t open --context context:primary-signature -v "$DMG"

# L'elenco degli aggiornamenti: una voce sola, firmata con la chiave EdDSA del portachiavi (dopo la ricevuta, che cambia il file).
REPO="https://github.com/giacolaiacomo/staysaid"
FIRMA_EDDSA="$(.build/artifacts/sparkle/Sparkle/bin/sign_update --account vocely "$DMG")"
[[ "$FIRMA_EDDSA" =~ sparkle:edSignature=\"[^\"]+\"\ length=\"[0-9]+\" ]] || { echo "rilascio: firma dell'aggiornamento inattesa" >&2; exit 1; }
cat > ${PRODOTTI:-prodotti}/appcast.xml <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Staysaid</title>
    <link>$REPO</link>
    <item>
      <title>Staysaid $VERSIONE</title>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <sparkle:version>$(scripts/numero-build.sh "$VERSIONE")</sparkle:version>
      <sparkle:shortVersionString>$VERSIONE</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>15.0</sparkle:minimumSystemVersion>
      <description><![CDATA[$NOVITA]]></description>
      <enclosure url="$REPO/releases/download/v$VERSIONE/Staysaid.dmg" $FIRMA_EDDSA type="application/octet-stream"/>
    </item>
  </channel>
</rss>
XML
xmllint --noout ${PRODOTTI:-prodotti}/appcast.xml
echo "rilascio: $DMG e ${PRODOTTI:-prodotti}/appcast.xml pronti (versione $VERSIONE)"
