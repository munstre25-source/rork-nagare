"""Build Jojo's offline character and pitch index from the credited source files.

Install svgpathtools, then pass a KanjiVG source tarball, kanjidic2.xml.gz,
Kanjium accents.txt, and the destination StudyReference.sqlite.
"""

import argparse
import gzip
import hashlib
import math
import re
import sqlite3
import tarfile
import unicodedata
import xml.etree.ElementTree as ET
from pathlib import Path

from svgpathtools import parse_path


def encode_strokes(svg):
    result = bytearray()
    group = next((element for element in svg if "StrokePaths" in element.get("id", "")), None)
    if group is None:
        return result
    for element in group.iter():
        if not element.tag.endswith("}path") or not element.get("d"):
            continue
        samples = bytearray()
        for segment in parse_path(element.get("d")):
            extent = max(4, abs(segment.end - segment.start))
            count = max(4, min(20, math.ceil(extent / 2)))
            for index in range(count + 1):
                point = segment.point(index / count)
                for axis in (point.real, point.imag):
                    samples.append(max(0, min(255, round(axis * 2))))
        if len(samples) >= 4:
            result += len(samples).to_bytes(2, "little") + samples
    return result


def glyph_strokes(archive):
    for member in archive:
        filename = Path(member.name).name
        if not member.isfile() or not re.fullmatch(r"[0-9a-f]{5,6}\.svg", filename):
            continue
        with archive.extractfile(member) as svg:
            yield chr(int(filename[:-4], 16)), encode_strokes(ET.parse(svg).getroot())


def readings(path):
    with gzip.open(path) as source:
        for _, element in ET.iterparse(source, events=("end",)):
            if element.tag != "character":
                continue
            on, kun = [], []
            for item in element.findall("reading_meaning/rmgroup/reading"):
                if item.get("r_type") == "ja_on" and item.text:
                    on.append(item.text)
                if item.get("r_type") == "ja_kun" and item.text:
                    kun.append(item.text)
            yield element.findtext("literal"), "\t".join(dict.fromkeys(on)), "\t".join(dict.fromkeys(kun))
            element.clear()


def pitches(path):
    with path.open(encoding="utf-8-sig") as source:
        for line in source:
            fields = line.rstrip("\r\n").split("\t")
            if len(fields) != 3:
                continue
            word, reading = (unicodedata.normalize("NFKC", field.strip()) for field in fields[:2])
            reading = "".join(chr(ord(ch) - 0x60) if "ァ" <= ch <= "ヶ" else ch for ch in reading)
            for downstep in fields[2].split(","):
                if word and reading and downstep.isascii() and downstep.isdigit():
                    yield word, reading, int(downstep)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for argument in ("kanjivg", "kanjidic", "accents", "output"):
        parser.add_argument(argument, type=Path)
    args = parser.parse_args()
    output = args.output.with_suffix(".building")
    if output.exists():
        raise SystemExit(f"Remove the existing partial database: {output}")
    with sqlite3.connect(output) as db, tarfile.open(args.kanjivg) as archive:
        db.executescript("""
            CREATE TABLE glyph (character TEXT PRIMARY KEY, strokes BLOB, on_readings TEXT, kun_readings TEXT) WITHOUT ROWID;
            CREATE TABLE pitch (word TEXT, reading TEXT, drop_at INTEGER, PRIMARY KEY (word, reading, drop_at)) WITHOUT ROWID;
            CREATE TABLE sources (name TEXT PRIMARY KEY, sha256 TEXT) WITHOUT ROWID;
        """)
        db.executemany("INSERT INTO glyph VALUES (?, NULL, ?, ?)", readings(args.kanjidic))
        db.executemany("""
            INSERT INTO glyph (character, strokes) VALUES (?, ?)
            ON CONFLICT(character) DO UPDATE SET strokes = excluded.strokes
        """, ((character, bytes(strokes)) for character, strokes in glyph_strokes(archive) if strokes))
        db.executemany("INSERT OR IGNORE INTO pitch VALUES (?, ?, ?)", pitches(args.accents))
        for name in ("kanjivg", "kanjidic", "accents"):
            db.execute("INSERT INTO sources VALUES (?, ?)",
                       (name, hashlib.sha256(getattr(args, name).read_bytes()).hexdigest()))
        db.commit()
        for query in ("SELECT count(*) FROM glyph WHERE strokes IS NOT NULL", "SELECT count(*) FROM pitch"):
            print(db.execute(query).fetchone()[0])
        assert db.execute("PRAGMA quick_check").fetchone() == ("ok",)
    output.replace(args.output)


if __name__ == "__main__":
    main()
