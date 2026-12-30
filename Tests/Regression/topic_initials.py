"""Supplementary DuConv initials analysis. Read-only frozen inputs, aggregate TSV on stdout."""
from collections import defaultdict
import csv
import json
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
from zipfile import ZipFile

import blind
import v12_adaptation as replay


def frozen_events():
    # Read the two already-audited caches. Never call the cache writer.
    rows = replay.sample()
    if replay.digest(rows) != replay.ROW_HASH:
        raise SystemExit("抽样指纹不符")
    parts = []
    for name, fingerprint in (("lengths", replay.WINDOW_HASH), ("audit", replay.AUDIT_HASH)):
        path = replay.WORK / f"{name}.json"
        if replay.data.base.file_digest(path) != fingerprint:
            raise SystemExit(f"{name} 指纹不符")
        parts.append(json.loads(path.read_bytes()))
    events, _ = replay.events(rows, *parts)
    if replay.digest(events) != replay.TASK_HASH:
        raise SystemExit("时序任务指纹不符")
    return events


def requests(events, scratch):
    data = replay.data
    wheel = data.WORK / "pypinyin.whl"
    if data.base.file_digest(wheel) != data.SOURCES[wheel.name][1]:
        raise SystemExit("pypinyin 指纹不符")
    with ZipFile(wheel) as archive:
        for name in archive.namelist():
            if name.startswith("pypinyin/"):
                archive.extract(name, scratch)
    sys.path.insert(0, scratch)
    try:
        from pypinyin import lazy_pinyin, Style
        lines = []
        for event in events:
            code = "".join(lazy_pinyin(event.target, style=Style.FIRST_LETTER))
            if not (code.isascii() and code.isalpha() and len(code) == len(event.target)):
                raise SystemExit("目标词首字母转换失败")
            lines.append(f"{event.session}\t{event.context}\t{code}\t{event.target}\n")
        return "".join(lines)
    finally:
        sys.path.pop(0)


def run():
    root = replay.main_test.ROOT
    modules = root / ".build/release"
    model = root / "build/v12/frozen"
    manifest = root / "Docs/Benchmarks/engine-v12-blind-chronology-hashes.tsv"
    aliases = {"model": "contexts.kbl", "index": "pinyin.kbd"}
    for key, fingerprint in csv.reader(manifest.read_text().splitlines(), delimiter="\t"):
        if key.startswith("new_") and key not in ("new_tool", "new_Context.mlmodelc"):
            name = key.removeprefix("new_")
            if replay.data.base.file_digest(model / aliases.get(name, name)) != fingerprint:
                raise SystemExit(f"{key} 模型指纹不符")
    with TemporaryDirectory(prefix="keyboard-initials-") as scratch:
        binary = Path(scratch) / "topic_initials"
        subprocess.run(["xcrun", "swiftc", "-O", "-swift-version", "6", "-I", modules,
                        modules / "KeyboardCore.o", modules / "KeyboardPinyin.o",
                        Path(__file__).with_suffix(".swift"), "-o", binary], check=True)
        events = frozen_events()
        job = subprocess.run([binary, model], input=requests(events, scratch), check=True,
                             env={**os.environ, "SWIFT_DETERMINISTIC_HASHING": "1"},
                             stdout=subprocess.PIPE, encoding="utf-8")

    groups = defaultdict(list)
    comparisons = (("off_to_memory", 0, 1), ("memory_to_adapt", 1, 2), ("off_to_adapt", 0, 2))
    for event, line in zip(events, job.stdout.splitlines(), strict=True):
        if "multi" not in event.labels:
            continue
        labels = ["multi"]
        if "repeat" in event.labels:
            labels.extend(("multi-repeat", "multi-" + event.labels[1],
                           "multi-same-pair" if "same-pair" in event.labels else "multi-different-pair"))
        else:
            labels.append("multi-first")
        a, b, c, *changes = map(int, line.split())
        ranks = a, b, c
        for (stage, before, after), changed in zip(comparisons, changes, strict=True):
            for label in labels:
                key = stage, event.source, label, "all"
                groups[key].append(((event.source, event.unit), ranks[before], ranks[after], changed))
    csv.writer(sys.stdout, delimiter="\t", lineterminator="\n").writerows(blind.summary(groups))


if __name__ == "__main__":
    run()
