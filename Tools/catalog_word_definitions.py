"""Attach offline English glosses to lexical tokens before catalog publication."""

import argparse
from functools import lru_cache
import json
from pathlib import Path
import re
import sqlite3
from threading import local
import unicodedata
from urllib.parse import quote


RESOURCES = Path(__file__).resolve().parents[1] / "ios-nagare/Jojo/Resources"
STRUCTURAL_POS = {"punctuation", "punct", "symbol", "記号", "補助記号"}
PLACEHOLDERS = {
    "meaning available when you're back online", "meaning available when online",
    "unknown", "untranslated", "n/a",
}
_connections = local()


def needs_definition(token):
    return (str(token.get("pos", "")).lower() not in STRUCTURAL_POS
            and any(c != "ー" and unicodedata.name(c, "").startswith((
                "HIRAGANA LETTER", "KATAKANA LETTER", "CJK UNIFIED IDEOGRAPH",
                "CJK COMPATIBILITY IDEOGRAPH", "IDEOGRAPHIC ITERATION MARK",
            )) for c in unicodedata.normalize("NFKC", token["surface"])))


def valid_definitions(values):
    if not isinstance(values, list):
        return []
    clean = []
    for value in values:
        if not isinstance(value, str):
            continue
        text = value.strip()
        if (not text or len(text) > 240 or text.lower() in PLACEHOLDERS or text in clean):
            continue
        if re.search(r"[A-Za-z]", text) or (
            re.fullmatch(r"[0-9:.,+−\- ]+", text) and re.search(r"[0-9]", text)
        ):
            clean.append(text)
    return clean[:8]


def normalize(text):
    return "".join(chr(ord(c) - 0x60) if 0x30A1 <= ord(c) <= 0x30F6 else c
                   for c in unicodedata.normalize("NFKC", text))


@lru_cache(maxsize=1)
def catalog():
    common = json.loads((RESOURCES / "Dictionary.json").read_text(encoding="utf-8"))
    supplemental = RESOURCES / "CatalogGlosses.json"
    return (json.loads(supplemental.read_text(encoding="utf-8")) | common
            if supplemental.is_file() else common)


def index(name):
    if not hasattr(_connections, "indexes"):
        _connections.indexes = {}
    if name not in _connections.indexes:
        path = RESOURCES / name
        _connections.indexes[name] = (
            sqlite3.connect("file:" + quote(str(path.resolve()), safe=":/") + "?mode=ro&immutable=1", uri=True)
            if path.is_file() else None
        )
    return _connections.indexes[name]


@lru_cache(maxsize=4096)
def indexed_meaning(spelling, reading):
    if not spelling or (db := index("EnglishDictionary.sqlite")) is None:
        return ()
    rows = db.execute("""
        SELECT meanings.payload, MAX(spellings.reading = ?) AS reading_match,
               MAX(spellings.common) AS priority
        FROM spellings JOIN meanings ON meanings.id = spellings.meaning_id
        WHERE spelling = ?
        GROUP BY meanings.id ORDER BY reading_match DESC, priority DESC, meanings.id LIMIT 4
    """, (normalize(reading), normalize(spelling))).fetchall()
    if not rows:
        return ()
    glosses = [gloss for text, match, priority in rows if (match, priority) == rows[0][1:]
              for gloss in json.loads(text)["definitions"]]
    return tuple(valid_definitions(glosses))


@lru_cache(maxsize=2048)
def indexed_name(spelling, reading):
    if not spelling or (db := index("EnglishNameDictionary.sqlite")) is None:
        return ()
    key = normalize(reading)
    rows = db.execute("""
        SELECT english FROM names WHERE spelling = ? AND (? = '' OR reading = ?)
        ORDER BY reading, english LIMIT 4
    """, (normalize(spelling), key, key))
    return tuple(valid_definitions([row[0] for row in rows]))


def numeric_meaning(spelling):
    match = re.fullmatch(r"([0-9]+)(.*)", normalize(spelling))
    if not match or len(match[1]) > 14:
        return None
    count, suffix = int(match[1]), match[2]
    if suffix in ("千", "万"):
        return format(count * (1000 if suffix == "千" else 10000), ",")
    unit = {"年": "year", "回": "time", "秒": "second", "びょう": "second",
            "個": "item", "点": "point"}.get(suffix)
    if unit:
        return f"{count} {unit}{'' if count == 1 else 's'}"
    templates = {
        "": "{n:,}", "年前": "{n} years ago", "日分": "enough for {n} day(s)",
        "日目": "day {n}", "時": "{n} o'clock", "時半": "{n}:30",
        "時半過ぎ": "after {n}:30", "杯目": "cup or glass number {n}", "個目": "item number {n}",
        "歳": "{n} years old", "才": "{n} years old", "階": "floor {n}",
        "階さん": "floor {n}, used as a form of address",
    }
    if suffix in templates:
        return templates[suffix].format(n=count)
    return None


def token_definitions(token, dictionary):
    surface = token["surface"]
    lemma = token.get("baseForm") or token.get("base_form") or ""
    reading = token.get("reading") or ""
    lemma_reading = token.get("baseReading") or token.get("base_reading") or ""
    for form in (surface, lemma):
        for key in dict.fromkeys((form, normalize(form))):
            values = (valid_definitions(dictionary.get(key, {}).get("definitions"))
                      or valid_definitions(catalog().get(key, {}).get("definitions")))
            if values:
                return values
    if gloss := numeric_meaning(surface):
        return [gloss]
    for form, kana in ((surface, reading), (lemma, lemma_reading)):
        if values := indexed_meaning(form, kana):
            return list(values)
    pos = str(token.get("pos", "")).lower()
    if "proper" in pos or "name" in pos or re.search(r"[一-龯ァ-ヺ]", surface):
        if values := indexed_name(surface, reading):
            return list(values)
    for suffix, gloss in (("ちゃん", "with an affectionate suffix"), ("さん", "with a polite suffix"),
                          ("くん", "with a familiar suffix"), ("様", "with an honorific suffix")):
        if surface.endswith(suffix) and len(surface) > len(suffix):
            bare = surface[:-len(suffix)]
            trail = "さま" if suffix == "様" else suffix
            bare_reading = reading[:-len(trail)] if reading.endswith(trail) else ""
            return [f"{name} ({gloss})" for name in indexed_name(bare, bare_reading)]
    return []


def enrich_tokens(tokens, dictionary=None):
    if dictionary is None:
        dictionary = catalog()
    for token in tokens:
        if needs_definition(token):
            definitions = valid_definitions(token.get("definitions")) or token_definitions(token, dictionary)
            if definitions:
                token["definitions"] = definitions
                token["tappable"] = True
    return tokens


def enrich_clip(clip):
    missing = []
    for i, line in enumerate(clip.get("lines", [])):
        for j, token in enumerate(enrich_tokens(line["tokens"])):
            if needs_definition(token) and not valid_definitions(token.get("definitions")):
                missing.append({"line": i, "token": j, "surface": token["surface"]})
    return missing


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("clips", type=Path, help="A JSON list of clips with tokenized subtitles")
    parser.add_argument("--output", type=Path, help="Write the enriched clip data to this local file")
    args = parser.parse_args()
    clips = json.loads(args.clips.read_text(encoding="utf-8"))
    if not isinstance(clips, list):
        parser.error("expected a JSON list of clips")
    held = []
    for clip in clips:
        if missing := enrich_clip(clip):
            held.append({"id": clip["id"], "missing": missing})
    if args.output:
        args.output.write_text(json.dumps(clips, ensure_ascii=False, indent=2), encoding="utf-8")
    print(json.dumps({"clips": len(clips), "ready": len(clips) - len(held), "held": held}, ensure_ascii=True))
    return int(bool(held))


if __name__ == "__main__":
    raise SystemExit(main())
