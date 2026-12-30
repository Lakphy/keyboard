"""Independent v19 author replay. Neither preparation nor sampling calls a model."""
import argparse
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
import v13b_personal as prior
import v19_holdout as current_static


WORK = corpus.ROOT / "build/v19/personal-eval"
PLAN = corpus.ROOT / "Docs/Benchmarks/engine-v19-personal-plan.md"
MODELS = (corpus.ROOT / "build/v13b/frozen", corpus.ROOT / "build/v19/frozen")
MODULES = (corpus.ROOT / "build/v19/old", corpus.ROOT / ".build/release")
INDUSTRY = corpus.ROOT / "build/v19/expanded/industry.txt"
INDUSTRY_HASH = "dc523607f8305df3bf0203741d063f80863e1ae8adfc7e71ae5faf64f32940f8"
CURRENT_STATIC = "7cd4066ec04924a8d4034aeb6fce1d7f9624c6ce0e4417fde727a13d04a472bb"
# Compressed MiB, number of complete JSON records, compressed-prefix SHA-256.
SHARDS = {
    72: (8, 4057, "28fac148b54bd920b68f1de5f1d0eed55e65fcb33abb089434ef2f5d965521df"),
    73: (16, 7389, "1e73a93a444868af31df40e7ae38aee45a12a5364c686dd8066c4a948d15174e"),
    75: (8, 2078, "bacbcd8d82c491edf0586c22be8fd81ad651c04af9a25d555dacefcf59ba9d4b"),
    79: (16, 7465, "73c0da5eb5cf25f2b75e4c17e042601d73a83be46a3ae5f0b21c7d8cf3eb21fe"),
}
ROWS = "524ddf425c348f2f201465ba00b6580dfc0bb1e6224b0943404ca2387410dc25"
BOUNDS = "ec85ec253faaeabf10849f468d5265cf363300a9d72416bdd3f231c4c05d17a4"
AUDIT = "544e6ac4cbf37a3dc3b6e8b2ac1f1aa5db43a84dc206d56b53fad3d1516b3623"
TASKS = "5e5ddb2fe492ede19c5bfe16526bceaaa02e0d391f42ca005b6eb9953f0d8413"
BASE = corpus.data.base


def incoming(fetch):
    for shard, (size, n, digest) in sorted(SHARDS.items()):
        path = WORK / f"part-{shard}.zst"
        if fetch and not path.exists():
            url = corpus.SOURCE.replace("000001", f"{shard:06d}")
            request = urllib.request.Request(url, headers={"Range": f"bytes=0-{size * 1024 * 1024 - 1}"})
            with urllib.request.urlopen(request, timeout=150) as response:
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

    def exclude(records):
        for record in records:
            if (record["author_token"] not in authors and record["question_id"] not in questions
                    and record["id"] not in answers):
                yield record

    # Rebuild the previous sample with its original exclusions, then also
    # exclude everyone and every question in its entire sampling frame.
    with patch.object(corpus, "records", lambda _: exclude(prior.incoming(False))):
        prior_rows, _ = corpus.sample(False)
    corpus.check("v13b_rows", corpus.previous.digest(prior_rows), prior.ROWS)
    for record in prior.incoming(False):
        authors.add(record["author_token"])
        questions.add(record["question_id"])
        answers.add(record["id"])

    def independent(fetch):
        yield from exclude(incoming(fetch))

    original_training = corpus.data.training_texts
    corpus.check("industry", BASE.file_digest(INDUSTRY), INDUSTRY_HASH)

    def training_texts():
        yield from original_training()
        with INDUSTRY.open(encoding="utf-8") as stream:
            for line in stream:
                yield from BASE.HAN.findall(line)

    original_history = corpus.historical

    def historical():
        yield from original_history()
        yield from (text for _, _, text in old_rows + prior_rows)
        for source, expected in (
            (current_static, CURRENT_STATIC),
            (first_static, "1bef7de4d8f86d06d6857b18c65e706049ed3460fed7e890920c6617384c4b0e"),
            (second_static, "38420321b4b82d405dbe3a360dd152c30afcf32c838b7a0bdd0575cd58fb7ca2"),
        ):
            source.verify(False)
            static, _ = source.sample()
            corpus.check(source.__name__, corpus.previous.digest(static), expected)
            yield from (text for _, _, text in static)

    # Reuse every selection and event rule. Bind inputs only in this one
    # single-threaded call, restoring v13 before launching either child.
    with patch.object(corpus.data, "training_texts", training_texts), patch.multiple(
            corpus, WORK=WORK, historical=historical, records=independent,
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
    entries.extend([("industry.txt", INDUSTRY_HASH), ("v19-static", CURRENT_STATIC)])
    for path in (Path(__file__), Path(first_static.__file__), Path(second_static.__file__),
                 Path(prior.__file__), Path(current_static.__file__)):
        entries.append((path.name, BASE.file_digest(path)))
    for key, digest in protocol.hashes():
        if key not in ("revision", "prefix", "rows", "boundaries", "overlap", "events"):
            entries.append((key.replace("v13/", "v19/").replace("v12/", "v13b/"), digest))
    archived = PLAN.with_name("engine-v13b-personal-hashes.tsv")
    old = dict(line.split("\t") for line in archived.read_text().splitlines() if line.startswith("v13b/"))
    if not old or old != {key: digest for key, digest in entries if key.startswith("v13b/")}:
        raise SystemExit("v13b 基线版本或资源指纹不符")
    return entries


def summary(*args):
    for row in protocol.summary(*args):
        row[0] = row[0].replace("v13-", "v19-").replace("v12-", "v13b-")
        yield row


def run(stream, labels, counts):
    before = hashes()
    (WORK / "report").mkdir()
    protocol.write("hashes", before)
    protocol.write("coverage", [["name", "count"], *sorted(counts.items())])
    with TemporaryDirectory(dir=WORK) as baseline, TemporaryDirectory(dir=WORK) as current:
        with ThreadPoolExecutor(max_workers=2) as pool:
            jobs = [pool.submit(protocol.execute, i, stream, Path(s)) for i, s in enumerate((baseline, current))]
            (old, a), (new, b) = [job.result() for job in jobs]
    if hashes() != before:
        raise SystemExit("评测期间程序、计划或模型变更")
    for row in a:
        row[0] = "v13b"
    for row in b:
        row[0] = "v19"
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
        with patch.multiple(protocol, WORK=WORK, MODELS=MODELS, MODULES=MODULES, PLAN=PLAN):
            run(*inputs)


if __name__ == "__main__":
    main()
