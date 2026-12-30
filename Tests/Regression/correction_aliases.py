"""Measure both readings when an abbreviated syllable looks like an extra key.

Each (code, mixed word, corrected word) counts once. Generate pairs from the
same text dictionaries for both engines. No learning or previous text is
used. This tests availability and order, not the likelihood of either intent.
"""
import argparse
from hashlib import sha256
from pathlib import Path

from correction import ROOT, neighbors, paired


def collisions(paths):
    best, phrases = {}, []
    for path in paths:
        with path.open(encoding="utf-8") as stream:
            for line in stream:
                if line.startswith("#") or not line.strip():
                    continue
                spelling, word, weight = line.rstrip("\n").split("\t")
                parts, freq = spelling.split(), int(weight)
                if not 2 <= len(parts) == len(word) <= 4 or not all("一" <= c <= "鿿" for c in word):
                    continue
                if freq >= 500:
                    code = "".join(parts)
                    if code not in best or best[code][0] < freq:
                        best[code] = (freq, word)
                if len(parts) >= 3 and freq >= 30:
                    phrases.append((word, parts))
    near = neighbors()
    cases = set()
    for word, parts in phrases:
        # One non-final initial among full syllables. The shortened string
        # must spell a frequent word and the initial must neighbor a key.
        for i, part in enumerate(parts[:-1]):
            if len(part) < 2:
                continue
            left, right = "".join(parts[:i]), "".join(parts[i+1:])
            shorter, initial = left + right, part[0]
            if shorter not in best:
                continue
            if any(c in near[initial] for c in left[-1:] + right[:1]):
                cases.add((left + initial + right, word, best[shorter][1]))
    return sorted(cases)


def report(label, rows):
    for k in (1, 2, 5):
        hits = [(target in a[:k], target in b[:k]) for target, a, b in rows]
        before, after = sum(a for a, _ in hits), sum(b for _, b in hits)
        lost = sum(a and not b for a, b in hits)
        gained = sum(b and not a for a, b in hits)
        print(label, len(hits), k, before, after, lost, gained, sep="\t")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline-dir", type=Path, required=True)
    parser.add_argument("--tool", type=Path, default=ROOT / ".build/release/keyboard-tool")
    parser.add_argument("--index", type=Path, default=ROOT / "build/pinyin.kbd")
    parser.add_argument("--model", type=Path, default=ROOT / "build/contexts.kbl")
    parser.add_argument("--dictionary", type=Path, nargs="+",
                        default=[ROOT / "Data/pinyin.tsv", ROOT / "Data/Language/conversation.tsv",
                                 ROOT / "Data/Language/spoken.tsv"])
    args = parser.parse_args()
    cases = collisions(args.dictionary)
    digest = sha256("".join("\t".join(case) + "\n" for case in cases).encode()).hexdigest()
    print("混拼与误触同码组合", len(cases), "SHA-256", digest)
    queries = [("-", code) for code, _, _ in cases]
    old, new = paired(queries, args.tool, args.index, args.model, args.baseline_dir)
    rows = list(zip(cases, old, new))
    original = [r for r in rows if r[1][:1] == [r[0][1]]]
    print("group", "n", "k", "before", "after", "lost", "gained", sep="\t")
    for label, subset in (("all", rows), ("old-mixed-first", original)):
        report(label + ".mixed", [(mixed, a, b) for (_, mixed, _), a, b in subset])
        report(label + ".repair", [(repair, a, b) for (_, _, repair), a, b in subset])


if __name__ == "__main__":
    main()
