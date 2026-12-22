#!/bin/bash
# Costruisce e firma prodotti/Staysaid.app. Non installa e non apre niente.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSIONE=0.20.0
# Aggiornamenti (Sparkle): la meta' pubblica della chiave EdDSA; la privata sta nel portachiavi (account «vocely»).
CHIAVE_AGGIORNAMENTI="q/Cvfgnv/AR+gu79C12gfLaBV4tUqqvJasLSgfCMVKE="
ELENCO_AGGIORNAMENTI="https://github.com/giacolaiacomo/staysaid/releases/latest/download/appcast.xml"

swift build -c release
BIN="$(swift build -c release --show-bin-path)"
APP=${PRODOTTI:-prodotti}/Staysaid.app
CONTENTS="$APP/Contents"

rm -rf "$APP"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Frameworks"
cp "$BIN/Voce" "$CONTENTS/MacOS/Staysaid"
cp "$BIN/voce-motore" "$CONTENTS/MacOS/"
cp "$BIN/vocely-mcp" "$CONTENTS/MacOS/"
ditto --norsrc --noextattr "$BIN/CTranscribe.framework" "$CONTENTS/Frameworks/CTranscribe.framework"
rm -rf "$CONTENTS/Frameworks/CTranscribe.framework/Versions/A/Headers" \
       "$CONTENTS/Frameworks/CTranscribe.framework/Versions/A/Modules" \
       "$CONTENTS/Frameworks/CTranscribe.framework/Headers" \
       "$CONTENTS/Frameworks/CTranscribe.framework/Modules"
# Il motore cerca il framework accanto a se' in sviluppo, in Contents/Frameworks nel pacchetto.
install_name_tool -add_rpath "@executable_path/../Frameworks" "$CONTENTS/MacOS/voce-motore"

# Sparkle, senza i servizi XPC: Staysaid non e' in sandbox.
SPARKLE="$CONTENTS/Frameworks/Sparkle.framework"
ditto --norsrc --noextattr .build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework "$SPARKLE"
rm -rf "$SPARKLE/Versions/B/XPCServices" "$SPARKLE/XPCServices"

# Icona dell'app, disegnata dallo stesso segno della barra dei menu.
mkdir -p "$CONTENTS/Resources"
ICONE="$(mktemp -d)"
"$BIN/voce-icona" "$ICONE" >/dev/null
iconutil -c icns "$ICONE/Voce.iconset" -o "$CONTENTS/Resources/Staysaid.icns"
rm -rf "$ICONE"

# Lingue: inglese di base, italiano per chi ha il Mac in italiano.
mkdir -p "$CONTENTS/Resources/Caratteri"
cp risorse/Caratteri/BricolageGrotesque.ttf risorse/Caratteri/OFL.txt "$CONTENTS/Resources/Caratteri/"
python3 scripts/traduzioni.py "$CONTENTS/Resources"
for f in "$CONTENTS"/Resources/*.lproj/*.strings; do plutil -lint -s "$f"; done

cat > "$CONTENTS/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleIdentifier</key><string>it.gianlucola.vocely</string>
	<key>CFBundleName</key><string>Staysaid</string>
	<key>CFBundleDisplayName</key><string>Staysaid</string>
	<key>CFBundleExecutable</key><string>Staysaid</string>
	<key>CFBundleIconFile</key><string>Staysaid</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
	<key>CFBundleShortVersionString</key><string>__VERSIONE__</string>
	<key>CFBundleVersion</key><string>__BUILD__</string>
	<key>CFBundleDevelopmentRegion</key><string>en</string>
	<key>CFBundleLocalizations</key><array><string>en</string><string>it</string></array>
	<key>LSMinimumSystemVersion</key><string>15.0</string>
	<key>LSUIElement</key><true/>
	<key>NSHighResolutionCapable</key><true/>
	<key>NSMicrophoneUsageDescription</key><string>Staysaid uses the microphone to transcribe what you dictate.</string>
	<key>NSCalendarsFullAccessUsageDescription</key><string>Staysaid reads the title of the current event to name the meeting you record.</string>
	<key>NSAudioCaptureUsageDescription</key><string>Staysaid records call audio to transcribe your meetings.</string>
</dict>
</plist>
PLIST
plutil -replace CFBundleShortVersionString -string "$VERSIONE" "$CONTENTS/Info.plist"
plutil -replace CFBundleVersion -string "$(scripts/numero-build.sh "$VERSIONE")" "$CONTENTS/Info.plist"
# Solo la versione di rilascio si aggiorna da sola: quella di tutti i giorni ha un'altra firma e si installa da qui.
if [ "${FIRMA:-}" = "Developer ID Application" ]; then
    plutil -insert SUFeedURL -string "$ELENCO_AGGIORNAMENTI" "$CONTENTS/Info.plist"
    plutil -insert SUPublicEDKey -string "$CHIAVE_AGGIORNAMENTI" "$CONTENTS/Info.plist"
    plutil -insert SUEnableAutomaticChecks -bool true "$CONTENTS/Info.plist"
fi
plutil -lint -s "$CONTENTS/Info.plist"

LAVORO="$(mktemp -d)"
trap 'rm -rf "$LAVORO"' EXIT
cat > "$LAVORO/voce.entitlements" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>com.apple.security.device.audio-input</key><true/>
	<key>com.apple.security.personal-information.calendars</key><true/>
</dict>
</plist>
PLIST

# Identita' per hash; l'hash non si stampa. Di base quella di sviluppo, che tiene i permessi gia' dati su questo Mac;
# il rilascio passa FIRMA="Developer ID Application".
FIRMA="${FIRMA:-Apple Development}"
IDENTITA="$(security find-identity -v -p codesigning | awk -v f="$FIRMA" 'index($0, f) && $2 ~ /^[0-9A-F]{40}$/ { print $2; exit }')"
MARCA=""
if [ "$FIRMA" = "Developer ID Application" ]; then MARCA="--timestamp"; fi
if [ -z "$IDENTITA" ]; then
    if [ "$FIRMA" = "Developer ID Application" ]; then
        echo "pacchetto: nessuna identita' di firma «${FIRMA}» nel portachiavi" >&2
        exit 1
    fi
    # Chi costruisce dal codice senza un certificato Apple: firma locale. L'app gira su questo Mac;
    # macOS richiede i permessi a ogni nuova costruzione.
    echo "pacchetto: nessun certificato «${FIRMA}», firmo in locale (ad hoc)" >&2
    IDENTITA="-"
fi

xattr -cr "$APP"
codesign --force $MARCA --options runtime --sign "$IDENTITA" "$CONTENTS/Frameworks/CTranscribe.framework"
# Sparkle si firma da dentro a fuori, come dice la sua documentazione.
codesign --force $MARCA --options runtime --sign "$IDENTITA" "$SPARKLE/Versions/B/Autoupdate"
codesign --force $MARCA --options runtime --sign "$IDENTITA" "$SPARKLE/Versions/B/Updater.app"
codesign --force $MARCA --options runtime --sign "$IDENTITA" "$SPARKLE"
codesign --force $MARCA --options runtime --sign "$IDENTITA" "$CONTENTS/MacOS/voce-motore"
codesign --force $MARCA --options runtime --sign "$IDENTITA" "$CONTENTS/MacOS/vocely-mcp"
codesign --force $MARCA --options runtime --entitlements "$LAVORO/voce.entitlements" --sign "$IDENTITA" "$APP"
codesign --verify --deep --strict "$APP"
echo "pacchetto: $APP firmata"
