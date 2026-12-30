"""Measure candidate ranks offline with a fixed set of independent requests.

    python3 Tests/Regression/association.py --tool .build/release/keyboard-tool \
        --index build/pinyin.kbd --model PATH --output build/association \
        --baseline-tool OLD_TOOL --baseline-index OLD_INDEX
    python3 Tests/Regression/association.py --replay build/association/ranks.tsv

Each input is context TAB pinyin, with "-" denoting absence. The associate CLI
returns a JSON string array per line. Only the text *after* the supplied context
counts. Match any listed target exactly, preserving all nine candidate slots.
Rank 0 means missed. Blank baseline ranks indicate unsupported or unscored cases.
The legacy query CLI ignores context and prints space-separated candidates.
typed-new excludes context-free codes present in the three older TSV suites.
context-pair requires both readings of a contrast pair to be ranked first.
"""
import argparse
import csv
from collections import defaultdict
import hashlib
import json
from pathlib import Path
import subprocess
from typing import NamedTuple


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
CASES = HERE / "association.tsv"
FROZEN_SHA256 = "4528c3538145afd8fc3b0c4a8182eb5c985ab98a9df141b124dde228bd50f8f3"
LIMIT = 9


class Case(NamedTuple):
    group: str
    context: str
    code: str
    expected: str

    def rank(self, words):
        if words is None:
            return None
        targets = self.expected.split("|")
        return next((i for i, word in enumerate(words[:LIMIT], 1) if word in targets), 0)


def load_cases(path):
    raw = path.read_bytes()
    digest = hashlib.sha256(raw).hexdigest()
    if path.resolve() == CASES and digest != FROZEN_SHA256:
        raise SystemExit("固定评测集已变动，请检查文件版本或使用 --cases 指定另一份样例")
    cases, seen = [], set()
    for n, line in enumerate(raw.decode("utf-8").splitlines(), 1):
        parts = line.split("\t")
        if len(parts) != 4 or not all(parts) or not all(parts[-1].split("|")):
            raise SystemExit(f"{path}:{n} 需要分组、上下文、输入码和目标词四列")
        case = Case(*parts)
        key = case.context, case.code
        if key in seen or key == ("-", "-"):
            raise SystemExit(f"{path}:{n} 上下文与输入码重复或均为空")
        seen.add(key)
        cases.append(case)
    if not cases:
        raise SystemExit("评测集为空")
    print(f"{len(cases)} 条样例  SHA-256 {digest}")
    return cases


def parse_words(line, n):
    try:
        words = json.loads(line)
    except json.JSONDecodeError as error:
        raise SystemExit(f"第 {n} 行候选不是有效 JSON") from error
    if not isinstance(words, list) or not all(isinstance(w, str) and w for w in words):
        raise SystemExit(f"第 {n} 行候选必须为字符串数组")
    return words[:LIMIT]


def associate(cases, tool, index, model):
    args = [tool, "associate", index] + ([model] if model else [])
    requests = "".join(f"{c.context}\t{c.code}\n" for c in cases)
    lines = subprocess.check_output(args, input=requests, encoding="utf-8").splitlines()
    if len(lines) != len(cases):
        raise SystemExit(f"预期 {len(cases)} 组候选，收到 {len(lines)} 组")
    return [parse_words(line, n) for n, line in enumerate(lines, 1)]


def legacy(cases, tool, index):
    codes = list(dict.fromkeys(c.code for c in cases if c.code != "-"))
    answers = {"-": None}
    if codes:
        lines = subprocess.check_output([tool, "query", index, *codes], encoding="utf-8").splitlines()
        if len(lines) != len(codes):
            raise SystemExit("旧版候选数量与输入码不符")
        for code, line in zip(codes, lines):
            head, marker, data = line.partition("]  ")
            if not marker or not head.startswith(code + "  ["):
                raise SystemExit("旧版候选格式或顺序不符")
            answers[code] = data.split()[:LIMIT]
    return [answers[c.code] for c in cases]


def replay(cases, path, as_baseline=False):
    with path.open(encoding="utf-8", newline="") as source:
        rows = list(csv.DictReader(source, delimiter="\t"))
    # A --baseline-only export omits predictions unsupported by legacy query.
    typed_only = as_baseline and len(rows) != len(cases)
    selected = [c for c in cases if c.code != "-"] if typed_only else cases
    if not rows or len(rows) != len(selected):
        raise SystemExit("回放数据与评测集的条数不符")
    for n, (case, row) in enumerate(zip(selected, rows), 1):
        if any(row.get(k) != v for k, v in case._asdict().items()) or not row.get("candidates"):
            raise SystemExit(f"回放数据第 {n} 条与评测集不符")
    words = iter(parse_words(row["candidates"], n) for n, row in enumerate(rows, 1))
    return [None if typed_only and c.code == "-" else next(words) for c in cases]


def change(old, new):
    if old is None or old == new:
        return ""
    return "improved" if (new or LIMIT + 1) < (old or LIMIT + 1) else "regressed"


def report(cases, current, baseline, *, frozen, details, aggregate=True, baseline_only=False):
    rows = [[*Case._fields, "rank", "candidates", "baseline_rank", "baseline_candidates", "change"]]
    groups, pairs = defaultdict(list), defaultdict(list)
    known = set()
    if frozen:
        for name in ("pinyin.tsv", "field.tsv", "holdout.tsv"):
            for line in (HERE / name).read_text(encoding="utf-8").splitlines():
                known.add(line.split("\t")[1])

    for case, words, before in zip(cases, current, baseline):
        rank, old = case.rank(words), case.rank(before)
        delta = change(old, rank)
        rows.append([*case, rank, json.dumps(words, ensure_ascii=False), old,
                     json.dumps(before, ensure_ascii=False) if before is not None else "", delta])
        if details and (delta or (old is None and rank != 1)):
            origin = f"{old or '×'} → " if old is not None else ""
            print(f"{case.group} {case.context} {case.code} {case.expected}  {origin}{rank or '×'}")
        labels = [case.group]
        if aggregate and case.code == "-":
            labels.append("prediction")
        elif aggregate:
            labels.append("typed")
            if case.context == "-":
                labels.append("no-context")
            if frozen and (case.context != "-" or case.code not in known):
                labels.append("typed-new")
            if case.group == "context":
                pairs[case.code].append((old, rank))
        for label in dict.fromkeys(labels):
            groups[label].append((old, rank))

    summary = [["group", "version", "n", "top1", "top5", "top9", "mrr@9", "improved", "regressed"]]
    labels = ("baseline", "legacy" if baseline_only else "current")
    for group, items in groups.items():
        for version, ranks in zip(labels, zip(*items)):
            if None in ranks:
                continue
            n = len(ranks)
            hits = [sum(0 < rank <= k for rank in ranks) for k in (1, 5, LIMIT)]
            mrr = sum(1 / r for r in ranks if r) / n
            rates = "  ".join(f"{h}/{n} ({h/n:.1%})" for h in hits)
            shifts, extra = ["", ""], ""
            if version == "current" and all(old is not None for old, _ in items):
                changes = [change(*item) for item in items]
                shifts = [changes.count("improved"), changes.count("regressed")]
                extra = f"  ↑{shifts[0]} ↓{shifts[1]}"
            summary.append([group, version, n, *hits, f"{mrr:.6f}", *shifts])
            print(f"{group:12} {version:8}  Top1/5/9  {rates}  MRR@9 {mrr:.4f}{extra}")
    for index, version in enumerate(labels):
        complete = [p for p in pairs.values() if len(p) == 2 and p[0][index] is not None]
        if complete:
            hits = sum(all(item[index] == 1 for item in p) for p in complete)
            print(f"context-pair {version:8}  两种语境均首选正确 {hits}/{len(complete)}")
            summary.append(["context-pair", version, len(complete), hits, "", "", "", "", ""])
    return rows, summary


def add_engine_options(parser):
    parser.add_argument("--tool", type=Path, default=ROOT / ".build/release/keyboard-tool")
    parser.add_argument("--index", type=Path, default=ROOT / "build/pinyin.kbd")
    parser.add_argument("--model", type=Path)
    parser.add_argument("--replay", type=Path, help="从 ranks.tsv 回放当前结果")
    parser.add_argument("--baseline-tool", type=Path, help="旧版 keyboard-tool，默认使用 query")
    parser.add_argument("--baseline-index", type=Path)
    parser.add_argument("--baseline-only", action="store_true", help="只用旧版 query 跑有拼音的任务")
    parser.add_argument("--baseline-associate", action="store_true", help="基线也使用 associate")
    parser.add_argument("--baseline-model", type=Path, help="指定基线模型并使用 associate")
    parser.add_argument("--baseline-replay", type=Path, help="从另一份 ranks.tsv 读取基线")
    parser.add_argument("--output", type=Path, help="保存排名、变化明细和汇总的目录")
    parser.add_argument("--details", action="store_true", help="列出排名变化或无对照时未命中首选的样例")


def evaluate(parser, args, cases, *, aggregate=True, frozen=False):
    if bool(args.baseline_tool) != bool(args.baseline_index):
        parser.error("--baseline-tool 和 --baseline-index 需同时提供")
    if args.baseline_tool and args.baseline_replay:
        parser.error("基线不能同时运行和回放")
    if (args.baseline_model or args.baseline_associate) and not args.baseline_tool:
        parser.error("请提供 --baseline-tool 和 --baseline-index")

    if args.baseline_only:
        if not args.baseline_tool or args.baseline_model or args.baseline_associate or args.replay:
            parser.error("--baseline-only 需使用旧版 --baseline-tool 和 --baseline-index")
        cases = [c for c in cases if c.code != "-"]
        if not cases:
            parser.error("没有可供旧版 query 测试的样例")
    baseline = [None] * len(cases)
    if args.baseline_replay:
        baseline = replay(cases, args.baseline_replay, as_baseline=True)
    elif args.baseline_model or args.baseline_associate:
        baseline = associate(cases, args.baseline_tool, args.baseline_index, args.baseline_model)
    elif args.baseline_tool:
        print("旧版 query 忽略上下文，不支持无拼音预测。")
        baseline = legacy(cases, args.baseline_tool, args.baseline_index)
    if args.baseline_only:
        current, baseline = baseline, [None] * len(cases)
    elif args.replay:
        current = replay(cases, args.replay)
    else:
        current = associate(cases, args.tool, args.index, args.model)
    rows, summary = report(cases, current, baseline, frozen=frozen, details=args.details,
                           aggregate=aggregate, baseline_only=args.baseline_only)
    if args.output:
        args.output.mkdir(parents=True, exist_ok=True)
        changes = [rows[0], *(row for row in rows[1:] if row[-1])]
        for name, table in (("ranks", rows), ("changes", changes), ("summary", summary)):
            with (args.output / (name + ".tsv")).open("w", encoding="utf-8", newline="") as dest:
                csv.writer(dest, delimiter="\t", lineterminator="\n").writerows(table)


def main():
    parser = argparse.ArgumentParser(description="离线评估拼音候选与上屏后的续写，分开统计两项任务")
    parser.add_argument("--cases", type=Path, default=CASES)
    add_engine_options(parser)
    args = parser.parse_args()
    evaluate(parser, args, load_cases(args.cases), frozen=args.cases.resolve() == CASES)


if __name__ == "__main__":
    main()
