#!/bin/bash
# Baut "Foto-Sichtung.app" (Release) aus dem Swift-Paket.
#
#   ./build_app.sh                nur für diesen Mac
#   ./build_app.sh --weitergeben  für andere Macs: Intel und Apple-Chip, mit eingebautem exiftool,
#                                 zusätzlich verpackt als Foto-Sichtung.zip
#
# Liegen daneben die Aufräum-Skripte (../trash-review-tool/), kommen sie mit in die App. Nach Änderungen daran neu bauen.

set -euo pipefail
cd "$(dirname "$0")"

WEITERGEBEN=0
case "${1:-}" in
    "") ;;
    --weitergeben) WEITERGEBEN=1 ;;
    *) echo "Unbekannt: $1 (möglich: --weitergeben)" >&2; exit 2 ;;
esac

APP="Foto-Sichtung.app"
if [ "$WEITERGEBEN" = 1 ]; then
    ./exiftool_holen.sh
    TEILE=()
    for arch in arm64 x86_64; do
        swift build -c release --triple "$arch-apple-macosx14.0" --scratch-path ".build/$arch"
        TEILE+=("$(swift build -c release --triple "$arch-apple-macosx14.0" --scratch-path ".build/$arch" --show-bin-path)/FotoSichtung")
    done
    BIN=".build/FotoSichtung-universal"
    lipo -create "${TEILE[@]}" -output "$BIN"
    # Ohne Angaben für den Debugger: sie enthalten die Ordner des Macs, auf dem gebaut wurde
    strip -S -x "$BIN"
    # Eigener Ordner, damit die App für diesen Mac daneben stehen bleibt
    mkdir -p Weitergeben
    APP="Weitergeben/Foto-Sichtung.app"
else
    swift build -c release
    BIN="$(swift build -c release --show-bin-path)/FotoSichtung"
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/FotoSichtung"
if [ "$WEITERGEBEN" = 1 ]; then
    cp -R .build/exiftool "$APP/Contents/Resources/exiftool"
elif [ -d ../trash-review-tool ]; then
    for f in ../trash-review-tool/*.sh; do
        case "$(basename "$f")" in test_*) continue ;; esac
        cp "$f" "$APP/Contents/Resources/"
    done
fi
cp Icon/AppIcon.icns "$APP/Contents/Resources/"
# Übersetzungen: Deutsch steht im Code, alles andere in Sprachen/<kürzel>.lproj
cp -R Sprachen/*.lproj "$APP/Contents/Resources/"

# CFBundleDevelopmentRegion „en“: Kennt die App die Sprache des Mac nicht, erscheint sie auf Englisch
cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key><string>en</string>
	<key>CFBundleLocalizations</key><array><string>de</string><string>en</string></array>
	<key>CFBundleName</key><string>Foto-Sichtung</string>
	<key>CFBundleDisplayName</key><string>Foto-Sichtung</string>
	<key>CFBundleIdentifier</key><string>local.foto-tools.fotosichtung</string>
	<key>CFBundleExecutable</key><string>FotoSichtung</string>
	<key>CFBundleIconFile</key><string>AppIcon</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>1.6.4</string>
	<key>CFBundleVersion</key><string>BUILD_STAND</string>
	<key>LSMinimumSystemVersion</key><string>14.0</string>
	<key>LSApplicationCategoryType</key><string>public.app-category.photography</string>
	<key>NSHighResolutionCapable</key><true/>
	<key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
EOF

# „Über Foto-Sichtung“ zeigt, von wann die App ist
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(date +%Y%m%d.%H%M)" "$APP/Contents/Info.plist"

# Projektordner für die eigenen Einstellungen (privat.json) und KI-Vorschläge - nie in der Fassung zum Weitergeben
if [ "$WEITERGEBEN" = 0 ] && [ -f privat.json ]; then
    /usr/libexec/PlistBuddy -c "Add :FotoToolsRepo string $(cd .. && pwd)" "$APP/Contents/Info.plist"
fi

codesign --force --sign - "$APP"

if [ "$WEITERGEBEN" = 1 ]; then
    if grep -rqaF "$HOME" "$APP"; then echo "FEHLER: In der App steht noch der Ordner $HOME" >&2; exit 1; fi
    rm -f Weitergeben/Foto-Sichtung.zip
    # --norsrc: sonst liegen ._-Dateien im ZIP, die bei manchen Entpackern die Signatur zerstören
    ditto -c -k --norsrc --keepParent "$APP" Weitergeben/Foto-Sichtung.zip
    # Nach dem Hochladen mit der Prüfsumme vergleichen, die GitHub neben der Datei anzeigt (README: „Download prüfen“)
    echo "Prüfsumme: sha256:$(shasum -a 256 Weitergeben/Foto-Sichtung.zip | cut -d' ' -f1)"
    echo "FERTIG: $(pwd)/Weitergeben/Foto-Sichtung.zip"
else
    echo "FERTIG: $(pwd)/$APP"
fi
