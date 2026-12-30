"""Independent v13b author partition. The archived v13 protocol stays unchanged."""
import argparse
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
from unittest.mock import patch
import urllib.request

import v13_personal as protocol
import v13_personal_data as corpus
import v13_holdout as first_static
import v13b_holdout as second_static


WORK = corpus.ROOT / "build/v13b/personal-eval"
PLAN = corpus.ROOT / "Docs/Benchmarks/engine-v13b-personal-plan.md"
MODELS = (protocol.MODELS[0], corpus.ROOT / "build/v13b/frozen")
# Compressed MiB, number of complete JSON records, compressed-prefix SHA-256.
SHARDS = {
    25: (8, 5200, "13f42c1f5f52ad4fa94c3a0c7cacbbd004ebb5a413cb706938b6dd0ea6cd271d"),
    66: (12, 6600, "f9037a3fe9f62829480a989466bb0acf7ae2f3614a16e743917686f026592f3a"),
    71: (8, 3400, "c0eda56790b0c967fc1c55cf0fb70e756a909a0006744fa5822482cbdef410fe"),
}
ROWS = "310b3ab5aa3cf20071a91c03ddb0ae7021d262113d193760763a4f813b0c434c"
BOUNDS = "5f80e6ea7d24ef6b0cae82794aef72f1022fb01b77d621127f665d892814ad19"
AUDIT = "66783ff7d43626148166449e1dab5f5ca87cb62c6d509cad8c0c6cbd73e36dde"
TASKS = "7acd00c2b0465d1d9e10a428ef6adef8f1a90ad6f10ec03979c8a54a1ee84c57"
BASE = corpus.data.base


def incoming(fetch):
    for shard, (size, n, digest) in sorted(SHARDS.items()):
        path = WORK / f"part-{shard}.zst"
        if fetch and not path.exists():
            url = corpus.SOURCE.replace("000001", f"{shard:06d}")
            with urllib.request.urlopen(url, timeout=120) as response:
                raw = response.read(size * 1024 * 1024)
            if BASE.digest(raw) != digest:
                raise SystemExit("新分区下载校验失败")
            with path.open("xb") as out:
                out.write(raw)
        corpus.check(f"shard-{shard}", BASE.file_digest(path), digest)
        with subprocess.Popen(["zstd", "-dc", path], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as p:
            try:
                for _ in range(n):
                    yield json.loads(p.stdout.readline())
            finally:
                p.terminate()


def prepare(fetch):
    WORK.mkdir(parents=True, exist_ok=True, mode=0o700)
    old_rows, _ = corpus.sample(False)
    corpus.check("v13_rows", corpus.previous.digest(old_rows), corpus.ROWS)
    authors, questions, answers = set(), set(), set()
    for record in corpus.records(False):
        authors.add(record["author_token"])
        questions.add(record["question_id"])
        answers.add(record["id"])

    def independent(fetch):
        for record in incoming(fetch):
            if (record["author_token"] not in authors and record["question_id"] not in questions
                    and record["id"] not in answers):
                yield record

    original_history = corpus.historical

    def historical():
        yield from original_history()
        yield from (text for _, _, text in old_rows)
        for source, expected in (
            (first_static, "1bef7de4d8f86d06d6857b18c65e706049ed3460fed7e890920c6617384c4b0e"),
            (second_static, "38420321b4b82d405dbe3a360dd152c30afcf32c838b7a0bdd0575cd58fb7ca2"),
        ):
            source.verify(False)
            static, _ = source.sample()
            corpus.check(source.__name__, corpus.previous.digest(static), expected)
            yield from (text for _, _, text in static)

    # Reuse every selection and event rule. Bind inputs only in this one
    # single-threaded call, restoring v13 before launching either child.
    with patch.multiple(corpus, WORK=WORK, historical=historical, records=independent,
                        ROWS=ROWS, BOUNDS=BOUNDS, AUDIT=AUDIT, TASKS=TASKS):
        stream, counts = corpus.prepare(fetch)
    labels = list(protocol.classify(stream))
    counts.update(label for subset in labels for label in subset)
    print(counts, flush=True)
    return stream, labels, counts


def hashes():
    entries = [("revision", corpus.REVISION), ("prior_prefix", corpus.PREFIX), ("rows", ROWS),
               ("boundaries", BOUNDS), ("overlap", AUDIT), ("events", TASKS)]
    entries.extend((f"shard-{shard}", values[2]) for shard, values in sorted(SHARDS.items()))
    for path in (Path(__file__), Path(first_static.__file__), Path(second_static.__file__)):
        entries.append((path.name, BASE.file_digest(path)))
    for key, digest in protocol.hashes():
        if key not in ("revision", "prefix", "rows", "boundaries", "overlap", "events"):
            entries.append((key.replace("v13/", "v13b/"), digest))
    return entries


def summary(*args):
    for row in protocol.summary(*args):
        row[0] = row[0].replace("v13-", "v13b-")
        yield row


def run(stream, labels, counts):
    before = hashes()
    (WORK / "report").mkdir()
    protocol.write("hashes", before)
    protocol.write("coverage", [["name", "count"], *sorted(counts.items())])
    with TemporaryDirectory(dir=WORK) as v12, TemporaryDirectory(dir=WORK) as v13b:
        with ThreadPoolExecutor(max_workers=2) as pool:
            jobs = [pool.submit(protocol.execute, i, stream, Path(s)) for i, s in enumerate((v12, v13b))]
            (old, a), (new, b) = [job.result() for job in jobs]
    if hashes() != before:
        raise SystemExit("评测期间程序、计划或模型变更")
    for row in b:
        row[0] = "v13b"
    protocol.write("sessions", [["version", "round", "authors", "events", "incoming_memory_files",
                                 "incoming_nonempty_topics", "cold_menu_mismatch"], *a, *b])
    protocol.write("summary", summary(stream, labels, old, new))


def main():
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--prepare", action="store_true")
    mode.add_argument("--run", action="store_true")
    parser.add_argument("--fetch", action="store_true")
    args = parser.parse_args()
    if args.run and args.fetch:
        parser.error("--fetch 仅用于准备阶段")
    inputs = prepare(args.fetch)
    if args.run:
        with patch.multiple(protocol, WORK=WORK, MODELS=MODELS, PLAN=PLAN):
            run(*inputs)


if __name__ == "__main__":
    main()
