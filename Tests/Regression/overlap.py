"""Audit exact training-fragment overlap and rescore frozen offline reports.

    python3 -B Tests/Regression/overlap.py --reports build/iteration/report

Every task derived from a matched fragment is excluded, including predictions
where the engine saw only a prefix. Shared substrings and n-grams are retained.
No data is fetched. Only matching fragment SHA-256 values are cached locally.
"""
import argparse
from collections import defaultdict
from contextlib import redirect_stdout
import csv
import gzip
import hashlib
from pathlib import Path
import re
import sys
import tempfile

import dialogue
import infix
from association import parse_words


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "Tools/Language"))
from corpus import SOURCES


CACHE = ROOT / "build/association/overlap.sha256"
CACHE_DIGEST = "75dec1e4807c46865cf3f184091bf25ae783208daf30db17018b90c471f2f73c"


def frozen_cases(source, dictionary):
    """Pair every case with its full source text, using frozen task order."""
    test = source / "lccc_base_test.jsonl.gz"
    texts = dialogue.turns(test)
    readings, phrases, ambiguous = dialogue.dictionary(dictionary, texts)
    batches = {}
    previous = set()
    for name, offset, size, digest in (
        ("first", 0, 1500, dialogue.TASKS_SHA256),
        ("reserve", 1500, 1500, dialogue.RESERVE_SHA256),
        ("fresh", 3000, 2000, dialogue.FRESH_SHA256),
    ):
        samples = dialogue.sample(texts, readings, phrases, offset, size)
        cases = dialogue.make_cases(samples, phrases, ambiguous, digest)
        full = [text for text, _ in samples]
        tail = [text for text in full if text[-1] in ambiguous]
        words = [text for text in full if text[-2:] in phrases]
        origins = full + tail + tail + full + words
        if len(origins) != len(cases):
            raise SystemExit("句尾任务与原句数量不符")
        batches[name] = list(zip(cases, origins))
        previous.update(full)
    fragments = infix.fragments(test) - previous
    samples = infix.select(fragments, infix.vocabulary(dictionary))
    cases = infix.make_cases(samples)
    batches["infix"] = list(zip(cases, [text for text, _, _ in samples] * 2))
    return batches


def verify_training(source):
    for name, (_, expected) in SOURCES.items():
        digest = hashlib.sha256()
        with (source / name).open("rb") as stream:
            for block in iter(lambda: stream.read(1024 * 1024), b""):
                digest.update(block)
        if digest.hexdigest() != expected:
            raise SystemExit(f"{name} 与固定训练文件哈希不一致")


def train_matches(source, wanted):
    # Mirrors Tools/Language/count.cpp: skip ASCII spaces, every non-Han
    # character (including raw JSON delimiters) breaks the current span.
    spans = re.compile("[一-鿿]+")
    found = set()
    for name in SOURCES:
        opener = gzip.open if name.endswith(".gz") else open
        with opener(source / name, "rt", encoding="utf-8") as stream:
            for line in stream:
                found.update(wanted.intersection(spans.findall(line.replace(" ", ""))))
    return found


def fragment_hash(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def exclusions(source, batches):
    verify_training(source)
    if CACHE.is_file() and hashlib.sha256(CACHE.read_bytes()).hexdigest() == CACHE_DIGEST:
        return set(CACHE.read_text(encoding="ascii").splitlines())
    wanted = {text for batch in batches.values() for _, text in batch}
    hits = {fragment_hash(text) for text in train_matches(source, wanted)}
    data = "".join(h + "\n" for h in sorted(hits)).encode("ascii")
    if hashlib.sha256(data).hexdigest() != CACHE_DIGEST:
        raise SystemExit("重建的排除清单与固定哈希不一致")
    CACHE.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=CACHE.parent, delete=False) as tmp:
        tmp.write(data)
    Path(tmp.name).replace(CACHE)
    return hits


def score(path, batch, excluded):
    with path.open(encoding="utf-8", newline="") as stream:
        rows = list(csv.DictReader(stream, delimiter="\t"))
    if len(rows) != len(batch):
        raise SystemExit(f"{path} 条数不符")
    groups = defaultdict(list)
    for i, (row, (case, original)) in enumerate(zip(rows, batch), 1):
        if any(row.get(k) != v for k, v in case._asdict().items()):
            raise SystemExit(f"{path} 第 {i} 条与冻结清单不符")
        results = groups[case.group]
        if fragment_hash(original) in excluded:
            continue
        ranks = []
        for prefix in ("baseline_", ""):
            value = row[prefix + "rank"]
            if prefix and not value:
                ranks.append(None)
                continue
            rank = case.rank(parse_words(row[prefix + "candidates"], i))
            if value != str(rank):
                raise SystemExit(f"{path} 第 {i} 条候选与记录的排名不符")
            ranks.append(rank)
        results.append(ranks)
    return groups


def print_table(name, groups):
    for group, pairs in groups.items():
        cells = [name, group, str(len(pairs))]
        if not pairs:
            cells.extend(["-"] * 4)
        for ranks in zip(*pairs):
            if None in ranks:
                cells.extend(("-", "-"))
                continue
            for k in (1, 9):
                hits = sum(0 < rank <= k for rank in ranks)
                cells.append(f"{hits} ({hits / len(ranks):.2%})")
        print("\t".join(cells))


def main():
    parser = argparse.ArgumentParser(description="排除训练中出现过的完整汉字段，再统计各任务命中率")
    parser.add_argument("--source", type=Path, default=dialogue.BUILD / "source")
    parser.add_argument("--dictionary", type=Path, default=dialogue.BUILD / "baseline/pinyin.tsv")
    parser.add_argument("--reports", type=Path, help="含 first、reserve、fresh 和 infix 子目录的评测结果目录")
    args = parser.parse_args()
    with redirect_stdout(None):
        batches = frozen_cases(args.source, args.dictionary)
    excluded = exclusions(args.source, batches)
    print(f"排除清单 SHA-256 {hashlib.sha256(CACHE.read_bytes()).hexdigest()}")
    print("batch\tfragments\texcluded\tremaining")
    for name, batch in batches.items():
        unique = {fragment_hash(text) for _, text in batch}
        print(f"{name}\t{len(unique)}\t{len(unique & excluded)}\t{len(unique - excluded)}")
    print("排重后样本极少，表格仅作数据核对，不能据此推断泛化能力。", file=sys.stderr)
    if args.reports:
        print("batch\tgroup\tn\tbaseline@1\tbaseline@9\tcurrent@1\tcurrent@9")
        combined = defaultdict(list)
        for name, batch in batches.items():
            groups = score(args.reports / name / "ranks.tsv", batch, excluded)
            print_table(name, groups)
            if name != "infix":
                for group, pairs in groups.items():
                    combined[group].extend(pairs)
        print_table("dialogue", combined)


if __name__ == "__main__":
    main()
