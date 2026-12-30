"""Chronological public-answer proxy. Only --run launches the frozen engines."""
import argparse
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
import csv
import json
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
from uuid import UUID

import blind
from v13_personal_data import (
    ROOT, WORK, AUTHORS, SESSIONS, REVISION, PREFIX, ROWS, BOUNDS, AUDIT, TASKS, data, prepare,
)


MODULES = (ROOT / "build/v13/old", ROOT / ".build/release")
MODELS = (ROOT / "build/v12/frozen", ROOT / "build/v13/frozen")
PLAN = ROOT / "Docs/Benchmarks/engine-v13-personal-plan.md"


def classify(stream):
    previous = None
    for author, ordinal, context, target, _, unseen in stream:
        if author != previous:
            previous = author
            current, frequency, seen, pairs = -1, Counter(), set(), set()
        if ordinal != current:
            current = ordinal
            seen.clear()
        labels = ["all"]
        pair = context[-2:], target
        if ordinal:
            labels.append("after-restart")
        if unseen:
            labels.append("unseen4")
        if len(target) > 1:
            labels.append("multi")
            if not frequency[target]:
                labels.append("first")
            else:
                labels.append("repeat")
                if pair not in pairs:
                    labels.append("repeat-new-pair")
                if target not in seen:
                    labels.append("cross")
                    if frequency[target] >= 2:
                        labels.append("cross-twice")
                    if pair not in pairs:
                        labels.append("cross-new-pair")
                    if unseen:
                        labels.append("cross-unseen4")
                else:
                    labels.append("within")
        yield tuple(labels)
        frequency[target] += 1
        seen.add(target)
        pairs.add(pair)


def hashes():
    entries = [("revision", REVISION), ("prefix", PREFIX), ("rows", ROWS),
               ("boundaries", BOUNDS), ("overlap", AUDIT), ("events", TASKS)]
    for name in ("v13_personal.py", "v13_personal_data.py", "v13_personal.swift",
                 "v12_adaptation.py", "blind.py", "v5_data.py"):
        entries.append((name, data.base.file_digest(Path(__file__).with_name(name))))
    entries.append((PLAN.name, data.base.file_digest(PLAN)))
    for version, modules, models in zip(("v12", "v13"), MODULES, MODELS, strict=True):
        for module in ("KeyboardCore", "KeyboardPinyin"):
            for file in [modules / (module + ".o"), *sorted((modules / (module + ".swiftmodule")).glob("*.swiftmodule"))]:
                entries.append((f"{version}/{module}/{file.name}", data.base.file_digest(file)))
        for file in sorted(models.rglob("*")):
            if file.is_file():
                entries.append((f"{version}/{file.relative_to(models)}", data.base.file_digest(file)))
    return entries


def seed(scratch, model, ordinal):
    """Match projection randomness between arms. Only write absent test files."""
    with (model / "context.kbc").open("rb") as f:
        identity = f.read(28)[12:28].hex()
    loaded = 0
    for author in range(AUTHORS):
        folder = scratch / f"2-{author}"
        path = folder / "topic-profiles.json"
        salt = str(UUID(data.key("v13-public-replay", author)[:32], version=4)).upper()
        empty = dict(version=1, model=identity, profiles={}, salt=salt)
        session = scratch / f"3-{author}-{ordinal}"
        session.mkdir(mode=0o700)
        with (session / "topic-profiles.json").open("x") as f:
            json.dump(empty, f)
        if path.exists():
            got = json.loads(path.read_bytes())
            if got["model"] != identity or got["salt"] != salt or ordinal == 0:
                raise SystemExit("跨会话主题档案身份不符")
            loaded += int(bool(got["profiles"]))
        else:
            folder.mkdir(exist_ok=True, mode=0o700)
            with path.open("x") as f:
                json.dump(empty, f)
    return loaded


def execute(index, stream, scratch):
    modules, model = MODULES[index], MODELS[index]
    binary = scratch / "replay"
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-O", "-I", modules,
                    modules / "KeyboardCore.o", modules / "KeyboardPinyin.o",
                    Path(__file__).with_suffix(".swift"), "-o", binary], check=True)
    report, scores = [], [None] * len(stream)
    for ordinal in range(SESSIONS):
        loaded = seed(scratch, model, ordinal)
        positions, lines = [], []
        for pos, (author, session, context, target, code, _) in enumerate(stream):
            if ordinal == session:
                positions.append(pos)
                lines.append(f"{author}\t{context}\t{code}\t{target}\n")
        # All prior processes in this arm have ended. Only the two types
        # of application-created files can carry observations to this round.
        job = subprocess.run([binary, model, scratch, str(ordinal)], input="".join(lines),
                             check=True, stdout=subprocess.PIPE, encoding="utf-8",
                             env={**os.environ, "SWIFT_DETERMINISTIC_HASHING": "1"})
        output = job.stdout.splitlines()
        profiles, incoming, topic_files, mismatches = map(int, output.pop().split())
        if (profiles, incoming, topic_files) != (AUTHORS, 2 * AUTHORS if ordinal else 0, 2 * AUTHORS):
            raise SystemExit("档案数量不符")
        if any(scratch.glob("1-*/topic-profiles.json")):
            raise SystemExit("对照组意外创建主题档案")
        for pos, line in zip(positions, output, strict=True):
            values = tuple(map(int, line.split()))
            if len(values) != 8 or any(v < 0 or v > 9 for v in values):
                raise SystemExit("名次格式异常")
            if not ordinal and (values[2] != values[3] or values[6] != values[7]):
                raise SystemExit("初次会话的独立空档案名次不一致")
            scores[pos] = values
        report.append([f"v{index+12}", ordinal + 1, profiles, len(positions), incoming, loaded, mismatches])
        print(report[-1], flush=True)
    return scores, report


def summary(stream, labels, old, new):
    # Rank zero denotes a miss. 'changed_rank' never counts a menu reshuffle
    # unless it moves the correct answer within or across the first page.
    for query, offset in (("next", 0), ("initials", 4)):
        for stage, a, b in (
            ("v12-off_to_v12-memory", 0, 1), ("v12-memory_to_v12-personal", 1, 2),
            ("v12-off_to_v12-personal", 0, 2), ("v12-session_to_v12-personal", 3, 2),
            ("v13-off_to_v13-memory", 4, 5), ("v13-memory_to_v13-personal", 5, 6),
            ("v13-off_to_v13-personal", 4, 6), ("v13-session_to_v13-personal", 7, 6),
            ("v12-off_to_v13-off", 0, 4), ("v12-memory_to_v13-memory", 1, 5),
            ("v12-personal_to_v13-personal", 2, 6),
        ):
            groups = defaultdict(list)
            for event, subset, left, right in zip(stream, labels, old, new, strict=True):
                if offset and len(event[3]) < 2:
                    continue
                unit = "zhihu", event[0]
                ranks = left[offset:offset + 4] + right[offset:offset + 4]
                observation = unit, ranks[a], ranks[b], ranks[a] != ranks[b]
                for label in subset:
                    groups[stage, "zhihu", query, label].append(observation)
            table = blind.summary(groups)
            header = next(table)
            if query == "next" and a == 0 and b == 1:
                header[header.index("changed")] = "changed_rank"
                yield header
            yield from table


def write(name, rows):
    with (WORK / "report" / (name + ".tsv")).open("x") as out:
        csv.writer(out, delimiter="\t", lineterminator="\n").writerows(rows)


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--prepare", action="store_true")
    mode.add_argument("--run", action="store_true")
    args = parser.parse_args()
    stream, counts = prepare()
    labels = list(classify(stream))
    counts.update(k for subset in labels for k in subset)
    print(counts, flush=True)
    if args.prepare:
        return
    before = hashes()
    (WORK / "report").mkdir()
    write("hashes", before)
    write("coverage", [["name", "count"], *sorted(counts.items())])
    with TemporaryDirectory(dir=WORK) as v12, TemporaryDirectory(dir=WORK) as v13:
        with ThreadPoolExecutor(max_workers=2) as pool:
            jobs = [pool.submit(execute, i, stream, Path(s)) for i, s in enumerate((v12, v13))]
            (old, a), (new, b) = [job.result() for job in jobs]
    if hashes() != before:
        raise SystemExit("评测期间程序、计划或模型变更")
    write("sessions", [["version", "round", "authors", "events", "incoming_memory_files",
                        "incoming_nonempty_topics", "cold_menu_mismatch"], *a, *b])
    write("summary", summary(stream, labels, old, new))


if __name__ == "__main__":
    main()
