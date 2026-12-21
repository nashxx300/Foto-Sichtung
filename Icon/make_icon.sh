#!/bin/bash
# Erzeugt AppIcon.icns aus make_icon.swift. Nur nach Änderungen am Icon nötig – AppIcon.icns liegt im Repo.
set -euo pipefail
cd "$(dirname "$0")"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
swift make_icon.swift "$TMP/icon_1024.png"
SET="$TMP/AppIcon.iconset"
mkdir "$SET"
for s in 16 32 128 256 512; do
    sips -z $s $s "$TMP/icon_1024.png" --out "$SET/icon_${s}x${s}.png" >/dev/null
    sips -z $((s * 2)) $((s * 2)) "$TMP/icon_1024.png" --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$SET" -o AppIcon.icns
cp "$TMP/icon_1024.png" AppIcon.png

# Logo mit Schriftzug für die Anleitung (nur im privaten Projekt, dort liegt oeffentlich/)
if [ -d ../oeffentlich/bilder ]; then
    swift make_logo.swift AppIcon.png ../oeffentlich/bilder/logo-hell.png hell
    swift make_logo.swift AppIcon.png ../oeffentlich/bilder/logo-dunkel.png dunkel
fi
echo "FERTIG: $(pwd)/AppIcon.icns"
