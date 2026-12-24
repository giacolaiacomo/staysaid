#!/bin/bash
# Builds and signs prodotti/Staysaid.app. Doesn't install or open anything.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSIONE=${VERSIONE:-0.25.1}
# Updates (Sparkle): the public half of the EdDSA key; the private one is in the keychain (account «staysaid»).
CHIAVE_AGGIORNAMENTI="q/Cvfgnv/AR+gu79C12gfLaBV4tUqqvJasLSgfCMVKE="
ELENCO_AGGIORNAMENTI="https://github.com/giacolaiacomo/staysaid/releases/latest/download/appcast.xml"

swift build -c release
BIN="$(swift build -c release --show-bin-path)"
APP=${PRODOTTI:-prodotti}/Staysaid.app
CONTENTS="$APP/Contents"

rm -rf "$APP"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Frameworks"
cp "$BIN/Voce" "$CONTENTS/MacOS/Staysaid"
cp "$BIN/staysaid-engine" "$CONTENTS/MacOS/"
cp "$BIN/staysaid-mcp" "$CONTENTS/MacOS/"
ditto --norsrc --noextattr "$BIN/CTranscribe.framework" "$CONTENTS/Frameworks/CTranscribe.framework"
rm -rf "$CONTENTS/Frameworks/CTranscribe.framework/Versions/A/Headers" \
       "$CONTENTS/Frameworks/CTranscribe.framework/Versions/A/Modules" \
       "$CONTENTS/Frameworks/CTranscribe.framework/Headers" \
       "$CONTENTS/Frameworks/CTranscribe.framework/Modules"
# The engine looks for the framework next to itself in development, in Contents/Frameworks in the bundle.
install_name_tool -add_rpath "@executable_path/../Frameworks" "$CONTENTS/MacOS/staysaid-engine"

# The recap engine (llama.cpp's server, from scripts/prepara-recap.sh): the program in MacOS, its libraries in Frameworks.
# A build without it still works: the recap says the engine is missing. A release must have it.
RECAP="terze/llama/motore"
if [ -x "$RECAP/staysaid-recap" ]; then
    cp "$RECAP/staysaid-recap" "$CONTENTS/MacOS/"
    cp "$RECAP"/*.dylib "$CONTENTS/Frameworks/"
    install_name_tool -add_rpath "@executable_path/../Frameworks" "$CONTENTS/MacOS/staysaid-recap" 2>/dev/null
elif [ "${FIRMA:-}" = "Developer ID Application" ]; then
    echo "pacchetto: manca il motore del recap, lancia scripts/prepara-recap.sh" >&2
    exit 1
else
    echo "pacchetto: senza il motore del recap (scripts/prepara-recap.sh lo scarica)" >&2
fi

# Sparkle, without the XPC services: Staysaid isn't sandboxed.
SPARKLE="$CONTENTS/Frameworks/Sparkle.framework"
ditto --norsrc --noextattr .build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework "$SPARKLE"
rm -rf "$SPARKLE/Versions/B/XPCServices" "$SPARKLE/XPCServices"

# App icon, drawn from the same mark as the menu bar one.
mkdir -p "$CONTENTS/Resources"
ICONE="$(mktemp -d)"
"$BIN/voce-icona" "$ICONE" >/dev/null
iconutil -c icns "$ICONE/Voce.iconset" -o "$CONTENTS/Resources/Staysaid.icns"
rm -rf "$ICONE"

# Languages: English as base, Italian for those with the Mac in Italian.
mkdir -p "$CONTENTS/Resources/Caratteri"
cp risorse/Caratteri/BricolageGrotesque.ttf risorse/Caratteri/OFL.txt "$CONTENTS/Resources/Caratteri/"
python3 scripts/traduzioni.py "$CONTENTS/Resources"
for f in "$CONTENTS"/Resources/*.lproj/*.strings; do plutil -lint -s "$f"; done

cat > "$CONTENTS/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleIdentifier</key><string>it.gianlucola.staysaid</string>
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
	<key>CFBundleURLTypes</key><array><dict><key>CFBundleURLName</key><string>it.gianlucola.staysaid</string><key>CFBundleURLSchemes</key><array><string>staysaid</string></array></dict></array>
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
# Trials of the update can give the copy another identifier.
plutil -replace CFBundleIdentifier -string "${IDENTIFICATIVO:-it.gianlucola.staysaid}" "$CONTENTS/Info.plist"
plutil -replace CFBundleVersion -string "$(scripts/numero-build.sh "$VERSIONE")" "$CONTENTS/Info.plist"
# Only the release build updates itself: the everyday one has a different signature and is installed from here.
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

# Identity by hash; the hash isn't printed. Defaults to the development one, which keeps permissions already granted on this Mac;
# the release passes FIRMA="Developer ID Application".
FIRMA="${FIRMA:-Apple Development}"
IDENTITA="$(security find-identity -v -p codesigning | awk -v f="$FIRMA" 'index($0, f) && $2 ~ /^[0-9A-F]{40}$/ { print $2; exit }')"
MARCA=""
if [ "$FIRMA" = "Developer ID Application" ]; then MARCA="--timestamp"; fi
if [ -z "$IDENTITA" ]; then
    if [ "$FIRMA" = "Developer ID Application" ]; then
        echo "pacchetto: nessuna identita' di firma «${FIRMA}» nel portachiavi" >&2
        exit 1
    fi
    # Building from source without an Apple certificate: local signature. The app runs on this Mac;
    # macOS asks for permissions again at every new build.
    echo "pacchetto: nessun certificato «${FIRMA}», firmo in locale (ad hoc)" >&2
    IDENTITA="-"
fi

xattr -cr "$APP"
codesign --force $MARCA --options runtime --sign "$IDENTITA" "$CONTENTS/Frameworks/CTranscribe.framework"
# Sparkle is signed from the inside out, as its documentation says.
codesign --force $MARCA --options runtime --sign "$IDENTITA" "$SPARKLE/Versions/B/Autoupdate"
codesign --force $MARCA --options runtime --sign "$IDENTITA" "$SPARKLE/Versions/B/Updater.app"
codesign --force $MARCA --options runtime --sign "$IDENTITA" "$SPARKLE"
codesign --force $MARCA --options runtime --sign "$IDENTITA" "$CONTENTS/MacOS/staysaid-engine"
if [ -f "$CONTENTS/MacOS/staysaid-recap" ]; then
    for L in "$CONTENTS"/Frameworks/*.dylib; do codesign --force $MARCA --options runtime --sign "$IDENTITA" "$L"; done
    codesign --force $MARCA --options runtime --sign "$IDENTITA" "$CONTENTS/MacOS/staysaid-recap"
fi
codesign --force $MARCA --options runtime --sign "$IDENTITA" "$CONTENTS/MacOS/staysaid-mcp"
codesign --force $MARCA --options runtime --entitlements "$LAVORO/voce.entitlements" --sign "$IDENTITA" "$APP"
codesign --verify --deep --strict "$APP"
echo "pacchetto: $APP firmata"
