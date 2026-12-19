#!/usr/bin/env python3
"""Localization check (card P3-01).

English is the development language; French is a full translation. This script fails (exit 1) if:

1. a key of VisionStage/Localizable.xcstrings or VisionStage/InfoPlist.xcstrings lacks a French
   translation (every plural/device variation and substitution must have one), or a key whose
   English needs plural variations has none;
2. a Swift file under VisionStage/ still passes a French literal to a SwiftUI view or to
   String(localized:) (heuristic: accented letters, French quotes, or common French UI words);
3. with --stringsdata <dir>: a string the compiler extracted (the *.stringsdata files of an
   Xcode build) is missing from the catalog, i.e. it would show untranslated.

Usage: scripts/check-localization.py [--stringsdata <DerivedData or build folder>] [-v]
"""

import argparse
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
APP = ROOT / "VisionStage"
CATALOGS = [APP / "Localizable.xcstrings", APP / "InfoPlist.xcstrings"]

# Files whose French literals are data, not UI: the French report translations.
SKIP_FILES = {"ReportFrench.swift"}
# A line holding catalog data (a French value compared against, not shown) carries this marker.
IGNORE_MARKER = "l10n-ignore"

SWIFTUI_CALLS = (
    r"Text|Label|Button|Toggle|Section|Picker|Stepper|LabeledContent|TextField|SecureField|DatePicker|"
    r"Menu|Link|ShareLink|NavigationLink|NewDocumentButton|DocumentGroupLaunchScene|ContentUnavailableView|"
    r"navigationTitle|help|accessibilityLabel|accessibilityHint|alert|confirmationDialog|searchable|"
    r"String\(localized:|LocalizedStringKey|LocalizedStringResource"
)
# The first string literal of a call: Text("…"), .help("…"), String(localized: "…") …
CALL_LITERAL = re.compile(r"\b(?:" + SWIFTUI_CALLS + r")\s*\(?\s*(?:[a-zA-Z]+:\s*)?\"((?:[^\"\\]|\\.)*)\"")
ANY_LITERAL = re.compile(r"\"((?:[^\"\\]|\\.)*)\"")

ACCENTS = re.compile(r"[àâäçéèêëîïôöûùüÿœæÀÂÄÇÉÈÊËÎÏÔÖÛÙÜŸŒÆ«»]")
# Common French UI words that are not also English (no "Notes", "Patch", "Mode", "Format" …).
FRENCH_WORDS = re.compile(
    r"\b(?:Annuler|Fermer|Ajouter|Supprimer|Enregistrer|Importer|Exporter|Partager|Afficher|Masquer|"
    r"Calques?|Nouveau|Nouvelle|Fichier|Erreur|Aucune?|Poids|Lieu|Nom|Recentrer|Quitter|Vue|Tout|"
    r"Marques?|Actifs?|Inactifs?|Projecteurs?|Appareils?|Selon|Avertissements|Lecture|Origine|Unités|"
    r"Adresse|Univers|Montage|Suspendu|Posé|Rapport|Taille|Infos|Objets?|Rien|Ouvrir|"
    r"avec|pour|sans|dans|une|les|des|du|est|sont|n’|l’|d’|qu’)\b"
)


def french_like(text: str) -> bool:
    return bool(ACCENTS.search(text) or FRENCH_WORDS.search(text))


def leaf_units(node):
    """Every stringUnit under a localization (plain, plural/device variations, substitutions)."""
    if not isinstance(node, dict):
        return
    if "stringUnit" in node:
        yield node["stringUnit"]
    for variants in node.get("variations", {}).values():
        for child in variants.values():
            yield from leaf_units(child)
    for sub in node.get("substitutions", {}).values():
        yield from leaf_units(sub)


def has_plural(node) -> bool:
    if not isinstance(node, dict):
        return False
    if "plural" in node.get("variations", {}):
        return True
    return any(has_plural(s) for s in node.get("substitutions", {}).values())


def check_catalog(path: pathlib.Path, problems: list, verbose: bool):
    data = json.loads(path.read_text(encoding="utf-8"))
    if data.get("sourceLanguage") != "en":
        problems.append(f"{path.name}: sourceLanguage is {data.get('sourceLanguage')!r}, expected 'en'")
    strings = data.get("strings", {})
    translated = 0
    for key, entry in strings.items():
        if entry.get("shouldTranslate") is False:
            translated += 1
            continue
        locs = entry.get("localizations", {})
        fr = locs.get("fr")
        units = list(leaf_units(fr)) if fr else []
        if not units or any(not u.get("value") or u.get("state") not in ("translated", None) for u in units):
            problems.append(f"{path.name}: no complete French translation for {key!r}")
            continue
        en = locs.get("en")
        # Keys with an integer argument and a count-like word need plural variations in both languages.
        if re.search(r"%(?:\d+\$)?lld", key) and re.search(r"%(?:\d+\$)?lld (?:\w+ )?\w+s\b", key):
            if not has_plural(fr) or not (en and has_plural(en)):
                problems.append(f"{path.name}: {key!r} counts something but has no plural variations (en and fr)")
                continue
        translated += 1
    print(f"{path.name}: {len(strings)} keys, {translated} with French ({100 * translated // max(len(strings), 1)} %)")
    return set(strings)


def check_sources(problems: list):
    for swift in sorted(APP.rglob("*.swift")):
        if swift.name in SKIP_FILES:
            continue
        for number, line in enumerate(swift.read_text(encoding="utf-8").splitlines(), 1):
            code = line.split("//", 1)[0] if not line.lstrip().startswith("//") else ""
            if not code or IGNORE_MARKER in line:
                continue
            rel = swift.relative_to(ROOT)
            flagged = set()
            for match in CALL_LITERAL.finditer(code):
                if french_like(match.group(1)):
                    flagged.add(match.start(1))
                    problems.append(f"{rel}:{number}: French UI literal \"{match.group(1)}\"")
            # Any other accented literal, except `case "…":` patterns (catalog values matched, not shown).
            for match in ANY_LITERAL.finditer(code):
                if match.start(1) in flagged:
                    continue
                if re.search(r"\bcase\s*$", code[: match.start()]) and re.match(r"\s*:", code[match.end():]):
                    continue
                if ACCENTS.search(match.group(1)):
                    problems.append(f"{rel}:{number}: accented literal \"{match.group(1)}\" "
                                    f"(if it is catalog data, not UI text, mark the line // {IGNORE_MARKER})")


def check_extracted(folder: pathlib.Path, keys: set, problems: list):
    # GeneratedStringSymbols_* lists the catalog's own manual keys (STRING_CATALOG_GENERATE_SYMBOLS),
    # not strings found in the source: leave it out, or every catalog key would count as extracted.
    files = sorted(f for f in folder.rglob("*.stringsdata") if not f.name.startswith("GeneratedStringSymbols"))
    if not files:
        problems.append(f"no .stringsdata under {folder} (build the app first)")
        return
    extracted = {}
    for f in files:
        data = json.loads(f.read_text(encoding="utf-8"))
        for table, entries in data.get("tables", {}).items():
            if table != "Localizable":
                continue
            for entry in entries:
                extracted.setdefault(entry["key"], f.name)
    missing = sorted(k for k in extracted if k not in keys)
    for k in missing:
        problems.append(f"extracted but not in the catalog: {k!r} ({extracted[k]})")
    stale = sorted(k for k in keys if k not in extracted)
    print(f"stringsdata: {len(files)} files, {len(extracted)} distinct keys, {len(missing)} missing from the catalog, "
          f"{len(stale)} catalog keys not extracted (manual or stale)")
    for k in stale:
        print(f"  not extracted: {k!r}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--stringsdata", type=pathlib.Path, help="folder holding an Xcode build's *.stringsdata")
    parser.add_argument("-v", "--verbose", action="store_true")
    args = parser.parse_args()

    problems: list = []
    keys = set()
    for catalog in CATALOGS:
        if not catalog.exists():
            problems.append(f"missing {catalog.relative_to(ROOT)}")
            continue
        found = check_catalog(catalog, problems, args.verbose)
        if catalog.name == "Localizable.xcstrings":
            keys = found
    check_sources(problems)
    if args.stringsdata:
        check_extracted(args.stringsdata, keys, problems)

    for p in problems:
        print("FAIL", p)
    print("localization check:", "FAILED" if problems else "passed", f"({len(problems)} problem(s))")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
