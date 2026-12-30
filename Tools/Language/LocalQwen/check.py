"""Validate teacher logits and row identity without publishing prompts."""
import hashlib
import math
from pathlib import Path
import sys


def validate(source, result):
    total = 0
    seen = set()
    with source.open(encoding="utf-8") as inputs, result.open(encoding="utf-8") as scores:
        for index, (line, prediction) in enumerate(zip(inputs, scores, strict=True), 1):
            left, *words = line.rstrip("\n").split("\t")
            identity, *values = prediction.rstrip("\n").split("\t")
            if (left in seen or left != identity or len(words) != len(values) or
                    not 1 <= len(words) <= 24 or len(words) != len(set(words)) or
                    any(not math.isfinite(float(x)) or not -500 <= float(x) <= 0.001 for x in values)):
                raise ValueError(f"invalid teacher row {index}")
            seen.add(left)
            total += len(words)
    if total == 0:
        raise ValueError("empty teacher file")
    print(f"verified {len(seen)} contexts and {total} candidates")
    for path in (source, result):
        print(hashlib.sha256(path.read_bytes()).hexdigest(), path.name)


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit("usage: check.py teacher.tsv teacher-scores.tsv")
    validate(*map(Path, sys.argv[1:]))
