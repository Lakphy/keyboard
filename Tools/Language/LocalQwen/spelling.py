"""Paired spelling replay. Run after 'make app' on the same machine.

python3 -B Tools/Language/LocalQwen/spelling.py --synthetic
python3 -B Tools/Language/LocalQwen/spelling.py --base-dir build/v20/base --overlap 128
python3 -B Tools/Language/LocalQwen/spelling.py --baseline --base-dir build/v20/base
python3 -B Tools/Language/LocalQwen/spelling.py --learn

The full test needs the hashed public v19 cache (Docs/Qwen-v19.md). The
synthetic smoke test is independent of that cache. No personal input data,
settings or user dictionaries are opened. No raw text goes to the report.

Intervals model a request triggered by the first key. "cached" applies a
ready forecast from the start. "off" uses the new decoder only. "original"
uses the supplied old modules. Each row counts complete-spelling hits.
Homophone rows are a subset of full spellings. Edit classes partition typos.
Each arm starts with no learned preferences. Timings exclude UI and IMK.
"""
import argparse
from collections import defaultdict
from hashlib import sha256
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
sys.path.insert(0, str(ROOT / "Tests/Regression"))
from correction import mutations, neighbors

DIGEST = "ca6149826956e250fab98dde0e922b6e9d6d16c7912a442fa3753078da7b13f0"
# Pairs with different intended words for the same spelling. Not a blind test.
SMOKE = [
    ("我正在修改桌面", "背景"), ("下周要出差去", "北京"),
    ("睡前给小朋友讲个", "故事"), ("受加息影响全球", "股市"),
    ("请向有关部门", "反映"), ("接种后出现过敏", "反应"),
    ("医院里有很多", "医生"), ("他为教育事业奉献了", "一生"),
    ("他利用手中的", "权力"), ("依法维护自己的合法", "权利"),
    ("自动取款机只能提取", "现金"), ("引进国外的", "先进"),
    ("请记录下会议的具体", "时间"), ("理论需要联系", "实践"),
    ("这座寺庙始建于", "公元"), ("周末带孩子去逛", "公园"),
]


def inputs(args):
    if args.synthetic:
        rows = SMOKE
    else:
        raw = (ROOT / "build/v19/qwen/novel.tsv").read_bytes()
        if sha256(raw).hexdigest() != DIGEST:
            raise SystemExit("v19 public cache fingerprint mismatch")
        rows = [line.split("\t")[:2] for line in raw.decode().splitlines()]

    # Derive spellings and ambiguity from the dictionary, never the tested
    # rankings. Deterministic highest-weight reading for polyphonic words.
    target = {word for _, word in rows}
    readings, ambiguous, first = {}, set(), {}
    with (ROOT / "Data/pinyin.tsv").open(encoding="utf-8") as f:
        for line in f:
            if line.startswith("#"):
                continue
            spelling, word, weight = line.rstrip().split("\t")
            if not re.fullmatch("[a-z]+( [a-z]+)+", spelling):
                continue
            if first.setdefault(spelling, word) != word:
                ambiguous.add(spelling)
            if word in target:
                readings[word] = max(readings.get(word, (-1, "")), (int(weight), spelling))

    near = neighbors()
    cases = []
    for context, word in rows:
        if word not in readings:
            continue
        spelling = readings[word][1]
        full = spelling.replace(" ", "")
        initials = "".join(s[0] for s in spelling.split())
        seed = sha256(f"{context}\t{word}".encode()).digest()
        # Select a single edit without looking at engine output. Keep collisions
        # (an edited input might also be a perfectly valid different word).
        variants = defaultdict(set)
        for kind, typo in mutations(full, near):
            if kind in ("missing", "swap", "neighbor", "repeat"):
                variants[kind].add(typo)
        kind = sorted(variants)[int.from_bytes(seed[:4], "big") % len(variants)]
        choices = sorted(variants[kind])
        typo = choices[int.from_bytes(seed[4:8], "big") % len(choices)]
        cases.append((seed, [context, word, full, initials, typo, kind, str(int(spelling in ambiguous))]))
    # Disjoint part of the seed for sampling. Keep each context's arms together.
    cases.sort(key=lambda case: case[0][8:])
    selected = cases[:args.sample]
    if not selected:
        raise SystemExit("No cases")
    data = "".join("\t".join(row) + "\n" for _, row in selected).encode()
    print(f"input={len(rows)} dictionary={len(cases)} sampled={len(selected)} sha256={sha256(data).hexdigest()}",
          file=sys.stderr)
    return data


def replay(args, work, data, baseline):
    modules = args.base_dir if baseline and args.base_dir else ROOT / ".build/release"
    binary = work / ("baseline" if baseline else "enhanced")
    sources = ["-D", "BASELINE"] if baseline else [
        *sorted((ROOT / "Sources/keyboard").glob("LocalQwen*.swift")),
        ROOT / "Sources/keyboard/SpellingRanker.swift"]
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-O", "-parse-as-library",
                    "-I", modules, *(modules / (name + ".o") for name in
                                     ("KeyboardCore", "KeyboardPinyin", "KeyboardEnglish")),
                    *sources, HERE / "spelling.swift", "-o", binary], check=True)
    index = ROOT / "build/pinyin.kbd"
    if baseline and args.base_dir and (args.base_dir / "pinyin.kbd").is_file():
        index = args.base_dir / "pinyin.kbd"
    print(f"modules={modules} index={index}", file=sys.stderr)
    command = [binary, ROOT / "build", ROOT / "Data/english.txt", index]
    if not baseline:
        command.extend([args.model, str(args.overlap)])
    env = dict(os.environ, SWIFT_DETERMINISTIC_HASHING="1")
    if args.learn:
        env["REPLAY_PROFILE"] = str(work / ("original-profile" if baseline else "paired-profile"))
    else:
        env.pop("REPLAY_PROFILE", None)
    return subprocess.check_output(command, input=data, env=env)


def summarize(traces):
    times, menus = defaultdict(list), defaultdict(dict)
    for trace in traces:
        for line in trace.decode().splitlines():
            kind, *fields = line.split("\t")
            if kind == "time":
                arm, group, *ns = fields
                times[arm, group].extend(map(int, ns))
            elif kind == "rank":
                index, group, arm, rank, head = fields
                menus[index, group][arm] = (int(rank), head)
            elif kind == "model":
                print("#", *fields)
            else:
                raise ValueError(kind)
    print("arm", "group", "n", "p50_us", "p95_us", "p99_us", "max_us", sep="\t")
    for (arm, group), values in sorted(times.items()):
        values.sort()
        us = [values[(len(values) * p + 99) // 100 - 1] / 1000 for p in (50, 95, 99, 100)]
        print(arm, group, len(values), *(f"{v:.3f}" for v in us), sep="\t")

    expected = set(next(iter(menus.values())))
    baseline = "original" if "original" in expected else "off"
    results = defaultdict(list)
    for (_, group), arms in menus.items():
        if set(arms) != expected:
            raise SystemExit("Incomplete paired replay")
        old, first = arms[baseline]
        for mode, (new, head) in arms.items():
            results[mode, group].append((old, new, first != head))
    print("arm", "group", "n", "changed1", *(f"{label}{k}" for k in [1, 5, 9]
          for label in ("before", "after", "gain", "loss")), sep="\t")
    for (mode, group), outcomes in sorted(results.items()):
        metrics = []
        for k in [1, 5, 9]:
            hits = [(0 < a <= k, 0 < b <= k) for a, b, _ in outcomes]
            metrics.extend([sum(a for a, _ in hits), sum(b for _, b in hits),
                            hits.count((False, True)), hits.count((True, False))])
        print(mode, group, len(outcomes), sum(changed for _, _, changed in outcomes), *metrics, sep="\t")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--sample", type=int, help="deterministic context count (default all)")
    parser.add_argument("--synthetic", action="store_true", help="small standalone smoke test")
    parser.add_argument("--baseline", action="store_true", help="do not load or call Qwen")
    parser.add_argument("--learn", action="store_true", help="confirm one public word after each matched trial")
    parser.add_argument("--base-dir", type=Path, help="also replay with original Release modules and pinyin.kbd")
    parser.add_argument("--model", type=Path, default=Path.home() / "Library/Application Support/keyboard/LocalQwen")
    parser.add_argument("--overlap", type=int, default=0, help="extra contexts for outstanding-request timing")
    args = parser.parse_args()
    if args.sample is not None and args.sample < 1 or args.overlap < 0 or args.baseline and args.overlap:
        parser.error("Invalid sample count, or --overlap used with --baseline")
    data = inputs(args)
    with TemporaryDirectory() as temp:
        work = Path(temp)
        shutil.copyfile(ROOT / "Sources/KeyboardPinyin/Resources/emoji.kbi", work / "emoji.kbi")
        traces = []
        print("# synthetic feedback" if args.learn else "# no personal history")
        if args.baseline or args.base_dir:
            traces.append(replay(args, work, data, True))
        if not args.baseline:
            traces.append(replay(args, work, data, False))
        summarize(traces)
