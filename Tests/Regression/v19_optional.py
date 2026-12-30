"""Appendix only. Export every unseen multiword tail for a local optional reranker.

Re-query the frozen engine on contexts alone. Never pass the label to the
engine, trim the population based on eligibility, or run a teacher here.
Outputs are for local research only and must not be distributed.
"""
from collections import defaultdict
import csv
from pathlib import Path

import blind
import v19_holdout as protocol

ROOT = protocol.ROOT
FROZEN = ROOT / "build/v19/frozen"
OUT = ROOT / "build/v19/qwen"
DOCS = ROOT / "Docs/Benchmarks"
HASHES = "ffcf70e438109c134df9eaf4bf17df753be671fadff749259ea7743f20b87427"
SUMMARY = "2aff69d1a142781798702da30f84326a62582912a615c3a0ff72750ee8b91976"
digest = protocol.data.base.file_digest


def verified(name, expected):
    path = DOCS / f"engine-v19-blind-{name}.tsv"
    if digest(path) != expected:
        raise SystemExit(f"原始报告校验失败 {name}")
    return path.read_text().splitlines()


def resources():
    hashes = dict(csv.reader(verified("hashes", HASHES), delimiter="\t"))
    if hashes["v19_holdout.py"] != digest(Path(protocol.__file__)) or hashes["tasks"] != protocol.TASK_HASH:
        raise SystemExit("静态任务校验失败")
    paths = [FROZEN / name for name in ("keyboard-tool", "pinyin.kbd", "contexts.kbl")]
    actual = {key: digest(path) for key, path in zip(("tool", "index", "model"), paths, strict=True)}
    for asset in [*FROZEN.glob("*.kb?"), *FROZEN.glob("*.mlmodelc")]:
        if asset not in paths:
            actual[asset.name] = protocol.v10.tree_digest(asset) if asset.is_dir() else digest(asset)
    expected = {k[4:]: v for k, v in hashes.items() if k.startswith("new_")}
    if actual != expected:
        raise SystemExit("需要原始静态盲测中的 v19 工具与完整模型")
    return paths


def main():
    paths = resources()
    (static, _), _ = protocol.prepare(False)
    events = [e for e in static if e.unseen and "tail-multi" in e.labels]
    if len(events) != 1666:
        raise SystemExit("陌生多字末词样本量不符")
    lookup = blind.static_lookup(*paths, events)
    resources()
    ids, groups, rows = {}, [], []
    scores = defaultdict(list)
    for e in events:
        words = lookup[e.context]
        if any(len(w.split()) != 1 or w != w.strip() for w in words):
            raise SystemExit("候选含空白，无法安全序列化")
        cluster = ids.setdefault((e.source, e.unit), len(ids))
        for domain in ("all", e.source):
            scores[domain].append((cluster, blind.rank(e.target, words)))
        groups.append(f"{e.source}\t{cluster}\n")
        rows.append(f"{e.context}\t{e.target}\t{' '.join(words)}\n")

    expected = {r["source"]: tuple(int(r[k]) for k in ("n", "clusters", "new1", "new5", "new9"))
                for r in csv.DictReader(verified("summary", SUMMARY), delimiter="\t")
                if (r["stage"], r["task"], r["history"]) == ("static", "tail-multi", "unseen4")}
    actual = {}
    for domain, observations in scores.items():
        counts = [sum(0 < rank <= k for _, rank in observations) for k in (1, 5, 9)]
        actual[domain] = len(observations), len({i for i, _ in observations}), *counts
        print(domain, *actual[domain])
    if expected != actual:
        raise SystemExit("同序提取的 v19 命中统计与盲测原表不符")
    OUT.mkdir(parents=True, exist_ok=True)
    for name, content in (("groups.tsv", groups), ("novel.tsv", rows)):
        path = OUT / name
        raw = "".join(content).encode()
        if path.exists():
            if path.read_bytes() != raw:
                raise SystemExit(f"拒绝覆盖不同的 {name}")
        else:
            with path.open("xb") as f:
                f.write(raw)
            path.chmod(0o600)
        print(name, digest(path))


if __name__ == "__main__":
    main()
