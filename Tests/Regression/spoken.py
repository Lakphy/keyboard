"""Measure extension coverage and collisions, not general user accuracy.

After make app, run python3 -B Tests/Regression/spoken.py. Both passes use the
same executable, the same statistical models, and an empty learning history.
Use --previous-index with an older pinyin.kbd to test single-syllable
refinement of abbreviations displaced by the previous supplement.
"""
import argparse
from collections import defaultdict
import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "Tools/Language"))
import conversation  # noqa: E402

BASE = (ROOT / "Data/pinyin.tsv", ROOT / "Data/Language/conversation.tsv")


def rows(path):
    with path.open(encoding="utf-8") as source:
        for line in source:
            if line.startswith("#"):
                continue
            code, word, weight = line.strip().split("\t")
            yield int(weight), code, word


def check_encoder():
    readings = {"想": (100, "xiang"), "想睡": (10, "xiang shui"), "睡": (50, "shui"),
                "觉": (30, "jue"), "睡觉": (100, "shui jiao")}
    assert conversation.spelling("想睡觉", readings) == "xiang shui jiao"
    assert conversation.spelling("必须得", readings) == "bi xu dei"
    assert list(conversation.variants("谁", "shui", {"谁": {"shui": 96, "shei": 4}})) == ["shui"]
    assert list(conversation.variants("谁", "shui", {"谁": {"shui": 95, "shei": 5}})) == ["shui", "shei"]
    # shou ji k is shared, while shou ji ke and shou ji ka are distinct.
    prior = [(140, "shou ji ka", "手机卡")]
    extra = [(310, "shou ji ke", "手机壳")]
    assert list(conversation.protect(prior, extra))[0][0] == 139


def query(tool, index, model, keys):
    requests = "".join(f"-\t{key}\n" for key in keys)
    raw = subprocess.check_output([tool, "check-correction", index, model], input=requests, encoding="utf-8")
    # Keep only the default arm. Empty slots denote partial candidates.
    results = [json.loads(line)[1] for line in raw.splitlines()]
    assert len(results) == len(keys)
    return dict(zip(keys, results))


def check_refinement(args, folder):
    sample = folder / "sample.tsv"
    index = sample.with_suffix(".kbd")
    sample.write_text(
        "bei dou xing\t北斗星\t18\nbing du xing\t病毒性\t300\n"
        "lie hu zuo\t猎户座\t10\nbei gong shi hu\t杯弓市虎\t1\nbeidx\t原词\t100\n"
        "# keyboard: supplementary phrases\nbie dan xin\t别担心\t110\nbu gan shuo\t不敢说\t90\n",
        encoding="utf-8")
    subprocess.run([args.tool, "build", sample, index], check=True)
    rows = query(args.tool, index, args.model, ["bdoux", "bdxing", "bgshih", "lhzuo", "beidx"])
    assert rows["bdoux"][:1] == ["北斗星"]
    assert rows["bdxing"][:2] == ["病毒性", "北斗星"]
    assert rows["bgshih"][:1] == ["杯弓市虎"]  # b-g-sh overlaps b-g-s-h.
    assert "猎户座" not in rows["lhzuo"]  # No collision.
    assert rows["beidx"] == ["原词"]  # An explicit code is reserved.


def refinements(args, before, pairs, old_codes, keys):
    # Freeze the lost cohort using only the base and previous dictionaries.
    previous = query(args.tool, args.previous_index, args.model, keys)
    lost = {(key, word) for key, word in pairs
            if word in before[key][:5] and word not in previous[key][:5]}
    probes = defaultdict(set)
    for key, word in sorted(lost):
        for syllables in old_codes[key, word]:
            for i, part in enumerate(syllables):
                if len(part) > 1:
                    probes[key, word].add(key[:i] + part + key[i+1:])
    if not probes:
        print("No displaced abbreviations with a longer reading.")
        return
    spellings = sorted({k for variants in probes.values() for k in variants})
    old = query(args.tool, args.previous_index, args.model, spellings)
    new = query(args.tool, args.index, args.model, spellings)
    print(f"displaced {len(lost)}, refinable {len(probes)}")
    total = sum(map(len, probes.values()))
    for limit in (1, 5, 9):
        def hits(results):
            return {(group, k) for group, codes in probes.items() for k in codes if group[1] in results[k][:limit]}
        prev, curr = hits(old), hits(new)
        for name, n, a, b in (
            ("all spellings", total, prev, curr),
            ("any spelling per word", len(probes), {g for g, _ in prev}, {g for g, _ in curr}),
        ):
            print(f"  Top{limit} {name} n {n}: {len(a)} -> {len(b)}, lost {len(a-b)}, gained {len(b-a)}")


def compare(args, baseline):
    groups = defaultdict(set)
    for weight, code, word in rows(conversation.SUPPLEMENT_OUTPUT):
        full, short = code.replace(" ", ""), "".join(p[0] for p in code.split())
        groups["full"].add((full, word))
        groups["initials"].add((short, word))
        for key, required in conversation.aliases(code, weight):
            if not required:
                groups["mixed"].add((key, word))
    keys = sorted({key for group in groups.values() for key, _ in group})
    before = query(args.tool, baseline, args.model, keys)
    after = query(args.tool, args.index, args.model, keys)
    # Count only pre-existing dictionary words at their matching keys.
    # Other changes to composed sentences do not count as protected hits.
    changes = {key for key in keys if before[key][:1] != after[key][:1]}
    print(f"affected keys {len(keys)}, first changed {len(changes)}")
    old_codes = defaultdict(set)
    for path in BASE:
        for weight, code, word in rows(path):
            parts = tuple(code.split())
            short = "".join(p[0] for p in parts)
            if short in before and word in before[short]:
                old_codes[short, word].add(parts)
            for key, _ in conversation.aliases(code, weight):
                if key in before and word in before[key]:
                    groups["existing"].add((key, word))
                    if weight >= 30:
                        groups["existing>=30"].add((key, word))
    for name, group in groups.items():
        print(name, "n", len(group))
        for rank in (1, 5, 9):
            old = {(key, word) for key, word in group if word in before[key][:rank]}
            new = {(key, word) for key, word in group if word in after[key][:rank]}
            print(f"  Top{rank} {len(old)} -> {len(new)}, lost {len(old-new)}, gained {len(new-old)}")
    if args.previous_index:
        refinements(args, before, groups["existing"], old_codes, keys)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tool", type=Path, default=ROOT / ".build/release/keyboard-tool")
    parser.add_argument("--model", type=Path, default=ROOT / "build/contexts.kbl")
    parser.add_argument("--index", type=Path, default=ROOT / "build/pinyin.kbd")
    parser.add_argument("--previous-index", type=Path, help="Previous pinyin.kbd including spoken phrases")
    args = parser.parse_args()
    check_encoder()
    with TemporaryDirectory() as directory:
        check_refinement(args, Path(directory))
        inputs = Path(directory) / "base.tsv"
        inputs.write_bytes(b"".join(path.read_bytes() for path in BASE))
        baseline = inputs.with_suffix(".kbd")
        subprocess.run([args.tool, "build", inputs, baseline], check=True)
        compare(args, baseline)


if __name__ == "__main__":
    main()
