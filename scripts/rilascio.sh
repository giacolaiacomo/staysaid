#!/bin/bash
# Builds prodotti/Staysaid.dmg to give to others (Developer ID signature, Apple notarization, stapled ticket)
# and prodotti/appcast.xml, the list the app reads to update itself. Both files go into the v<versione> release on GitHub.
# Installs nothing on this Mac and publishes nothing.
#
# Once only, by hand (asks for the app-specific password from appleid.apple.com and keeps it in the keychain):
#   xcrun notarytool store-credentials voce-notary --apple-id <your Apple email> --team-id 853ZZ3CH23
set -euo pipefail
cd "$(dirname "$0")/.."

PROFILO=voce-notary
FIRMA="Developer ID Application" scripts/pacchetto.sh
APP=${PRODOTTI:-prodotti}/Staysaid.app
VERSIONE="$(defaults read "$PWD/$APP/Contents/Info" CFBundleShortVersionString)"
DMG="${PRODOTTI:-prodotti}/Staysaid.dmg"

# This version's release notes, from CHANGELOG.md: they go into the update window and the GitHub release.
awk -v v="## $VERSIONE" '$0 == v { dentro = 1; next } /^## / { dentro = 0 } dentro && NF' CHANGELOG.md > ${PRODOTTI:-prodotti}/novita.md
[ -s ${PRODOTTI:-prodotti}/novita.md ] || { echo "rilascio: manca la sezione «## $VERSIONE» in CHANGELOG.md" >&2; exit 1; }
NOVITA="<ul>$(sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's|^- \(.*\)$|<li>\1</li>|' ${PRODOTTI:-prodotti}/novita.md)</ul>"

if ! xcrun notarytool history --keychain-profile "$PROFILO" >/dev/null 2>&1; then
    echo "rilascio: mancano le credenziali «${PROFILO}» per la notarizzazione (vedi in testa a questo script)." >&2
    exit 2
fi

# The app first, with the ticket stapled: it opens even offline.
BANCO="$(mktemp -d)"
trap 'rm -rf "$BANCO"' EXIT
ditto -c -k --keepParent "$APP" "$BANCO/Staysaid.zip"
xcrun notarytool submit "$BANCO/Staysaid.zip" --keychain-profile "$PROFILO" --wait
xcrun stapler staple "$APP"

# The DMG with its window: background, app on the left, Applications on the right.
rm -f "$DMG"
VENV=.build/dmgvenv
[ -x "$VENV/bin/dmgbuild" ] || { python3 -m venv "$VENV" && "$VENV/bin/pip" -q install dmgbuild; }
"$VENV/bin/dmgbuild" -s scripts/dmg-finestra.py -D app="$PWD/$APP" -D background="$PWD/risorse/dmg/background.png" "Staysaid" "$DMG" >/dev/null

IDENTITA="$(security find-identity -v -p codesigning | awk 'index($0, "Developer ID Application") && $2 ~ /^[0-9A-F]{40}$/ { print $2; exit }')"
codesign --force --timestamp --sign "$IDENTITA" "$DMG"

xcrun notarytool submit "$DMG" --keychain-profile "$PROFILO" --wait
xcrun stapler staple "$DMG"
spctl -a -t open --context context:primary-signature -v "$DMG"

# The update list: a single entry, signed with the EdDSA key from the keychain (after stapling, which changes the file).
REPO="https://github.com/giacolaiacomo/staysaid"
FIRMA_EDDSA="$(.build/artifacts/sparkle/Sparkle/bin/sign_update --account staysaid "$DMG")"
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
