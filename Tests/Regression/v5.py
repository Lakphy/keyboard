"""One paired v5 holdout run. No per-utterance inputs or outputs are logged."""
import argparse
from collections import Counter
import csv
import json
from pathlib import Path

import holdout
import v5_data as data


TASK_HASH = "e872cd8088e64d707e5196aba95ecde2c920c13433c727f738a698f6a7381d3f"


def prepare(fetch, audit_history):
    tasks, counts = data.prepare(fetch, audit_history)
    payload = json.dumps(tasks, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    digest = data.base.digest(payload)
    if digest != TASK_HASH:
        raise SystemExit(f"任务与冻结版本不符 {digest}")
    print("任务清单 SHA-256", digest)
    return tasks, counts


def fingerprints(previous, current):
    hashes = holdout.fingerprints(previous, current)
    for version, engine in (("old", previous), ("new", current)):
        for name in ("initials.kbr", "written.kbt"):
            path = engine[2].with_name(name)
            hashes.append((f"{version}_{path.name}", data.base.file_digest(path) if path.is_file() else "absent"))
    for name in ("v5.py", "v5_data.py", "holdout.py", "holdout_data.py", "blind.py", "blind_data.py"):
        hashes.append((name, data.base.file_digest(Path(__file__).with_name(name))))
    return hashes


def migrations(groups):
    """Partition paired positions into the nine cells of a rank cross-tab."""
    labels = ("first", "2to9", "miss")
    yield ["stage", "source", "task", "history", "n",
           *(f"{a}_to_{b}" for a in labels for b in labels)]

    def bucket(rank):
        return 0 if rank == 1 else 1 if rank else 2

    for key, pairs in sorted(groups.items()):
        cells = Counter((bucket(a), bucket(b)) for _, a, b, _ in pairs)
        yield [*key, len(pairs), *(cells[i, j] for i in range(3) for j in range(3))]


def coverage(counts):
    fields = ("runs", "length", "unique", "sample", "previous", "training", "static", "replay", "unreadable")
    yield ["source", *fields]
    for source in data.SPLITS:
        yield [source, *(counts[source, k] for k in fields)]


def write(path, rows):
    with path.open("x", encoding="utf-8", newline="") as stream:
        csv.writer(stream, delimiter="\t", lineterminator="\n").writerows(rows)


def main():
    parser = argparse.ArgumentParser(description="第五轮独立盲测，使用冻结的新旧两套程序和模型")
    parser.add_argument("--prepare", action="store_true", help="仅验证样本，不调用输入法")
    parser.add_argument("--fetch", action="store_true", help="下载缺少的公开评测资源")
    parser.add_argument("--audit-history", action="store_true", help="用本地历史评测源复核排重表")
    parser.add_argument("--tool", type=Path)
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
        parser.error("请提供两版程序、词典索引及模型路径，或使用 --prepare")
    tasks, counts = prepare(args.fetch, args.audit_history)
    if args.prepare:
        return
    if args.output.exists() and any(args.output.iterdir()):
        parser.error("评测目录已含文件，拒绝覆盖")
    args.output.mkdir(parents=True, exist_ok=True)
    before = fingerprints(previous, current)
    groups = holdout.evaluate(previous, current, *tasks)
    if before != fingerprints(previous, current):
        raise SystemExit("评测期间工具、脚本或模型发生变化")
    write(args.output / "hashes.tsv", [("tasks", TASK_HASH), *before])
    write(args.output / "coverage.tsv", coverage(counts))
    write(args.output / "migration.tsv", migrations(groups))
    print("已完成配对，计算分层置信区间", flush=True)
    write(args.output / "summary.tsv", holdout.summary(groups))
    print("汇总 SHA-256", data.base.file_digest(args.output / "summary.tsv"))


if __name__ == "__main__":
    main()
