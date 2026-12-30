"""Measure exact dictionary completions, not natural next-word accuracy.

Run after make app. Both engines see the same prompts, all from published
dictionary rows. Each distinct prefix counts once and accepts any qualifying
tail. For comparisons across dictionary changes use --dictionary with frozen
TSV input(s) shared by both engines.
"""
import argparse
from collections import defaultdict
import hashlib
from pathlib import Path

from association import Case, ROOT, associate


def stems(paths):
    tails = defaultdict(set)
    for path in paths:
        with path.open(encoding="utf-8") as rows:
            for row in rows:
                if row.startswith("#") or not row.strip():
                    continue
                _, text, weight = row.rstrip("\n").split("\t")
                if not 5 <= len(text) <= 12 or int(weight) < 20:
                    continue
                if all("一" <= char <= "鿿" for char in text):
                    for cut in range(3, len(text)):
                        tails[text[:cut]].add(text[cut:])
    return [Case(str(len(prefix)) if len(prefix) < 5 else "5+", prefix,
                 "-", "|".join(sorted(words))) for prefix, words in sorted(tails.items())]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dictionary", type=Path, nargs="+",
                        default=[ROOT / "Data/pinyin.tsv", ROOT / "Data/Language/conversation.tsv"])
    parser.add_argument("--baseline-dir", type=Path, required=True,
                        help="Directory with keyboard-tool, pinyin.kbd and the five model files")
    parser.add_argument("--tool", type=Path, default=ROOT / ".build/release/keyboard-tool")
    parser.add_argument("--index", type=Path, default=ROOT / "build/pinyin.kbd")
    parser.add_argument("--model", type=Path, default=ROOT / "build/contexts.kbl")
    args = parser.parse_args()
    cases = stems(args.dictionary)
    digest = hashlib.sha256("".join("\t".join(t) + "\n" for t in cases).encode()).hexdigest()
    print(f"词典前缀补全，共 {len(cases)} 条，SHA-256 {digest}")
    old = args.baseline_dir
    before = associate(cases, old / "keyboard-tool", old / "pinyin.kbd", old / "contexts.kbl")
    after = associate(cases, args.tool, args.index, args.model)
    print("前缀字数\t总数\t排名上限\t基线命中\t当前命中\t新增\t回退")
    for group in ("3", "4", "5+", "all"):
        pairs = [(case.rank(a), case.rank(b)) for case, a, b in zip(cases, before, after)
                 if group == "all" or case.group == group]
        for k in (1, 5, 9):
            hits = [(0 < a <= k, 0 < b <= k) for a, b in pairs]
            print(group, len(hits), k, sum(a for a, _ in hits), sum(b for _, b in hits),
                  sum(b and not a for a, b in hits), sum(a and not b for a, b in hits), sep="\t")


if __name__ == "__main__":
    main()
