"""Compare TextEdit space commits without accessing the running applications.

    python3 -B Tests/Regression/native-scenes.py apple.tsv keyboard.tsv
    python3 -B Tests/Regression/native-scenes.py --extra apple-extra.tsv keyboard-extra.tsv

Rows are source, one-based scene index, JSON prefix, JSON result, panel (0/1)
and commit latency in milliseconds, separated by literal tabs. Each source and
scene must occur exactly once across all logs. Use --partial to inspect a run
in progress. No candidate ranks beyond the first are observable in these logs.
"""
import argparse
import csv
import hashlib
import json
import math
from pathlib import Path
from typing import NamedTuple, Optional


SCENES = Path(__file__).with_suffix(".tsv")
DIGEST = "a100f5b8aa5be708c64e0b4e7b7357784466e065084fce342f30cd5ea005052b"
EXTRA_SCENES = SCENES.with_name("native-extra.tsv")
EXTRA_DIGEST = "3e76297fc30dd767909bda23c8c967ad71b4728df3e51eacac7c7eff724fdfd2"
HEADER = "source\tindex\tprefix\tresult\tpanel\tlatency_ms"
SOURCES = ("apple", "keyboard")


class Scene(NamedTuple):
    group: str
    before: str
    code: str
    targets: tuple


class Commit(NamedTuple):
    prefix: str
    result: str
    panel: bool
    latency: Optional[float]
    edits: Optional[int]


def scenes(extra=False):
    raw = (EXTRA_SCENES if extra else SCENES).read_bytes()
    if hashlib.sha256(raw).hexdigest() != (EXTRA_DIGEST if extra else DIGEST):
        raise SystemExit("场景清单与冻结版本不符，无法按序号对照日志")
    items = {}
    for index, line in enumerate(raw.decode("utf-8").splitlines(), 1):
        group, before, code, targets = line.split("\t")
        items[index] = Scene(group, before, code, tuple(targets.split("|")))
    return items


def distance(text, target):
    """Levenshtein distance with unit insertion, deletion and substitution."""
    previous = list(range(len(target) + 1))
    for i, ch in enumerate(text, 1):
        row = [i]
        for j, expected in enumerate(target, 1):
            row.append(min(row[-1] + 1, previous[j] + 1, previous[j - 1] + (ch != expected)))
        previous = row
    return previous[-1]


def parse_commit(scene, prefix_json, result_json, panel, latency):
    prefix, result = json.loads(prefix_json), json.loads(result_json)
    if not isinstance(prefix, str) or not isinstance(result, str):
        raise ValueError("prefix 和 result 必须为 JSON 字符串")
    if scene.before == "-" and prefix:
        raise ValueError("普通拼音不应携带前文")
    if panel not in ("0", "1"):
        raise ValueError("panel 必须为 0 或 1")
    elapsed = None if latency == "-" else float(latency)
    if elapsed is not None and (not math.isfinite(elapsed) or elapsed < 0):
        raise ValueError("无效的提交耗时")
    if scene.code == "-" and elapsed is not None:
        raise ValueError("续写不应记录提交耗时")
    if scene.before == "-" and elapsed is None:
        raise ValueError("普通拼音缺少提交耗时")
    # A missing panel is meaningful for prediction. For typed input the actual
    # committed text is always scored, even if a panel was never observed.
    edits = None
    if scene.code != "-" or panel == "1":
        edits = min(distance(result, target) for target in scene.targets)
    return Commit(prefix, result, panel == "1", elapsed, edits)


def read_logs(paths, items, partial):
    logs = {source: {} for source in SOURCES}
    for path in paths:
        lines = path.read_text(encoding="utf-8-sig").splitlines()
        if not lines or lines[0] != HEADER:
            raise SystemExit(f"{path} 的表头不符，应为 {HEADER}")
        for n, line in enumerate(lines[1:], 2):
            try:
                source, raw_index, *fields = line.split("\t")
                index = int(raw_index)
                if source not in logs or index not in items or len(fields) != 4:
                    raise ValueError("来源、场景编号或字段数不符")
                if index in logs[source]:
                    raise ValueError(f"{source} 第 {index} 项重复")
                logs[source][index] = parse_commit(items[index], *fields)
            except ValueError as error:
                raise SystemExit(f"{path}:{n} {error}") from error
    for source, results in logs.items():
        missing = sorted(items.keys() - results.keys())
        if missing and not partial:
            raise SystemExit(f"{source} 缺少场景 {missing}，仅查看部分结果可加 --partial")
    return logs


def percentile(ordered, percent):
    if not ordered:
        return "-"
    rank = math.ceil(len(ordered) * percent / 100)
    return f"{ordered[rank - 1]:.3f}"


def report(items, logs, extra=False):
    groups = {name: [i for i, s in items.items() if s.group == name]
              for name in ("chat", "daily", "sentence", "short", "context", "predict")}
    groups["regular"] = [i for i, s in items.items() if s.before == "-"]
    groups["typed"] = [i for i, s in items.items() if s.code != "-"]
    summary = [["group", "source", "n", "panel", "scored", "top1", "edits", "mean_edits",
                "latency_n", "p50_ms", "p95_ms"]]
    print(f"场景清单 SHA-256 {EXTRA_DIGEST if extra else DIGEST}")
    print("regular 为普通拼音，typed 另含分段输入。按整串上屏文字计分，耗时采用最近秩分位数。")
    for group, indices in groups.items():
        for source, results in logs.items():
            rows = [results[i] for i in indices if i in results]
            if not rows:
                continue
            n, panels = len(rows), sum(r.panel for r in rows)
            scored = [r for r in rows if r.edits is not None]
            hits = sum(r.edits == 0 for r in scored)
            times = sorted(r.latency for r in rows if r.latency is not None)
            p50, p95 = percentile(times, 50), percentile(times, 95)
            edits, mean = "-", "-"
            score = f"{hits}/{len(scored)} ({hits / len(scored):.1%})" if scored else "无可评分样本"
            if group == "predict":
                stats = f"可用面板 {panels}/{n}  有面板时首选命中 {score}"
            else:
                edits = sum(r.edits for r in scored)
                mean = f"{edits / n:.3f}"
                stats = f"整句首选 {score}  编辑距离总计 {edits}  均值 {mean}"
                if times:
                    stats += f"  P50/P95 {p50}/{p95} ms (n={len(times)})"
            print(f"{group:9} {source:8}  {stats}")
            summary.append([group, source, n, panels, len(scored), hits if scored else "-",
                            edits, mean, len(times), p50, p95])
    shared = [i for i in groups["typed"] if all(i in logs[s] for s in SOURCES)]
    if shared:
        outcomes = [(logs["apple"][i].edits == 0, logs["keyboard"][i].edits == 0) for i in shared]
        print(f"配对拼音 {len(shared)} 条  均正确 {outcomes.count((True, True))}  "
              f"仅 apple 正确 {outcomes.count((True, False))}  "
              f"仅 keyboard 正确 {outcomes.count((False, True))}  均未命中 {outcomes.count((False, False))}")
    return summary


def main():
    parser = argparse.ArgumentParser(description="离线比较 TextEdit 中两种输入法的空格提交结果")
    parser.add_argument("logs", nargs="+", type=Path, help="一个或多个分开记录的 TSV 日志")
    parser.add_argument("--extra", action="store_true", help="使用第二组独立场景，仅传入这组场景的日志")
    parser.add_argument("--partial", action="store_true", help="允许缺测，仅计算已记录项")
    parser.add_argument("--output", type=Path, help="保存 summary.tsv 和 commits.tsv 的目录")
    parser.add_argument("--details", action="store_true", help="显示未命中和无续写面板的场景")
    args = parser.parse_args()
    items = scenes(args.extra)
    logs = read_logs(args.logs, items, args.partial)
    summary = report(items, logs, args.extra)
    rows = [["index", "group", "source", "expected", "prefix", "result", "panel", "latency_ms", "top1", "edits"]]
    for i, scene in items.items():
        for source in SOURCES:
            if i not in logs[source]:
                continue
            r = logs[source][i]
            expected = "|".join(scene.targets)
            hit = int(r.edits == 0) if r.edits is not None else None
            edits = r.edits if scene.code != "-" else None
            rows.append([i, scene.group, source, expected, r.prefix, r.result, int(r.panel), r.latency, hit, edits])
            if args.details and r.edits != 0:
                reason = f"距离 {edits}" if edits is not None else ("首选未命中" if r.panel else "无续写面板")
                print(f"#{i} {source} {reason}  实际 {r.result!r}  目标 {expected}")
    if args.output:
        args.output.mkdir(parents=True, exist_ok=True)
        for name, table in (("summary", summary), ("commits", rows)):
            with (args.output / (name + ".tsv")).open("w", encoding="utf-8", newline="") as dest:
                csv.writer(dest, delimiter="\t", lineterminator="\n").writerows(table)


if __name__ == "__main__":
    main()
