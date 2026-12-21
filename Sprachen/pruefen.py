"""Vergleicht die Texte aus dem Code mit Sprachen/<kürzel>.lproj/<Tabelle>.strings (Aufruf: ../sprachen_pruefen.sh).

Tabellen: „Localizable“, in der eigenen Fassung auch „Erweiterungen“."""
import glob
import json
import os
import plistlib
import re
import subprocess
import sys

HIER = os.path.dirname(os.path.abspath(__file__))
QUELLEN = os.path.join(HIER, "..", "Sources")

# Deutsch, aber keine Oberfläche: Dateiformat der Vorschläge, Ordnernamen, Metadaten-Werte
ERLAUBT = {"Duplikat", "Duplikat von ", "Version von ", "Kopie von", "Zeitstempel-Kopie", "Exaktes Duplikat", "grün",
           "Bilder", "Archiv", "Foto-Sichtung Offline", "Session wird kopiert", "von", " von  (%.1f MB)", "%@ von %@ (%.1f MB)"}
DEUTSCH = re.compile(r"[äöüÄÖÜß„“]|\b(der|die|das|den|dem|ein|eine|einen|und|oder|nicht|kein|keine|ist|sind|mit|von|vom|zum|zur|"
                     r"auf|aus|bei|noch|nur|schon|wird|werden|wurde|Datei|Dateien|Ordner|Foto|Fotos|Kopie|Kopien|Bild|Abbrechen|"
                     r"Behalten|Aussortiert|Aussortieren|Fertig|Suche|Suchen)\b|^[a-zäöü]+(bewertet|lehnt|ledigt|steigend)$")

# Pfade, Dateinamen, Suchmuster
TECHNIK = re.compile(r"\"|\(\?:|^/|^Foto-Sichtung(/|$)")


def literale(s):
    """(Anfang, Ende) aller Texte in Anführungszeichen, auch der in \\(…) verschachtelten; Kommentare zählen nicht."""
    funde, n = [], len(s)

    def text(i):
        rauten, j = 0, i - 1
        while j >= 0 and s[j] == "#":
            rauten, j = rauten + 1, j - 1
        zeichen = '"""' if s.startswith('"""', i) else '"'
        ende, flucht, anfang = zeichen + "#" * rauten, "\\" + "#" * rauten, i
        i += len(zeichen)
        while i < n:
            if s.startswith(ende, i):
                i += len(ende)
                break
            if s.startswith(flucht + "(", i):
                i = code(i + len(flucht) + 1, True)
            elif s.startswith(flucht, i):
                i += len(flucht) + 1
            else:
                i += 1
        funde.append((anfang, i))
        return i

    def code(i, klammer):
        tiefe = 1
        while i < n:
            if s.startswith("//", i):
                k = s.find("\n", i)
                i = n if k < 0 else k
            elif s.startswith("/*", i):
                i = s.find("*/", i) + 2
            elif s[i] == '"':
                i = text(i)
            else:
                tiefe += (s[i] == "(") - (s[i] == ")")
                i += 1
                if klammer and tiefe == 0:
                    return i
        return i

    code(0, False)
    return funde


def platzhalter(s):
    """Reihenfolge der Werte: „%1$@“ zählt an Stelle 1"""
    funde = re.findall(r"%(?:(\d+)\$)?(@|l*[duf])", s.replace("%%", ""))
    return sorted((int(nr) if nr else i, art) for i, (nr, art) in enumerate(funde, 1))


def braucht_uebersetzung(s):
    if "„" in s:
        return True
    return re.search(r"[A-Za-zÄÖÜäöüß]{2,}", re.sub(r"%(?:\d+\$)?(?:@|l*[duf]|%)", "", s)) is not None


def main():
    texte, stellen, fehler = {}, set(), 0
    dateien = {os.path.basename(f)[:-6]: f for f in glob.glob(QUELLEN + "/*/*.swift")}
    for f in glob.glob(sys.argv[1] + "/*.stringsdata"):
        name = os.path.basename(f)[: -len(".stringsdata")]
        if name not in dateien:
            continue  # Rest einer gelöschten Quelldatei
        with open(f) as d:
            for tabelle, eintraege in json.load(d)["tables"].items():
                for e in eintraege:
                    ort = e["location"]
                    stellen.add((name, ort["startingLine"], ort["startingColumn"]))
                    texte.setdefault(tabelle, {}).setdefault(e["key"], f"{name}.swift:{ort['startingLine']}")

    for name, pfad in sorted(dateien.items()):
        with open(pfad) as d:
            s = d.read()
        for a, z in literale(s):
            zeile = s.count("\n", 0, a) + 1
            spalte = len(s[s.rfind("\n", 0, a) + 1 : a].encode()) + 1
            t = s[a:z].strip('"#')
            fest = re.sub(r"\\\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\)", "", t)
            if (name, zeile, spalte) not in stellen and fest not in ERLAUBT and not TECHNIK.search(fest) and DEUTSCH.search(fest):
                print(f"NICHT ÜBERSETZBAR  {name}.swift:{zeile}  {t[:90]}")
                fehler += 1

    for ordner in sorted(glob.glob(HIER + "/*.lproj")):
        sprache = os.path.basename(ordner)[: -len(".lproj")]
        if sprache == "de":
            continue
        dateien = {os.path.basename(f)[: -len(".strings")]: f for f in glob.glob(ordner + "/*.strings")}
        for tabelle in sorted(set(dateien) | set(texte)):
            uebersetzt, im_code = {}, texte.get(tabelle, {})
            if tabelle in dateien:
                xml = subprocess.run(["plutil", "-convert", "xml1", "-o", "-", dateien[tabelle]], check=True, capture_output=True)
                uebersetzt = plistlib.loads(xml.stdout)
            for t, ort in sorted(im_code.items(), key=lambda x: x[1]):
                if t not in uebersetzt:
                    if braucht_uebersetzung(t):
                        print(f"FEHLT ({sprache})  {ort}  {t[:90]!r}")
                        fehler += 1
                elif platzhalter(t) != platzhalter(uebersetzt[t]):
                    print(f"PLATZHALTER ({sprache})  {ort}  {t[:60]!r} -> {uebersetzt[t][:60]!r}")
                    fehler += 1
            for t in sorted(set(uebersetzt) - set(im_code)):
                print(f"VERALTET ({sprache})  {t[:90]!r}")
                fehler += 1
            print(f"{sprache}/{tabelle}: {len(uebersetzt)} Übersetzungen")

    print(f"{'FEHLER' if fehler else 'FERTIG'}: {fehler} Probleme")
    sys.exit(1 if fehler else 0)


main()
