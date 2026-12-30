"""Blind paired evaluation on previously unused OCNLI and DuConv material.

    python3 -B Tests/Regression/v8_holdout.py --prepare --fetch
    python3 -B Tests/Regression/v8_holdout.py --baseline-dir build/v8/base

For local noncommercial evaluation only. Do not redistribute source data,
include it in the product or use it for model selection. OCNLI (Hu et al.,
2020, https://aclanthology.org/2020.findings-emnlp.314/) is CC BY-NC 2.0
per https://github.com/CLUEbenchmark/OCNLI. DuConv (Wu et al., 2019,
https://aclanthology.org/P19-1369/) supplies task-directed dialogues.
No text or per-example results leave the ignored build directory.

The first preparation requires the verified training and v3/v4/v5/v7 caches
used for v7_extra.py. --fetch only downloads the two new sources. The local
OCNLI file is named train.50k by the NLI authors. Only original sentence1
premises are used here as evaluation inputs, never their hypotheses, NLI
labels or annotations. DuConv uses the dev dialogues without knowledge or
goals. Sample before overlap filtering with no replenishment. A cluster is
one premise ID or a full dialogue. Phone and TV data lack recording IDs,
so these intervals cannot account for dependence across premise IDs.

Use v7 word boundaries, static next-word and spelling tasks, filtering both
full runs and actual 6–8 Hanzi sentence targets against historical materials
and training streams. A secondary stress test omits one deterministic letter
from the target word's Pinyin while retaining the preceding context. A matched
control types the same word correctly. No lexicon-based sampling or length
filter excludes short or ambiguous typos.
"""
import argparse
from collections import Counter, defaultdict
import json
from pathlib import Path
import re
import sys
from tempfile import TemporaryDirectory
from zipfile import ZipFile

import holdout
import v5
import v5_data as data
import v7_extra as prior


ROOT = data.base.ROOT
WORK = ROOT / "build/v8/eval"
SOURCES = {
    "ocnli.json": ("https://raw.githubusercontent.com/CLUEbenchmark/OCNLI/"
                   "b53efdee17257a5c33993cf6fcf8ffff0497ea0e/data/ocnli/train.50k.json",
                   "cb47a6c00105bfb49bbb791dd537b284d3138f9f1ad5cd1e187afc470ff004e0"),
    "DuConv.zip": ("https://bj.bcebos.com/paddlenlp/datasets/DuConv.zip",
                   "f4f60d9363668e52eb3fd9db3d5c991d7be48f73ca7f15526629212427ae2b01"),
}
SPLITS = ("phone", "tv", "lit", "news", "gov", "duconv")
PER_SOURCE = 2000
ROW_HASH = "5a702ff7961e0475803c08376b270370b9cf22a63cc28e9d50a89be6f2f872f1"
WINDOW_HASH = "d03a74ee62a907596b9835785f4ca72aa54345565728233f20d77a44a9ddad10"
AUDIT_HASH = "1dbeac97cd8998254fbe1ec40c73bc6cab8f8b5fece465448161ea54de3e2a0d"
TASK_HASH = "b1b20078c4cdfeb7d69b6b3b403f6b2c2e09f87cad6bdbec676a6029aaf294c8"


def utterances():
    with (WORK / "ocnli.json").open(encoding="utf-8") as lines:
        for line in lines:
            row = json.loads(line)
            if row.get("genre") in SPLITS[:-1]:
                yield row["genre"], row["prem_id"], row["sentence1"]
    with ZipFile(WORK / "DuConv.zip") as archive, archive.open("DuConv/dev.txt") as lines:
        for unit, line in enumerate(lines):
            for turn in json.loads(line)["conversation"]:
                yield "duconv", str(unit), turn.replace(" ", "")


def sample(fetch):
    for name, (url, expected) in SOURCES.items():
        path = WORK / name
        data.download(url, path, fetch)
        if data.base.file_digest(path) != expected:
            raise SystemExit(f"{name} 输入校验失败")
    counts, seen, buckets = Counter(), set(), defaultdict(list)
    for source, unit, line in utterances():
        for text in data.base.HAN.findall(line):
            if 6 <= len(text) <= 64 and text not in seen:
                seen.add(text)
                buckets[source].append((source, unit, text))
                counts[source, "unique"] += 1
    rows = []
    for source in SPLITS:
        ranked = sorted(buckets[source], key=lambda row: data.key("v8", source, row[-1]))
        rows.extend(ranked[:PER_SOURCE])
        counts[source, "sample"] = min(len(ranked), PER_SOURCE)
    return rows, counts


def historical():
    # prior.audit already covers v3/v4, earlier TSVs, and LCCC valid/test.
    # Include all available v5 and v7 documents, even unsampled fragments.
    chats = data.verify(False) + prior.extra_chats(False)
    for _, _, _, line in data.utterances(chats):
        yield from data.base.HAN.findall(line)


def cached(name, expected, builder):
    path = WORK / (name + ".json")
    if path.exists() and data.base.file_digest(path) == expected:
        return json.loads(path.read_bytes())
    raw = json.dumps(builder(), separators=(",", ":")).encode()
    if data.base.digest(raw) != expected:
        raise SystemExit(f"{name} 与冻结缓存不符")
    path.write_bytes(raw)
    return json.loads(raw)


def typos(queries):
    from pypinyin import lazy_pinyin

    for stage, event, left, _ in queries:
        if stage != "initial-context":
            continue
        spelling = "".join(lazy_pinyin(event.target))
        if len(spelling) < 2 or not re.fullmatch("[a-z]+", spelling):
            raise SystemExit("漏键任务含无效读音")
        position = int(data.key("v8-omit", left, event.target), 16) % len(spelling)
        code = spelling[:position] + spelling[position + 1:]
        yield "typo", event._replace(labels=("clean",)), left, spelling
        yield "typo", event._replace(labels=("missing",)), left, code


def prepare(fetch):
    WORK.mkdir(parents=True, exist_ok=True)
    rows, counts = sample(fetch)
    manifest = json.dumps(rows, separators=(",", ":")).encode()
    if data.base.digest(manifest) != ROW_HASH:
        raise SystemExit("原始抽样与锁定版本不符")
    # The verified word boundary cache avoids unpacking a large segmenter
    # model on subsequent runs. The wheel itself is always verified.
    boundaries = WORK / "windows.json"
    reuse = boundaries.is_file() and data.base.file_digest(boundaries) == WINDOW_HASH
    with TemporaryDirectory(dir=WORK) as tmp:
        for name in ("thulac.whl", "pypinyin.whl"):
            wheel = data.WORK / name
            if data.base.file_digest(wheel) != data.SOURCES[name][1]:
                raise SystemExit(f"{name} 校验失败")
            if reuse and name == "thulac.whl":
                continue
            with ZipFile(wheel) as archive:
                for member in archive.namelist():
                    if member.startswith(name.split(".")[0] + "/"):
                        archive.extract(member, tmp)
        sys.path.insert(0, tmp)
        try:
            spans = cached("windows", WINDOW_HASH, lambda: prior.windows(rows))
            marks = cached("audit", AUDIT_HASH, lambda: prior.audit(rows, spans, historical()))
            static, queries = prior.cases(rows, spans, marks, counts)
            tasks = static, queries + list(typos(queries))
        finally:
            sys.path.pop(0)
    digest = data.base.digest(json.dumps(tasks, ensure_ascii=False, separators=(",", ":")).encode())
    print("任务清单 SHA-256", digest, flush=True)
    if digest != TASK_HASH:
        raise SystemExit("任务或注音与锁定版本不符")
    for row in coverage(counts):
        print(*row, sep="\t")
    return tasks, counts


def coverage(counts):
    fields = ("unique", "sample", "history", "train", "tail", "windows", "window_history",
              "window_train", "repeat", "unreadable", "intents")
    yield ("source", *fields)
    for source in SPLITS:
        yield (source, *(counts[source, key] for key in fields))


def fingerprints(previous, current):
    hashes = prior.fingerprints(previous, current)
    hashes.append(("v8_holdout.py", data.base.file_digest(Path(__file__))))
    for name in SOURCES:
        hashes.append((name, data.base.file_digest(WORK / name)))
    for name in ("thulac.whl", "pypinyin.whl"):
        hashes.append((name, data.base.file_digest(data.WORK / name)))
    return hashes


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--prepare", action="store_true", help="只校验样本，不读取引擎")
    mode.add_argument("--baseline-dir", type=Path, help="旧版程序、词典和配套模型目录")
    parser.add_argument("--fetch", action="store_true", help="仅下载缺失的两份外部留出语料")
    parser.add_argument("--tool", type=Path, default=ROOT / ".build/release/keyboard-tool")
    parser.add_argument("--index", type=Path, default=ROOT / "build/pinyin.kbd")
    parser.add_argument("--model", type=Path, help="默认使用索引同目录的 contexts.kbl")
    parser.add_argument("--output", type=Path, default=WORK / "report")
    args = parser.parse_args()
    tasks, counts = prepare(args.fetch)
    if args.prepare:
        return
    if args.output.exists() and any(args.output.iterdir()):
        parser.error("评测目录已含文件，拒绝覆盖")
    old = args.baseline_dir
    previous = old / "keyboard-tool", old / "pinyin.kbd", old / "contexts.kbl"
    current = args.tool, args.index, args.model or args.index.with_name("contexts.kbl")
    before = fingerprints(previous, current)
    groups = prior.compare(previous, current, *tasks)
    if before != fingerprints(previous, current):
        raise SystemExit("评测期间程序、脚本或模型发生变化")
    args.output.mkdir(parents=True, exist_ok=True)
    hashes = [("tasks", TASK_HASH), ("rows", ROW_HASH), ("windows", WINDOW_HASH), ("audit", AUDIT_HASH)]
    v5.write(args.output / "hashes.tsv", hashes + before)
    v5.write(args.output / "coverage.tsv", coverage(counts))
    rows = ([cell if cell != "" else "NA" for cell in row] for row in holdout.summary(groups))
    v5.write(args.output / "summary.tsv", rows)
    print("汇总 SHA-256", data.base.file_digest(args.output / "summary.tsv"))


if __name__ == "__main__":
    main()
