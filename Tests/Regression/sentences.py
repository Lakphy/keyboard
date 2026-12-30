"""Paired sentence regression on the existing v5 evaluation data.

A whole intent is typed before selecting. Word boundaries are never passed to
either engine. Compare fully spelled, abbreviated-tail and interleaved input.
This reuses a regression corpus, not a fresh blind test.
"""
import argparse
from collections import defaultdict
from hashlib import sha256
import json
from pathlib import Path
import re
from correction import paired
import v5


def samples(fetch, split):
    (_, _, words), _ = v5.prepare(fetch, False)
    # prepare() verifies and loads the pinned pronunciation package.
    from pypinyin import lazy_pinyin
    seen = set()
    rows = []
    for event, initials in words:
        left = event.context[-4:]
        target = left + event.target
        if target in seen:
            continue
        seen.add(target)
        if (sha256(target.encode()).digest()[0] < 48) != (split == "dev"):
            continue
        syllables = lazy_pinyin(target)
        if len(syllables) != len(target) or not all(re.fullmatch("[a-z]+", s) for s in syllables):
            continue
        whole = "".join(syllables)
        mixed = "".join(syllables[:4]) + initials
        alternating = "".join(s if i % 2 == 0 else s[:1] for i, s in enumerate(syllables))
        for group, code in [("full", whole), ("tail", mixed), ("alternate", alternating)]:
            rows.append((group, event.source, code, target))
    return rows


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--baseline-dir", type=Path, required=True, help="Directory with old tool, index and models")
    p.add_argument("--tool", type=Path, default=Path(".build/release/keyboard-tool"))
    p.add_argument("--index", type=Path, default=Path("build/pinyin.kbd"))
    p.add_argument("--split", choices=["dev", "test"], default="test")
    p.add_argument("--fetch", action="store_true")
    args = p.parse_args()
    rows = samples(args.fetch, args.split)
    print(args.split, len(rows), sha256(json.dumps(rows).encode()).hexdigest(), flush=True)
    # Partial commits are blank slots so a prefix cannot earn sentence credit.
    queries = [("-", code) for _, _, code, _ in rows]
    old, new = paired(queries, args.tool, args.index, args.index.with_name("contexts.kbl"), args.baseline_dir)
    results = defaultdict(list)
    for (group, source, _, target), a, b in zip(rows, old, new):
        for part in (source, "all"):
            results[group, part].append([lst.index(target) + 1 if target in lst else 0 for lst in (a, b)])
    print("mode source count top1_before top1_after top5_before top5_after lost1 gained1")
    for key, ranks in sorted(results.items()):
        scores = [sum(0 < row[i] <= k for row in ranks) for k in (1, 5) for i in (0, 1)]
        changes = [sum(a[i] == 1 and a[1-i] != 1 for a in ranks) for i in (0, 1)]
        print(*key, len(ranks), *scores, *changes)


if __name__ == "__main__":
    main()
