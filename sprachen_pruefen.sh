#!/bin/bash
# Prüft, ob jeder Text der App übersetzt ist. Ändert nichts.
#
#   ./sprachen_pruefen.sh
#
# Meldet: fehlende und veraltete Übersetzungen, falsche Platzhalter und deutsche Texte im Code,
# die nicht übersetzbar sind (es fehlt `String(localized:)`).

set -euo pipefail
cd "$(dirname "$0")"
PFAD="$PWD/.build/sprachen"
mkdir -p "$PFAD/texte"
# Der Compiler schreibt zu jeder Quelldatei auf, welche Texte er für übersetzbar hält
swift build --scratch-path "$PFAD/bau" -Xswiftc -emit-localized-strings \
    -Xswiftc -emit-localized-strings-path -Xswiftc "$PFAD/texte" > "$PFAD/bau.log" 2>&1 \
    || { cat "$PFAD/bau.log"; echo "FEHLER: Die App lässt sich nicht bauen." >&2; exit 1; }
/usr/bin/python3 -I Sprachen/pruefen.py "$PFAD/texte"
