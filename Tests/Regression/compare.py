"""Compare first and top-seven results against the curated dictionary samples."""
from collections import defaultdict
from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[2]
cases = [line.split("\t") for line in Path(__file__).with_name("pinyin.tsv").read_text().splitlines()]
output = subprocess.check_output(
    [root / ".build/release/keyboard-tool", "query", root / "build/pinyin.kbd",
     *(code for group, code, expected in cases)], text=True
).splitlines()
if len(cases) != len(output):
    raise SystemExit("候选数据不完整")

scores = defaultdict(lambda: [0, 0, 0])
for (group, code, expected), line in zip(cases, output):
    if not line.startswith(code + "  ["):
        raise SystemExit(f"{code} 的候选顺序不符")
    candidates = line.partition("]  ")[2].split()
    for label in [group, "total"]:
        first, seven, count = scores[label]
        scores[label] = [first + (candidates[:1] == [expected]), seven + (expected in candidates[:7]), count + 1]
    if expected not in candidates[:7]:
        print(f"{code} 未在前七项找到「{expected}」")
for label, (first, seven, count) in scores.items():
    print(f"{label:10} 首选 {first}/{count}  前七 {seven}/{count}")
if scores["total"][0] < 74 or scores["total"][1] < 80:
    raise SystemExit("首选或前七项命中数低于基线")
