#!/bin/bash
# Fa prodotti/Vocely.dmg da dare ad altri (firma Developer ID, notarizzazione di Apple, ricevuta attaccata)
# e prodotti/appcast.xml, l'elenco che l'app legge per aggiornarsi. I due file vanno nel rilascio v<versione> su GitHub.
# Non installa niente su questo Mac e non pubblica niente.
#
# Una volta sola, a mano (chiede la password per le app di appleid.apple.com e la tiene nel portachiavi):
#   xcrun notarytool store-credentials voce-notary --apple-id <la tua mail Apple> --team-id 853ZZ3CH23
set -euo pipefail
cd "$(dirname "$0")/.."

PROFILO=voce-notary
FIRMA="Developer ID Application" scripts/pacchetto.sh
APP=prodotti/Vocely.app
VERSIONE="$(defaults read "$PWD/$APP/Contents/Info" CFBundleShortVersionString)"
DMG="prodotti/Vocely.dmg"

BANCO="$(mktemp -d)"
trap 'rm -rf "$BANCO"' EXIT
ditto "$APP" "$BANCO/Vocely.app"
ln -s /Applications "$BANCO/Applications"
rm -f "$DMG"
hdiutil create -quiet -volname "Vocely" -srcfolder "$BANCO" -format UDZO "$DMG"

IDENTITA="$(security find-identity -v -p codesigning | awk 'index($0, "Developer ID Application") && $2 ~ /^[0-9A-F]{40}$/ { print $2; exit }')"
codesign --force --timestamp --sign "$IDENTITA" "$DMG"

if ! xcrun notarytool history --keychain-profile "$PROFILO" >/dev/null 2>&1; then
    echo "rilascio: $DMG e' firmata ma NON notarizzata: mancano le credenziali «${PROFILO}» (vedi in testa a questo script)." >&2
    exit 2
fi
xcrun notarytool submit "$DMG" --keychain-profile "$PROFILO" --wait
xcrun stapler staple "$DMG"
spctl -a -t open --context context:primary-signature -v "$DMG"

# L'elenco degli aggiornamenti: una voce sola, firmata con la chiave EdDSA del portachiavi (dopo la ricevuta, che cambia il file).
REPO="https://github.com/giacolaiacomo/vocely"
FIRMA_EDDSA="$(.build/artifacts/sparkle/Sparkle/bin/sign_update --account vocely "$DMG")"
[[ "$FIRMA_EDDSA" =~ sparkle:edSignature=\"[^\"]+\"\ length=\"[0-9]+\" ]] || { echo "rilascio: firma dell'aggiornamento inattesa" >&2; exit 1; }
cat > prodotti/appcast.xml <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Vocely</title>
    <link>$REPO</link>
    <item>
      <title>Vocely $VERSIONE</title>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <sparkle:version>$(scripts/numero-build.sh "$VERSIONE")</sparkle:version>
      <sparkle:shortVersionString>$VERSIONE</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>15.0</sparkle:minimumSystemVersion>
      <sparkle:releaseNotesLink>$REPO/releases/tag/v$VERSIONE</sparkle:releaseNotesLink>
      <enclosure url="$REPO/releases/download/v$VERSIONE/Vocely.dmg" $FIRMA_EDDSA type="application/octet-stream"/>
    </item>
  </channel>
</rss>
XML
xmllint --noout prodotti/appcast.xml
echo "rilascio: $DMG e prodotti/appcast.xml pronti (versione $VERSIONE)"
