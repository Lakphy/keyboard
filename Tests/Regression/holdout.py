"""Frozen second external blind test. See holdout.md. No example-level output."""
import argparse
from collections import Counter, defaultdict
import csv
import json
from pathlib import Path
import random

import blind
import holdout_data as data


TASK_HASH = "8cb616692a10ec40905acbc9e5bc334e63c3913fdf142d01a2d80632e9bfea0c"
REPLICATES = 2000


def prepare(fetch):
    tasks, counts = data.prepare(fetch)
    manifest = json.dumps(tasks, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    digest = data.prior.digest(manifest)
    print(f"任务清单 SHA-256 {digest}")
    if digest != TASK_HASH:
        raise SystemExit("任务、词界或顺序与冻结版本不符")
    fields = ("runs", "length", "unique", "previous", "training", "static", "replay", "unreadable")
    print("source", *fields, sep="\t")
    for source in ("kdconv", "risawoz", "cfl"):
        print(source, *(counts[source, k] for k in fields), sep="\t")
    static, replay, codes = tasks
    print(f"静态 {len(static)} 项，时序回放 {len(replay)} 项，每字简拼 {len(codes)} 项。")
    return tasks


def lookup(engine, codes):
    requests = list(dict.fromkeys(f"{c}\t{code}\n" for event, code in codes
                                  for c in ("-", event.context)))
    tool, index, model = engine
    words = list(blind.query(tool, "associate", index, model, requests))
    return dict(zip(requests, words))


def play(engine, requests):
    tool, index, model = engine
    return blind.query(tool, "replay-next", index, model, requests)


def evaluate(previous, current, static, replay, codes):
    groups = defaultdict(list)
    old = blind.static_lookup(*previous, static)
    new = blind.static_lookup(*current, static + replay)
    for event in static:
        blind.aggregate(groups, "static", event, list(event.labels), old[event.context], new[event.context])
    del old
    commits = [f"{e.session}\t{e.context}\t{e.target}\n" for e in replay]
    for (event, labels), base, updated in zip(blind.chronology(replay), play(previous, commits), play(current, commits)):
        if "new-target" in labels and "multi" in labels:
            labels.append("new-target-multi")
        blind.aggregate(groups, "personal", event, labels, base, updated)
        plain = new[event.context]
        if plain != updated:
            labels.append("changed")
        blind.aggregate(groups, "learning", event, labels, plain, updated)
    del new
    # Diagnostic cut only. Targets never participate in requests or ranking.
    base = lookup(previous, codes)
    updated = lookup(current, codes)
    alternatives = defaultdict(set)
    for event, code in codes:
        alternatives[code].add(event.target)
    for event, code in codes:
        plain = f"-\t{code}\n"
        context = f"{event.context}\t{code}\n"
        labels = list(event.labels)
        if len(alternatives[code]) > 1:
            labels.append("ambiguous")
        blind.aggregate(groups, "initial-context", event, labels, base[context], updated[context])
        blind.aggregate(groups, "initial-plain", event, labels, base[plain], updated[plain])
        blind.aggregate(groups, "old-context-effect", event, labels, base[plain], base[context])
        blind.aggregate(groups, "context-effect", event, labels, updated[plain], updated[context])
    return groups


def intervals(key, observations):
    """Paired percentile intervals in pp, sampling entire conversations/sentences."""
    units = defaultdict(Counter)
    for unit, old, new, _ in observations:
        units[unit]["n"] += 1
        for k in (1, 5, 9):
            units[unit][k] += (0 < new <= k) - (0 < old <= k)
    if len(units) < 2 or key[1] != "all":
        return len(units), [""] * 6
    strata = defaultdict(list)
    for (source, _), values in units.items():
        strata[source].append((values["n"], values[1], values[5], values[9]))
    rng = random.Random(data.key("bootstrap", *key))
    vectors = ([], [], [])
    for _ in range(REPLICATES):
        n = first = five = nine = 0
        for population in strata.values():
            for size, x, y, z in rng.choices(population, k=len(population)):
                n += size
                first += x
                five += y
                nine += z
        for dist, diff in zip(vectors, (first, five, nine)):
            dist.append(100 * diff / n)
    ci = []
    for dist in vectors:
        dist.sort()
        ci.extend(f"{dist[i]:.3f}" for i in (REPLICATES // 40 - 1, 39 * REPLICATES // 40 - 1))
    return len(units), ci


def summary(groups):
    yield ["stage", "source", "task", "history", "n", "clusters", "changed",
           "old1", "old5", "old9", "old_mrr", "new1", "new5", "new9", "new_mrr",
           "gain1", "loss1", "gain5", "loss5", "gain9", "loss9", "improved", "regressed",
           "delta1_pp", "delta5_pp", "delta9_pp", "low1_pp", "high1_pp",
           "low5_pp", "high5_pp", "low9_pp", "high9_pp"]
    for key, pairs in sorted(groups.items()):
        n = len(pairs)
        clusters, ci = intervals(key, pairs)
        _, old, new, changed = zip(*pairs)
        counts = []
        for ranks in (old, new):
            counts.extend(sum(0 < r <= k for r in ranks) for k in (1, 5, 9))
            counts.append(f"{sum(1 / r for r in ranks if r) / n:.6f}")
        changes = [(a or 10, b or 10) for a, b in zip(old, new)]
        gains = []
        for k in (1, 5, 9):
            gains.extend([sum(b <= k < a for a, b in changes), sum(a <= k < b for a, b in changes)])
        gains.extend([sum(b < a for a, b in changes), sum(b > a for a, b in changes)])
        deltas = [f"{100 * (gains[i] - gains[i + 1]) / n:.3f}" for i in (0, 2, 4)]
        yield [*key, n, clusters, sum(changed), *counts, *gains, *deltas, *ci]


def fingerprints(previous, current):
    files = []
    for label, engine in (("old", previous), ("new", current)):
        for role, path in zip(("tool", "index", "model"), engine):
            files.append((f"{label}_{role}", data.prior.file_digest(path)))
        for name in ("next.kbw", "links.kbt", "topics.kbs"):
            path = engine[2].with_name(name)
            files.append((f"{label}_{name}", data.prior.file_digest(path) if path.is_file() else "absent"))
    return files


def main():
    parser = argparse.ArgumentParser(description="第二组独立语料盲测，仅保留汇总")
    parser.add_argument("--prepare", action="store_true", help="校验并重建样本，不调用引擎")
    parser.add_argument("--fetch", action="store_true", help="下载缺少的公开评测资源")
    parser.add_argument("--tool", type=Path, default=data.prior.ROOT / ".build/release/keyboard-tool")
    parser.add_argument("--index", type=Path)
    parser.add_argument("--model", type=Path)
    parser.add_argument("--baseline-tool", type=Path)
    parser.add_argument("--baseline-index", type=Path)
    parser.add_argument("--baseline-model", type=Path)
    parser.add_argument("--output", type=Path, default=data.WORK / "report")
    args = parser.parse_args()
    previous = (args.baseline_tool, args.baseline_index, args.baseline_model)
    current = (args.tool, args.index, args.model)
    if not args.prepare and not all(previous + current):
        parser.error("请提供两套工具、索引与模型路径，或使用 --prepare")
    tasks = prepare(args.fetch)
    if args.prepare:
        return
    before = fingerprints(previous, current)
    groups = evaluate(previous, current, *tasks)
    if before != fingerprints(previous, current):
        raise SystemExit("评测期间二进制或模型发生变化")
    args.output.mkdir(parents=True, exist_ok=True)
    with (args.output / "hashes.tsv").open("w", encoding="utf-8", newline="") as stream:
        writer = csv.writer(stream, delimiter="\t", lineterminator="\n")
        writer.writerows([("tasks", TASK_HASH), *before])
    with (args.output / "summary.tsv").open("w", encoding="utf-8", newline="") as stream:
        writer = csv.writer(stream, delimiter="\t", lineterminator="\n")
        for row in summary(groups):
            writer.writerow(row)
            if row[1] in ("source", "all"):
                print(*row, sep="\t")


if __name__ == "__main__":
    main()
