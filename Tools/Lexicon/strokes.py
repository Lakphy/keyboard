#!/usr/bin/env python3
"""Generate Data/strokes.tsv from pinned Conway Stroke Data and the bundled lexicon."""

import hashlib
import sys
from pathlib import Path
from typing import Optional
from urllib.request import urlopen

DATA = Path(__file__).resolve().parents[2] / "Data"
REVISION = "9cc6aab87b41a7ffe81734520f2ae01a0fc898dc"
SOURCE = "stroke-input/stroke-input-data"
CHECKSUMS = {
    "sequence-characters.txt": "1ce33d824df88505c78ef3c22991eeeee1581fa6be1b6aac0b4ef95ad72c7369",
    "characters-traditional.txt": "a127aace4305b1aae3dfa2f29609376cecb7cbcf66060c15604314363fa51c85",
}


def source_lines(name: str, directory: Optional[Path]) -> list[str]:
    if directory is not None:
        raw = (directory / name).read_bytes()
    else:
        with urlopen(f"https://raw.githubusercontent.com/{SOURCE}/{REVISION}/{name}", timeout=90) as response:
            raw = response.read()
    if hashlib.sha256(raw).hexdigest() != CHECKSUMS[name]:
        raise ValueError(f"Unexpected checksum for {name} at {REVISION}")
    return [line for line in raw.decode("utf-8").splitlines() if line and not line.startswith("#")]


def main() -> None:
    if len(sys.argv) > 2:
        raise SystemExit("Usage: python3 Tools/Lexicon/strokes.py [local-source-directory]")
    directory = Path(sys.argv[1]) if len(sys.argv) == 2 else None
    with (DATA / "characters.tsv").open(encoding="utf-8") as catalog:
        weights = {row.split("\t", 1)[0]: 0 for row in catalog}
    with (DATA / "pinyin.tsv").open(encoding="utf-8") as lexicon:
        for row in lexicon:
            if row.startswith("#"):
                continue
            _, word, weight = row.split("\t")
            if word in weights:
                # Alternate readings and spelling aliases can carry the same weight.
                weights[word] = max(weights[word], int(weight))

    traditional = set(source_lines("characters-traditional.txt", directory))
    codes = {char: set() for char in weights}
    for row in source_lines("sequence-characters.txt", directory):
        code, chars = row.split("\t")
        if not code or not chars or set(code) - set("12345"):
            raise ValueError(f"Invalid stroke row {row!r}")
        for char in chars:
            if char in codes:
                codes[char].add(code)

    rows = [
        "# Conway Stroke Data. Copyright 2021--2026 Conway. CC BY 4.0 https://creativecommons.org/licenses/by/4.0/\n",
        f"# https://github.com/{SOURCE}/tree/{REVISION}\n",
        "# Filtered, expanded, deduplicated and reordered for keyboard. See THIRD_PARTY_NOTICES.md.\n",
    ]
    for char in sorted(weights, key=lambda c: (-weights[c], c in traditional, c)):
        for code in sorted(codes[char]):
            rows.append(f"{code}\t{char}\n")

    missing = [char for char, sequences in codes.items() if not sequences]
    if missing:
        raise ValueError(f"Missing stroke data for {len(missing)} characters, including {missing[:10]}")
    output = "".join(rows).encode("utf-8")
    (DATA / "strokes.tsv").write_bytes(output)
    print(f"{len(codes):,} characters, {sum(map(len, codes.values())):,} stroke mappings. "
          f"SHA-256 {hashlib.sha256(output).hexdigest()}")


if __name__ == "__main__":
    main()
