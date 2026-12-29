"""Score fixed, separate field cases using the ten candidates printed by keyboard-tool.

    python3 Tests/Regression/field.py --output build/field-new
    python3 Tests/Regression/field.py --replay build/field-new/query.txt

Each target is an exact text match. A missing target contributes zero to MRR.
The CLI exposes at most ten candidates, so report MRR@10 rather than unbounded MRR.
"""
import argparse
from collections import defaultdict
from pathlib import Path
import subprocess


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]


def load_cases(path):
    cases = []
    for n, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        fields = line.split("\t")
        if len(fields) != 3 or not all(fields):
            raise SystemExit(f"{path}:{n} 需要分组、输入码和目标词条三列")
        cases.append(fields)
    return cases


def ranks(cases, output):
    lines = output.splitlines()
    if len(lines) != len(cases):
        raise SystemExit(f"预期 {len(cases)} 组候选，收到 {len(lines)} 组")
    for (group, code, expected), line in zip(cases, lines):
        head, marker, data = line.partition("]  ")
        if not marker or not head.startswith(code + "  ["):
            raise SystemExit(f"{code} 的候选格式或顺序不符")
        candidates = data.split()[:10]
        rank = candidates.index(expected) + 1 if expected in candidates else 0
        yield group, code, expected, rank, candidates


def summary(groups):
    rows = ["group\tn\ttop1\ttop5\ttop7\tmrr@5\tmrr@7\tmrr@10"]
    for group, values in groups.items():
        n = len(values)
        hits = [sum(0 < rank <= k for rank in values) for k in (1, 5, 7)]
        mrr = [sum(1 / rank for rank in values if 0 < rank <= k) / n for k in (5, 7, 10)]
        rows.append("\t".join([group, str(n), *map(str, hits), *(f"{v:.6f}" for v in mrr)]))
        rates = "  ".join(f"{label} {h}/{n} ({h/n:.1%})" for label, h in zip(("首选", "前五", "前七"), hits))
        print(f"{group:9}  {rates}  MRR@5 {mrr[0]:.4f}  MRR@7 {mrr[1]:.4f}  MRR@10 {mrr[2]:.4f}")
    return "\n".join(rows) + "\n"


def main():
    parser = argparse.ArgumentParser(description="统计独立拼音样例的候选排名。")
    parser.add_argument("--cases", choices=["field", "holdout"], default="field")
    parser.add_argument("--tool", type=Path, default=ROOT / ".build/release/keyboard-tool")
    parser.add_argument("--index", type=Path, default=ROOT / "build/pinyin.kbd")
    parser.add_argument("--replay", type=Path, help="只分析已有的 query.txt，不运行引擎")
    parser.add_argument("--output", type=Path, help="保存原始输出、逐条排名和汇总的目录")
    parser.add_argument("--details", action="store_true", help="列出未命中首选的样例")
    args = parser.parse_args()

    case_file = HERE / (args.cases + ".tsv")
    if args.replay and args.replay.with_name("field.tsv").exists():
        case_file = args.replay.with_name("field.tsv")
    cases = load_cases(case_file)
    original = load_cases(HERE / "pinyin.tsv")
    for column in (1, 2):
        values = {row[column] for row in cases}
        if not values or len(values) != len(cases) or values.intersection(row[column] for row in original):
            raise SystemExit("独立样例不能为空，也不能有重复的输入码或目标词条")

    if args.replay:
        output = args.replay.read_text(encoding="utf-8")
    else:
        output = subprocess.check_output(
            [args.tool, "query", args.index, *(code for _, code, _ in cases)], encoding="utf-8"
        )

    groups = defaultdict(list)
    details = ["group\tcode\ttarget\trank@10\tcandidates"]
    for group, code, expected, rank, candidates in ranks(cases, output):
        groups[group].append(rank)
        details.append("\t".join([group, code, expected, str(rank), " ".join(candidates)]))
        if args.details and rank != 1:
            print(f"{code} → {expected}（{rank or '前十未命中'}）  {' '.join(candidates)}")
    groups["total"] = [rank for group in groups.values() for rank in group]
    table = summary(groups)

    if args.output:
        args.output.mkdir(parents=True, exist_ok=True)
        if (args.output / "field.tsv").resolve() != case_file.resolve():
            (args.output / "field.tsv").write_bytes(case_file.read_bytes())
        (args.output / "query.txt").write_text(output, encoding="utf-8")
        (args.output / "ranks.tsv").write_text("\n".join(details) + "\n", encoding="utf-8")
        (args.output / "summary.tsv").write_text(table, encoding="utf-8")


if __name__ == "__main__":
    main()
