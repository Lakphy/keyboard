#!/usr/bin/env python3
"""Rebuild Data/pinyin.tsv from pinned open dictionaries. Requires Python 3.9+."""

import hashlib
import json
import re
import sys
import unicodedata
from pathlib import Path
from typing import Optional
from urllib.request import urlopen

import collocations
import domains

HERE = Path(__file__).resolve().parent
OUTPUT = HERE.parents[1] / "Data" / "pinyin.tsv"
RESERVED = {"n", "ng", "m", "hm"}  # reserved for initials
RIME = (
    "rime/rime-pinyin-simp/615f87326eb3a03bc529c1e0c63b2f6bd30fa456/pinyin_simp.dict.yaml",
    "e341598343a0f0f2035bb1aafc34a7f3bb7887deeecb3f60796262aaa2983e6b",
)
JIEBA = (
    "chinese-data/pinyin-pro-data/815fe17f80fc7a76aa2b21a842e68229e4b72a4a/data/complete.json",
    "9a50ce34c9b2ac1d65a53c30bbb01161efa18adf9be370e4e4a289dbc7d1b4a4",
)


def download(path: str, checksum: str, directory: Optional[Path] = None) -> str:
    if directory is None:
        with urlopen("https://raw.githubusercontent.com/" + path, timeout=90) as response:
            data = response.read()
    else:
        data = (directory / Path(path).name).read_bytes()
    if hashlib.sha256(data).hexdigest() != checksum:
        raise ValueError(f"Checksum mismatch for {path}")
    return data.decode("utf-8")


def normalize(reading: str) -> str:
    text = unicodedata.normalize("NFD", reading).replace("u\u0308", "v")
    return "".join(c for c in text if not unicodedata.combining(c))


def build(directory: Optional[Path] = None) -> dict[tuple[str, str], int]:
    def source(path: str, checksum: str) -> str:
        return download(path, checksum, directory)

    entries = {}
    # Rime's weights come from an input method. Prefer these to segmentation
    # counts and keep the distinct readings of polyphonic characters.
    body = source(*RIME).split("\n...\n", 1)[1]
    for row in body.strip().splitlines():
        word, code, weight = row.split("\t")
        if code in RESERVED:
            continue
        entries[code, word] = max(1, int(weight))
    syllables = {code for code, word in entries if len(word) == 1}
    syllables.update(["nve", "lve"])

    # pinyin-pro-data's complete.json contains Jieba counts scaled by 1e-12.
    # Skip rare names and numerical fragments. Cap supplemental weights so
    # outliers in the source corpus don't displace everyday IME candidates.
    for word, (reading, rate, tag) in json.loads(source(*JIEBA)).items():
        count = round(rate * 10**12)
        if count < 4 and tag in {"nr", "nrt", "nrfg", "m", "mq"}:
            continue
        code = normalize(reading)
        if not RESERVED.isdisjoint(code.split()):
            continue
        if len(word) == 1:
            weight = 1
        else:
            weight = min(2000, max(1, count // 2))
        entries.setdefault((code, word), weight)

    for line in (HERE / "supplement.tsv").read_text(encoding="utf-8").splitlines():
        if line and not line.startswith("#"):
            code, word, weight = line.split("\t")
            entries[code, word] = int(weight)

    # Common conversation, office, macOS and engineering phrases. Preserve a
    # stronger existing weight when these terms also occur in the base data.
    for line in (HERE / "modern.tsv").read_text(encoding="utf-8").splitlines():
        if line and not line.startswith("#"):
            code, word, weight = line.split("\t")
            entries[code, word] = max(entries.get((code, word), 0), int(weight))

    collocations.merge(entries)
    domains.merge(entries, source)

    for (code, word), weight in list(entries.items()):
        if word.isascii() and code == word.lower() and code.isalpha() and 0 < weight <= 65535:
            continue  # direct spelling of a technical term
        parts = code.split(" ")
        if (len(parts) != len(word) or not 0 < len(parts) <= 16
                or not syllables.issuperset(parts) or weight < 1
                or not re.fullmatch("[〇㐀-䶿一-鿿]+", word)):
            raise ValueError(f"Invalid entry: {code!r} {word!r} {weight}")
        # Support both common keyboard spellings of 略 and 虐.
        alias = code.replace("lue", "lve").replace("nue", "nve")
        if alias == code:
            alias = code.replace("lve", "lue").replace("nve", "nue")
        if alias != code:
            entries[alias, word] = max(weight, entries.get((alias, word), 0))
    return entries


def main() -> None:
    if len(sys.argv) > 2:
        raise SystemExit("Usage: python3 Tools/Lexicon/build.py [local-source-directory]")
    entries = build(Path(sys.argv[1]) if len(sys.argv) == 2 else None)
    rows = sorted(entries.items(), key=lambda row: (-row[1], row[0]))
    notice = "# Modified for keyboard from Rime pinyin-simp (Apache-2.0) and other sources. See THIRD_PARTY_NOTICES.md.\n"
    text = notice + "".join(f"{code}\t{word}\t{weight}\n" for (code, word), weight in rows)
    OUTPUT.parent.mkdir(parents=True, exist_ok=True)
    OUTPUT.write_bytes(text.encode("utf-8"))
    print(f"{len(rows):,} entries. SHA-256 {hashlib.sha256(text.encode()).hexdigest()}")


if __name__ == "__main__":
    main()
