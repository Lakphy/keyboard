#!/usr/bin/env python3
"""Build Data/characters.tsv from the bundled Pinyin lexicon and pinned public data."""

import hashlib
import io
import re
import unicodedata
import zipfile
from pathlib import Path
from typing import Optional
from urllib.request import urlopen

from local_inputs import source_directory

DATA = Path(__file__).resolve().parents[2] / "Data"
# This version preserves the common simplified stroke counts for 艹, 辶
# and 礻. For example, kTotalStrokes for 草 changed from 9 to 10 in 18.0.
UNIHAN = (
    "https://www.unicode.org/Public/17.0.0/ucd/Unihan.zip",
    "f7a48b2b545acfaa77b2d607ae28747404ce02baefee16396c5d2d7a8ef34b5e",
)
IDS = (
    "https://raw.githubusercontent.com/yi-bai/ids/2f5edf58fe49e4a0dcaba73097756c5f0172da07/ids_lv1.txt",
    "7bd8a7c5908e027645bc688e37c8e14ebb61139eed8b4ece3e93fe37b8c756a0",
)


def fetch(url: str, checksum: str, directory: Optional[Path] = None) -> bytes:
    if directory is not None:
        raw = (directory / Path(url).name).read_bytes()
    else:
        with urlopen(url, timeout=90) as response:
            raw = response.read()
    if hashlib.sha256(raw).hexdigest() != checksum:
        raise ValueError(f"Unexpected checksum for {url}")
    return raw


def tone(reading: str) -> int:
    marks = {"\u0304": 1, "\u0301": 2, "\u030c": 3, "\u0300": 4}
    return next((marks[c] for c in unicodedata.normalize("NFD", reading) if c in marks), 0)


def properties(chars: set[str], directory: Optional[Path] = None) -> dict[str, dict[str, str]]:
    values = {char: {} for char in chars}
    with zipfile.ZipFile(io.BytesIO(fetch(*UNIHAN, directory))) as archive:
        for filename in ["Unihan_IRGSources.txt", "Unihan_Readings.txt"]:
            for line in archive.read(filename).decode("utf-8").splitlines():
                if not line.startswith("U+"):
                    continue
                code, key, value = line.split("\t")
                if key not in {"kRSUnicode", "kTotalStrokes", "kMandarin", "kTGHZ2013", "kXHC1983"}:
                    continue
                char = chr(int(code[2:], 16))
                if char in values:
                    values[char][key] = value

    # U+3007 is an ideographic number, outside Unihan's unified ideographs.
    # Classify it with 囗 per CNS 11643, entry 1-4243.
    values["〇"] = {"kRSUnicode": "31.0", "kTotalStrokes": "1", "kMandarin": "líng"}
    return values


def valid_ids(sequence: str) -> bool:
    # One complete prefix tree, excluding private-use glyphs, opaque stroke
    # patterns and annotations. The pinned source uses only binary/ternary IDCs.
    if not sequence or not "⿰" <= sequence[0] <= "⿽":
        return False
    pending = 1
    for char in sequence:
        if not pending or char.isascii() or "\ue000" <= char <= "\uf8ff":
            return False
        if "⿰" <= char <= "⿽":
            pending += 2 if char in "⿲⿳" else 1
        else:
            pending -= 1
    return pending == 0


def decompositions(directory: Optional[Path] = None) -> dict[str, str]:
    result = {}
    for row in fetch(*IDS, directory).decode("utf-8").splitlines():
        char, primary, *_ = row.split("\t")
        # The first primary sequence is the default glyph. Strip layout
        # details and variant tags instead of merging distinct regional forms.
        first = primary.split(";")[0].split("(")[0]
        sequence = re.sub(r"\[[^\]]*\]|^\{[^}]*\}", "", first)
        if valid_ids(sequence):
            result[char] = sequence

    # Show three identical components explicitly (品 → ⿱口⿰口口) so a
    # character outside the Pinyin dictionary such as 吅 isn't needed.
    for char, sequence in result.items():
        if len(sequence) == 3 and sequence[0] == "⿱":
            pair = result.get(sequence[2])
            if pair == "⿰" + sequence[1] * 2:
                result[char] = sequence[:2] + pair
    return result


def main() -> None:
    directory = source_directory(__doc__, "inputs/lexicon")
    with (DATA / "pinyin.tsv").open(encoding="utf-8") as lexicon:
        chars = {c for row in lexicon if not row.startswith("#")
                 for c in row.split("\t")[1] if c == "〇" or "㐀" <= c <= "鿿"}
    values = properties(chars, directory)
    ids = decompositions(directory)
    rows = []
    for char in sorted(chars):
        fields = values[char]
        radical = int(fields["kRSUnicode"].split(".")[0].rstrip("'"))
        strokes = int(fields["kTotalStrokes"].split()[0])
        if not 1 <= radical <= 214 or not 1 <= strokes <= 255:
            raise ValueError(f"Invalid character metadata for {char}")
        readings = fields.get("kMandarin", "").split()
        for key in ("kTGHZ2013", "kXHC1983"):
            readings.extend(item.split(":")[-1] for item in fields.get(key, "").split())
        pitch = tone(readings[0]) if readings else 0
        pinyin = ",".join(dict.fromkeys(readings))
        rows.append(f"{char}\t{radical}\t{strokes}\t{pitch}\t{ids.get(char, '')}\t{pinyin}\n")
    result = "".join(rows).encode("utf-8")
    (DATA / "characters.tsv").write_bytes(result)
    print(f"{len(rows):,} characters, {len(chars & ids.keys()):,} decompositions. "
          f"SHA-256 {hashlib.sha256(result).hexdigest()}")


if __name__ == "__main__":
    main()
