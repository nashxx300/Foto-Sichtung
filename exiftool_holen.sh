#!/bin/bash
# Lädt exiftool (ändert Bewertungen in vorhandenen XMP-Dateien) nach .build/exiftool.
# Die Prüfsumme stammt von https://exiftool.org/checksums.txt - bei neuer Version beide Zeilen ändern.

set -euo pipefail
cd "$(dirname "$0")"

VERSION="13.69"
SHA256="6426f72d4c1e4f5893f0d00da7b4131512c31722bed07fc15f189f50b2c9af36"

ZIEL=".build/exiftool"
if [ -x "$ZIEL/exiftool" ] && [ "$(cat "$ZIEL/VERSION" 2>/dev/null)" = "$VERSION" ]; then exit 0; fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
echo "Lade exiftool $VERSION …"
curl -fsSL --max-time 120 -o "$TMP/et.tar.gz" "https://downloads.sourceforge.net/project/exiftool/Image-ExifTool-$VERSION.tar.gz"
echo "$SHA256  $TMP/et.tar.gz" | shasum -a 256 -c - >/dev/null || { echo "FEHLER: Prüfsumme von exiftool stimmt nicht." >&2; exit 1; }
tar -xzf "$TMP/et.tar.gz" -C "$TMP"

rm -rf "$ZIEL"
mkdir -p "$ZIEL"
cp "$TMP/Image-ExifTool-$VERSION/exiftool" "$TMP/Image-ExifTool-$VERSION/README" "$ZIEL/"
cp -R "$TMP/Image-ExifTool-$VERSION/lib" "$ZIEL/"
chmod 755 "$ZIEL/exiftool"
echo "$VERSION" > "$ZIEL/VERSION"
