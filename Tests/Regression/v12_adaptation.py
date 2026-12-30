"""Chronological public conversation replay. Use only before-update predictions.

See Docs/Benchmarks/engine-v12-blind-plan.md. The source is a disjoint
partition from the static test, never fitted on by the keyboard project.
No test text, individual predictions or synthetic profiles leave the process.
"""
import argparse
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
from contextlib import redirect_stdout
from itertools import chain
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
from zipfile import ZipFile

import blind
import holdout
import v5
import v5_data as data
import v8_holdout as v8
import v12_holdout as main_test

WORK = main_test.WORK / "chronology"
PARTITION = "DuConv/train.txt"
DIALOGUES = 500
RAW_HASH = "5040162fbb2b618eba7caa72e2b39c521bf730f1d311e76446779e8870dea539"
ROW_HASH = "d4da4bbe2e8c86e680431eb8ea87e9b029781b5e68935b9869898b0a1955b3e0"
WINDOW_HASH = "8bbc04e0aed5edbf58061b0c994b3099073f600b94a09a71d9b1cace4db9f190"
AUDIT_HASH = "7cfe982f93a25e555d9cd640e077c1139da6804543751c9d6662241bd0ec1594"
TASK_HASH = "1823a63473680e177366ec27579725dff5d1840de8050e723535370a5cc92382"


def sample():
    archive = v8.WORK / "DuConv.zip"
    if data.base.file_digest(archive) != v8.SOURCES[archive.name][1]:
        raise SystemExit("DuConv 归档校验失败")
    with ZipFile(archive) as z:
        raw = z.read(PARTITION)
        if data.base.digest(raw) != RAW_HASH:
            raise SystemExit("DuConv 分区校验失败")
    ranked = sorted((data.key("v12-chronology", i), i) for i in range(len(raw.splitlines())))
    records = raw.splitlines()
    rows = []
    for _, unit in ranked[:DIALOGUES]:
        messages = json.loads(records[unit])["conversation"]
        # Keep roles separate. Do not combine preferences across speakers
        # or inject text from the other side into the personal memory.
        for role in (0, 1):
            for turn in messages[role::2]:
                for text in data.base.HAN.findall(turn.replace(" ", "")):
                    if 5 <= len(text) <= 64:
                        rows.append((str(unit), f"{unit}-{role}", text))
    return rows


def windows(rows):
    wheel = data.WORK / "thulac.whl"
    if data.base.file_digest(wheel) != data.SOURCES[wheel.name][1]:
        raise SystemExit("THULAC 校验失败")
    with TemporaryDirectory(dir=WORK) as tmp:
        with ZipFile(wheel) as z:
            for entry in z.namelist():
                if entry.startswith("thulac/"):
                    z.extract(entry, tmp)
        sys.path.insert(0, tmp)
        try:
            with redirect_stdout(None):
                import thulac
                tokenizer = thulac.thulac(seg_only=True)
            lengths = []
            for _, _, text in rows:
                words = [word for word, _ in tokenizer.cut(text)]
                if "".join(words) != text or not all(words):
                    raise SystemExit("THULAC 词界不匹配")
                lengths.append(list(map(len, words)))
        finally:
            sys.path.pop(0)
    return lengths


def history():
    yield from main_test.historical()
    for _, _, text in main_test.utterances():
        yield from data.base.HAN.findall(text)


def audit(rows):
    before = data.scan(rows, chain(data.historical_texts(), history()))
    train = data.scan(rows, data.training_texts())
    return [[h[0], *t] for h, t in zip(before, train, strict=True)]


def events(rows, lengths, marks):
    profile, seen = None, {}
    result, counts = [], Counter()
    for (unit, session, text), cuts, (prior, trained, bits) in zip(rows, lengths, marks, strict=True):
        if prior or trained:
            counts["history" if prior else "training"] += 1
            continue
        if seen.setdefault(text, session) != session:
            counts["duplicate"] += 1
            continue
        if profile != session:
            profile = session
            words, pairs = Counter(), Counter()
        counts["accepted"] += 1
        offset = 0
        for length in cuts:
            start = offset
            offset += length
            if start < 4 or length > 4:
                continue
            left, word = text[max(0, start-48):start], text[start:offset]
            labels = ["all", ("first", "second", "third+")[min(2, words[word])]]
            if length >= 2:
                labels.append("multi")
                if words[word] > 0:
                    labels.append("multi-repeat")
                if words[word] >= 2:
                    labels.append("multi-third+")
            if words[word]:
                labels.append("repeat")
                labels.append("same-pair" if pairs[left[-2:], word] else "different-pair")
            result.append(data.base.Event("duconv", unit, session, left, word,
                                          not (bits & (1 << (start - 4))), tuple(labels)))
            words[word] += 1
            pairs[left[-2:], word] += 1
    return result, counts


def digest(obj):
    return data.base.digest(json.dumps(obj, separators=(",", ":")).encode())


def cached(name, expected, builder):
    path = WORK / f"{name}.json"
    if path.is_file() and data.base.file_digest(path) == expected:
        return json.loads(path.read_bytes())
    result = builder()
    if digest(result) != expected:
        raise SystemExit(f"{name} 指纹不符")
    path.write_bytes(json.dumps(result, separators=(",", ":")).encode())
    return result


def prepare():
    WORK.mkdir(exist_ok=True, parents=True)
    rows = sample()
    if digest(rows) != ROW_HASH:
        raise SystemExit("原始抽样指纹不符")
    lengths = cached("lengths", WINDOW_HASH, lambda: windows(rows))
    marks = cached("audit", AUDIT_HASH, lambda: audit(rows))
    stream, stats = events(rows, lengths, marks)
    if digest(stream) != TASK_HASH:
        raise SystemExit("时序任务指纹不符")
    profiles, last = set(), None
    for e in stream:
        if e.session != last:
            if e.session in profiles:
                raise SystemExit("用户组顺序错误")
            profiles.add(e.session)
            last = e.session
    stats.update({"roles": len(profiles), "dialogs": len({e.unit for e in stream}),
                  "segments": len(rows), "events": len(stream)})
    print("时序任务 SHA-256", TASK_HASH, stats, flush=True)
    return stream, stats


def compare(previous, current, stream):
    requests = [f"{e.session}\t{e.context}\t{e.target}\n" for e in stream]

    def run(engine, command):
        if command == "associate":
            items = blind.static_lookup(*engine, stream)
            return [items[e.context] for e in stream]
        # The replay commands predict first, then observe the committed word.
        # A new, RAM-only profile begins on every change of role ID.
        return list(blind.query(engine[0], command, engine[1], engine[2], requests))

    with ThreadPoolExecutor(max_workers=2) as pool:
        runs = {label: pool.submit(run, engine, mode) for label, engine, mode in (
            ("old-off", previous, "associate"),
            ("new-off", current, "associate"),
            ("old-memory", previous, "replay-next"),
            ("new-memory", current, "replay-next"),
            ("new-adapt", current, "replay-adaptation"),
        )}
        output = {key: job.result() for key, job in runs.items()}
    if any(len(rows) != len(stream) for rows in output.values()):
        raise SystemExit("时序回放数目不符")

    groups, validation = defaultdict(list), Counter()
    for earlier, later in (
        ("old-off", "new-off"),
        ("old-off", "old-memory"),
        ("new-off", "new-memory"),
        ("old-memory", "new-memory"),
        ("new-memory", "new-adapt"),
        ("new-off", "new-adapt"),
        ("old-memory", "new-adapt"),
    ):
        key = f"{earlier}_to_{later}"
        previous_role = None
        for event, a, b in zip(stream, output[earlier], output[later], strict=True):
            if event.session != previous_role and earlier[:3] == later[:3]:
                validation[key] += a != b
            previous_role = event.session
            blind.aggregate(groups, key, event, list(event.labels), a, b)
    # Only one corpus. The combined row includes all intervals clustered
    # by conversation, keeping the two speaker roles together.
    return {key: obs for key, obs in groups.items() if key[1] == "all"}, validation


def fingerprints(previous, current):
    return main_test.fingerprints(previous, current) + [
        ("v12_adaptation.py", data.base.file_digest(Path(__file__))),
        (PARTITION, RAW_HASH), ("chronology_rows", ROW_HASH), ("chronology_windows", WINDOW_HASH),
        ("chronology_audit", AUDIT_HASH), ("chronology_tasks", TASK_HASH),
    ]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--prepare", action="store_true")
    mode.add_argument("--baseline-dir", type=Path)
    parser.add_argument("--current-dir", type=Path, default=main_test.ROOT / "build/v12/frozen")
    parser.add_argument("--output", type=Path, default=WORK / "report")
    args = parser.parse_args()
    stream, stats = prepare()
    if args.prepare:
        return
    if args.output.exists() and any(args.output.iterdir()):
        parser.error("评测目录已含文件，拒绝覆盖")
    previous, current = [(folder / "keyboard-tool", folder / "pinyin.kbd", folder / "contexts.kbl")
                         for folder in (args.baseline_dir, args.current_dir)]
    before = fingerprints(previous, current)
    if dict(before)["old_tool"] != "9cac956549b142cb4e9475e9b7c4d83dca59f9091e428ff64da749319985c998":
        parser.error("需要指定已安装的 v10 基线")
    args.output.mkdir(parents=True, exist_ok=True)
    v5.write(args.output / "chronology-hashes.tsv", before)
    print("时序程序和任务已冻结，开始先测后学回放", flush=True)
    groups, validation = compare(previous, current, stream)
    if before != fingerprints(previous, current):
        raise SystemExit("评测期间程序、脚本或模型发生变化")
    stats.update({f"first_changed_{k}": v for k, v in validation.items()})
    v5.write(args.output / "chronology-coverage.tsv", [("name", "count"), *sorted(stats.items())])
    print("各组首条输出与同版基线差异", validation, flush=True)
    rows = ([cell if cell != "" else "NA" for cell in row] for row in holdout.summary(groups))
    path = args.output / "chronology.tsv"
    v5.write(path, rows)
    print("时序汇总 SHA-256", data.base.file_digest(path), flush=True)


if __name__ == "__main__":
    main()
