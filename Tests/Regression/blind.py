"""Score frozen external continuations. See blind.md for the protocol."""
import argparse
import csv
from collections import defaultdict
import json
from pathlib import Path
import random
import subprocess

import blind_data as corpus


TASK_HASH = "421d5c5a9aaf260dc04c5ae69f534f42dcb4320b86a8be26e6ff6ea096039371"
BOOTSTRAPS = 2000


def prepare(fetch):
    corpus.verify(fetch)
    rows, counts = corpus.fragments()
    audit = corpus.cache("audit.json", corpus.OVERLAP_HASH, lambda: corpus.scan(rows))
    lengths = corpus.cache("segments.json", corpus.BOUNDARIES_HASH, lambda: corpus.boundaries(rows))
    static, replay = corpus.generate(rows, audit, lengths, counts)
    encoded = json.dumps([static, replay], ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    digest = corpus.digest(encoded)
    print("任务清单 SHA-256", digest)
    if digest != TASK_HASH:
        raise SystemExit("任务与冻结版本不符，停止评测")
    return static, replay, counts


def query(tool, command, index, model, requests):
    job = subprocess.run([tool, command, index, model], input="".join(requests),
                         stdout=subprocess.PIPE, check=True, encoding="utf-8")
    lines = job.stdout.splitlines()
    if len(lines) != len(requests):
        raise SystemExit(f"{command} 输出行数 {len(lines)} 与请求数 {len(requests)} 不符")
    for i, line in enumerate(lines, 1):
        try:
            words = json.loads(line)
        except json.JSONDecodeError:
            raise SystemExit(f"{command} 第 {i} 行无法解析") from None
        if not isinstance(words, list) or not all(isinstance(w, str) and w for w in words):
            raise SystemExit(f"{command} 第 {i} 行格式不符")
        yield words[:9]


def static_lookup(tool, index, model, events):
    contexts = list(dict.fromkeys(e.context for e in events))
    requests = [c + "\t-\n" for c in contexts]
    words = list(query(tool, "associate", index, model, requests))
    return dict(zip(contexts, words))


def rank(target, words):
    return words.index(target) + 1 if target in words else 0


def chronology(events):
    """Classify each observation using only earlier commits in its session."""
    finished = set()
    session = None
    for e in events:
        if e.session != session:
            if e.session in finished:
                raise SystemExit("同一场次未连续排列")
            session = e.session
            finished.add(session)
            targets, pairs, quads = set(), set(), set()
            previous = 0
        pair = (e.context[-2:], e.target)
        quad = (e.context[-4:], e.target)
        labels = ["all", "first20" if previous < 20 else "later"]
        if len(e.target) >= 2:
            labels.append("multi")
        if e.target not in targets:
            labels.append("new-target")
        elif pair not in pairs:
            labels.append("seen-other")
        else:
            labels.append("seen-pair2")
            if quad in quads:
                labels.append("seen-pair4")
        yield e, labels
        previous += 1
        targets.add(e.target)
        pairs.add(pair)
        quads.add(quad)


def paired_interval(key, pairs):
    """Paired percentile bootstrap of Top1/Top9 differences in percentage points."""
    totals = defaultdict(lambda: [0, 0, 0])
    for unit, old, new, _ in pairs:
        t = totals[unit]
        t[0] += 1
        t[1] += (new == 1) - (old == 1)
        t[2] += (new > 0) - (old > 0)
    if len(totals) < 2:
        return len(totals), [""] * 4
    strata = defaultdict(list)
    for (source, _), item in totals.items():
        strata[source].append(item)
    rng = random.Random(corpus.order("bootstrap", *key))
    first, nine = [], []
    for _ in range(BOOTSTRAPS):
        n = a = b = 0
        for population in strata.values():
            for count, diff1, diff9 in rng.choices(population, k=len(population)):
                n += count
                a += diff1
                b += diff9
        first.append(100 * a / n)
        nine.append(100 * b / n)
    ci = []
    for values in (first, nine):
        values.sort()
        ci.extend(f"{values[i]:.3f}" for i in (BOOTSTRAPS // 40 - 1, 39 * BOOTSTRAPS // 40 - 1))
    return len(totals), ci


def aggregate(groups, stage, event, labels, old, new):
    before, after = rank(event.target, old), rank(event.target, new)
    changed = old != new
    for label in labels + (["changed"] if changed and stage == "personal" else []):
        for source in ("all", event.source):
            for subset in (("all", "unseen4") if event.unseen else ("all",)):
                key = stage, source, label, subset
                groups[key].append(((event.source, event.unit), before, after, changed))


def summary(groups):
    keys = ["stage", "source", "task", "history", "n", "clusters", "changed",
            "old1", "old5", "old9", "old_mrr", "new1", "new5", "new9", "new_mrr",
            "gain1", "loss1", "gain9", "loss9", "improved", "regressed",
            "delta1_pp", "delta9_pp", "low1_pp", "high1_pp", "low9_pp", "high9_pp"]
    yield keys
    for key in sorted(groups):
        pairs = groups[key]
        n = len(pairs)
        clusters, ci = paired_interval(key, pairs)
        _, old, new, changed = zip(*pairs)
        counts = []
        for ranks in (old, new):
            counts.extend(sum(0 < r <= k for r in ranks) for k in (1, 5, 9))
            counts.append(f"{sum(1/r for r in ranks if r)/n:.6f}")
        moved = [((a or 10), (b or 10)) for a, b in zip(old, new)]
        gains = []
        for k in (1, 9):
            gains.extend([sum(b <= k < a for a, b in moved), sum(a <= k < b for a, b in moved)])
        gains.extend([sum(b < a for a, b in moved), sum(b > a for a, b in moved)])
        deltas = [f"{100*(gains[i]-gains[i+1])/n:.3f}" for i in (0, 2)]
        yield [*key, n, clusters, sum(changed), *counts, *gains, *deltas, *ci]


def evaluate(args, static, replay):
    old = static_lookup(args.baseline_tool, args.baseline_index, args.baseline_model, static)
    current = static_lookup(args.tool, args.index, args.model, static + replay)
    groups = defaultdict(list)
    for e in static:
        aggregate(groups, "static", e, list(e.labels), old[e.context], current[e.context])
    requests = [f"{e.session}\t{e.context}\t{e.target}\n" for e in replay]
    predicted = query(args.tool, "replay-next", args.index, args.model, requests)
    for (e, labels), words in zip(chronology(replay), predicted):
        aggregate(groups, "personal", e, labels, current[e.context], words)
    return groups


def main():
    parser = argparse.ArgumentParser(description="独立外部语料静态与同人时序评测，只输出汇总")
    parser.add_argument("--prepare", action="store_true", help="仅核验样本，绝不调用输入法")
    parser.add_argument("--fetch", action="store_true", help="下载缺少的固定公开资源")
    parser.add_argument("--tool", type=Path, default=corpus.ROOT / ".build/release/keyboard-tool")
    parser.add_argument("--index", type=Path)
    parser.add_argument("--model", type=Path)
    parser.add_argument("--baseline-tool", type=Path)
    parser.add_argument("--baseline-index", type=Path)
    parser.add_argument("--baseline-model", type=Path)
    parser.add_argument("--output", type=Path, default=corpus.WORK / "report")
    args = parser.parse_args()
    if not args.prepare and not all([args.index, args.model, args.baseline_tool,
                                     args.baseline_index, args.baseline_model]):
        parser.error("请提供两套引擎及其索引和模型，或使用 --prepare")
    static, replay, counts = prepare(args.fetch)
    fields = ("total", "length", "unique", "excluded", "static", "personal")
    print("source", *fields, sep="\t")
    for source in ("spoken", "crosswoz", "gsd"):
        print(source, *(counts[source, field] for field in fields), sep="\t")
    print(f"静态 {len(static)} 条，时序 {len(replay)} 条，独立场次 {len({e.session for e in replay})} 个。")
    if args.prepare:
        return
    args.output.mkdir(parents=True, exist_ok=True)
    groups = evaluate(args, static, replay)
    with (args.output / "summary.tsv").open("w", encoding="utf-8", newline="") as out:
        writer = csv.writer(out, delimiter="\t", lineterminator="\n")
        for row in summary(groups):
            writer.writerow(row)
            if row[1] in ("source", "all"):
                print(*row, sep="\t")


if __name__ == "__main__":
    main()
