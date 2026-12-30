"""Paired public replay, isolated from local input records. See Docs/Personal-v26.md."""
import argparse
import os
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import patch
import subprocess
import v19_personal as dataset

root = dataset.corpus.ROOT
work = root / "build/v26"
model = dataset.MODELS[-1]


def execute(modules, scratch, stream, mode, current):
    binary = scratch / "replay"
    flags = ["-D", "PERSONAL"] if current else []
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-O", *flags, "-I", modules,
                    modules / "KeyboardCore.o", modules / "KeyboardPinyin.o",
                    Path(__file__).with_suffix(".swift"), "-o", binary], check=True)
    scores = [None] * len(stream)
    authors = len({row[0] for row in stream})
    for ordinal in range(1 + max(row[1] for row in stream)):
        with patch.object(dataset.protocol, "AUTHORS", authors):
            dataset.protocol.seed(scratch, model, ordinal)
        index = [i for i, item in enumerate(stream) if item[1] == ordinal]
        lines = [f"{a}\t{context}\t{code}\t{target}\n" for a, _, context, target, code, _ in (stream[i] for i in index)]
        job = subprocess.run([binary, model, scratch, mode], input="".join(lines), text=True,
                             env={**os.environ, "SWIFT_DETERMINISTIC_HASHING": "1"},
                             check=True, stdout=subprocess.PIPE)
        for i, line in zip(index, job.stdout.splitlines(), strict=True):
            values = tuple(map(int, line.split()))
            assert len(values) == 5 and all(0 <= v <= 9 for v in values[:2])
            scores[i] = values
        print(mode, "v26" if current else "v19", ordinal + 1, len(index), flush=True)
    return scores


def run(mode, stream, labels, out):
    rows = []
    for current, modules in [(False, work / "old"), (True, root / ".build/release")]:
        with TemporaryDirectory(dir=work) as tmp:
            rows.append(execute(modules, Path(tmp), stream, mode, current))
    for kind, slot in [("next", 0), ("initials", 1)]:
        for label in ("all", "repeat", "cross", "within", "first", "cross-new-pair", "unseen4"):
            ids = [i for i, tags in enumerate(labels) if label in tags and (slot == 0 or "multi" in tags)]
            results = [mode, kind, label, len(ids)]
            for k in (1, 9):
                old, new = [{i for i in ids if 0 < arm[i][slot] <= k} for arm in rows]
                results += [len(old), len(new), len(new-old), len(old-new)]
            observations = [(("public", stream[i][0]), rows[0][i][slot], rows[1][i][slot], False) for i in ids]
            clusters, ci = dataset.protocol.blind.paired_interval((mode, "public", kind, label), observations)
            print(*results, clusters, *ci, sep="\t", file=out)
    for slot, name in [(2, "next"), (3, "convert"), (4, "learn")]:
        metrics = []
        for arm in rows:
            times = sorted(row[slot]/1000 for row in arm)
            metrics += [round(times[int(q*len(times))], 2) for q in (.50, .95, .99)]
        print(mode, name, "microseconds p50,p95,p99 v19 then v26", *metrics, flush=True)
    out.flush()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--mode", choices=["context", "typed", "both"], default="both")
    parser.add_argument("--holdout", action="store_true", help="17 additional authors from the same public corpus")
    args = parser.parse_args()
    if args.holdout:
        import v26_holdout
        stream, labels, _ = v26_holdout.prepare()
    else:
        stream, labels, _ = dataset.prepare(False)
    def manifest():
        files = [d / name for d in (work / "old", root / ".build/release")
                 for name in ("KeyboardCore.o", "KeyboardPinyin.o")]
        files += [p for p in model.iterdir() if p.is_file() and p.suffix.startswith(".kb")]
        files += [Path(__file__), Path(__file__).with_suffix(".swift"), Path(__file__).with_name("v26_holdout.py")]
        return {str(p.relative_to(root)): dataset.BASE.file_digest(p) for p in sorted(files)}

    before = manifest()
    with args.output.open("x") as out:
        print("mode\ttask\tslice\tn\told1\tnew1\tgain1\tloss1\told9\tnew9\tgain9\tloss9"
              "\tauthors\tlow1_pp\thigh1_pp\tlow9_pp\thigh9_pp", file=out)
        for mode in (["context", "typed"] if args.mode == "both" else [args.mode]):
            run(mode, stream, labels, out)
    if before != manifest():
        raise SystemExit("评测期间模块或模型变化，本次结果无效")
    for name, digest in before.items():
        print("sha256", name, digest)
