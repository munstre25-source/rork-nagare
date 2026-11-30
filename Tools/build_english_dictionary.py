#!/usr/bin/env python3
"""Index a JMdict English release for on-device lookup of less common words."""

import argparse
import json
import sqlite3
import unicodedata
import zipfile
from pathlib import Path

from build_jmdict_bundle import _kata_to_hira, map_pos, to_romaji


ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "ios-nagare/Jojo/Resources/EnglishDictionary.sqlite"
NAMES_OUTPUT = OUTPUT.with_name("EnglishNameDictionary.sqlite")


def normalized(word):
    return unicodedata.normalize("NFKC", word)


def applies_to(allowed, value):
    return not allowed or "*" in allowed or value in allowed


def index_entry(db, entry):
    kanji = entry["kanji"]
    senses = entry["sense"]
    usually_kana = any("uk" in sense.get("misc", []) for sense in senses)
    payloads = {}
    for reading in entry["kana"]:
        kana = reading["text"]
        restrictions = reading.get("appliesToKanji", [])
        spellings = [(form["text"], int(form["common"])) for form in kanji
                     if applies_to(restrictions, form["text"])]
        spellings.append((kana, int(reading["common"]) if usually_kana or not kanji else 0))
        kana_key = _kata_to_hira(normalized(kana))
        for spelling, priority in spellings:
            applicable = [sense for sense in senses if applies_to(sense.get("appliesToKana"), kana)
                          and (spelling == kana or applies_to(sense.get("appliesToKanji"), spelling))]
            glosses = tuple(dict.fromkeys(gloss["text"] for sense in applicable
                                          for gloss in sense["gloss"] if gloss.get("lang", "eng") == "eng"))[:6]
            if not glosses:
                continue
            part_of_speech = map_pos([tag for sense in applicable for tag in sense.get("partOfSpeech", [])])
            identity = (kana_key, part_of_speech, glosses)
            if identity not in payloads:
                payload = json.dumps({
                    "readings": [kana_key],
                    "romaji": to_romaji(kana_key),
                    "pos": part_of_speech,
                    "definitions": glosses,
                }, ensure_ascii=False, separators=(",", ":"))
                payloads[identity] = db.execute("INSERT INTO meanings(payload) VALUES (?)", (payload,)).lastrowid
            key = normalized(spelling)
            for alias in sorted({key, _kata_to_hira(key)}):
                db.execute("INSERT OR IGNORE INTO spellings VALUES (?, ?, ?, ?)",
                           (alias, kana_key, payloads[identity], priority))


def archive_words(archive):
    with zipfile.ZipFile(archive) as source:
        name = next(name for name in source.namelist() if name.endswith(".json"))
        with source.open(name) as dictionary:
            return json.load(dictionary)["words"]


def build(archive, output):
    words = archive_words(archive)
    temporary = output.with_suffix(".sqlite.tmp")
    temporary.unlink(missing_ok=True)
    db = sqlite3.connect(temporary)
    try:
        db.executescript("""
            PRAGMA journal_mode = OFF;
            CREATE TABLE meanings (id INTEGER PRIMARY KEY, payload TEXT NOT NULL);
            CREATE TABLE spellings (
                spelling TEXT NOT NULL, reading TEXT NOT NULL, meaning_id INTEGER NOT NULL,
                common INTEGER NOT NULL, PRIMARY KEY (spelling, reading, meaning_id)
            ) WITHOUT ROWID;
        """)
        with db:
            for word in words:
                index_entry(db, word)
        db.execute("VACUUM")
        assert db.execute("PRAGMA quick_check").fetchone() == ("ok",)
        count = db.execute("SELECT COUNT(DISTINCT spelling) FROM spellings").fetchone()[0]
    finally:
        db.close()
    temporary.replace(output)
    print(f"Indexed {len(words):,} entries and {count:,} spellings in {output.stat().st_size:,} bytes")


def name_spellings(entries):
    for entry in entries:
        names = tuple(dict.fromkeys(
            value["text"] for variant in entry["translation"] for value in variant["translation"]
            if value.get("lang", "eng") == "eng"
        ))
        if not names:
            continue
        romanized = "; ".join(names[:4])
        for form in entry["kana"]:
            kana = _kata_to_hira(normalized(form["text"]))
            yield kana, kana, romanized
            for spelling in entry["kanji"]:
                if applies_to(form.get("appliesToKanji"), spelling["text"]):
                    yield _kata_to_hira(normalized(spelling["text"])), kana, romanized


def build_names(archive, output):
    temporary = output.with_suffix(".sqlite.tmp")
    temporary.unlink(missing_ok=True)
    db = sqlite3.connect(temporary)
    try:
        db.executescript("""
            PRAGMA journal_mode = OFF;
            CREATE TABLE names (
                spelling TEXT NOT NULL, reading TEXT NOT NULL, english TEXT NOT NULL,
                PRIMARY KEY (spelling, reading, english)
            ) WITHOUT ROWID;
        """)
        with db:
            db.executemany("INSERT OR IGNORE INTO names VALUES (?, ?, ?)", name_spellings(archive_words(archive)))
        db.execute("VACUUM")
        assert db.execute("PRAGMA quick_check").fetchone() == ("ok",)
        count = db.execute("SELECT COUNT(DISTINCT spelling) FROM names").fetchone()[0]
    finally:
        db.close()
    temporary.replace(output)
    print(f"Indexed {count:,} name spellings in {output.stat().st_size:,} bytes")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path, help="JMdict or JMnedict JSON ZIP from jmdict-simplified")
    parser.add_argument("--proper-names", action="store_true", help="Build the separate JMnedict name index")
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    if args.proper_names:
        build_names(args.archive, args.output or NAMES_OUTPUT)
    else:
        build(args.archive, args.output or OUTPUT)
