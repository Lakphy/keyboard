"""Frozen, paired release benchmark using four previously unused test sets.

    python3 -B Tests/Regression/v9_holdout.py --prepare --fetch
    python3 -B Tests/Regression/v9_holdout.py --baseline-dir build/v9/base

For local research evaluation only. Test inputs and raw predictions are never
part of the release or training resources. Requires verified historical caches
through v8. The optional fetch downloads only the new source archives.
CLUE https://github.com/CLUEbenchmark/CLUE (Xu et al., 2020)
DuLeMon https://github.com/PaddlePaddle/Research/tree/master/NLP/ACL2022-DuLeMon
(Xu et al., 2022). Do not redistribute text or conversation metadata.
"""
import argparse
from collections import Counter, defaultdict
from contextlib import redirect_stdout
from itertools import accumulate
import json
from pathlib import Path
import re
import sys
from tempfile import TemporaryDirectory
from zipfile import ZipFile

import blind
import correction
import holdout
import v5
import v5_data as data
import v7_extra as prior
import v8_holdout as v8


ROOT = data.base.ROOT
WORK = ROOT / "build/v9/eval"
CLUE = "https://storage.googleapis.com/cluebenchmark/tasks/"
SOURCES = {
    "DuLeMon.zip": ("https://dialogue.bj.bcebos.com/Knover/DuLeMon.zip",
                    "797680b350dcb401cbe6255362c84e32c37363c983ffccaa0c0000bc75e3bde3"),
    "afqmc.zip": (CLUE + "afqmc_public.zip",
                  "5a4cb1556b833010c329fa2ad2207d9e98fc94071b7e474015e9dd7c385db4dc"),
    "csl.zip": (CLUE + "csl_public.zip",
                "795d1a2e475d59acad8236f6c5baba7a0b43d3e0508cb60f15ffbc76d5f437c4"),
    "cmrc2018.zip": (CLUE + "cmrc2018_public.zip",
                     "6c63dc27e728ec5231aeb7d2861b4c90b6c116390582e0c44416cf3edf030b16"),
}
SPLITS = ("dulemon", "afqmc", "csl", "cmrc2018")
PER_SOURCE = 2500
ROW_HASH = "afef2628d594517dbb89e67d3d8db3d8dd99b060aaba27ec7adf4669d57461fe"
WINDOW_HASH = "daeae5f49b7e4d2e0acb583858108c46329d3525c4855aed263d601d1565a7e9"
AUDIT_HASH = "8fa7c34fefa2386180689dda5b30e830de38a37db348b7ea3455b71b29411577"
TASK_HASH = "155fab321130176e2e4c9eaf9737d6b128a835afbec2e26ebfe6786f79e257ed"


def utterances():
    with ZipFile(WORK / "DuLeMon.zip") as archive:
        for split in ("self", "both"):
            with archive.open(f"DuLeMon/{split}/test.json") as lines:
                for unit, line in enumerate(lines):
                    for turn in json.loads(line)["conversation"]:
                        # Drop the speaker prefix and any annotation following a tab.
                        text = turn.split("\t", 1)[0].split(":", 1)[1].replace(" ", "")
                        yield "dulemon", f"{split}-{unit}", text
    for source, field in (("afqmc", "sentence1"), ("csl", "abst")):
        with ZipFile(WORK / (source + ".zip")) as archive, archive.open("test.json") as lines:
            for line in lines:
                text = json.loads(line)[field]
                # Multiple CSL rows may refer to one abstract with different keywords.
                yield source, data.key(source, text), text
    with ZipFile(WORK / "cmrc2018.zip") as archive:
        for article in json.loads(archive.read("test.json"))["data"]:
            for paragraph in article["paragraphs"]:
                for qa in paragraph["qas"]:
                    yield "cmrc2018", str(article["id"]), qa["question"]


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
        ranked = sorted(buckets[source], key=lambda row: data.key("v9", source, row[-1]))
        rows.extend(ranked[:PER_SOURCE])
        counts[source, "sample"] = min(len(ranked), PER_SOURCE)
    return rows, counts


def historical():
    yield from v8.historical()
    for name, (_, expected) in v8.SOURCES.items():
        if data.base.file_digest(v8.WORK / name) != expected:
            raise SystemExit(f"历史输入校验失败 {name}")
    for _, _, line in v8.utterances():
        yield from data.base.HAN.findall(line)


def windows(rows):
    # The one-character group controls for partial pinyin that is itself
    # a valid syllable. Use v7/v8 selection independently for the other sizes.
    with redirect_stdout(None):
        import thulac
        tokenizer = thulac.thulac(seg_only=True)
    spans = []
    for _, _, text in rows:
        words = [word for word, _ in tokenizer.cut(text)]
        if "".join(words) != text or not all(words):
            raise SystemExit("THULAC 词界不匹配")
        offsets = [0, *accumulate(map(len, words))]
        cuts = list(zip(offsets, offsets[1:]))
        chosen = []
        for size in (1, 2, 3, 4):
            options = [(a, b) for a, b in cuts if a >= 4 and b - a == size]
            if options:
                chosen.append(min(options, key=lambda pair: data.v4.key("initials", text, *pair)))
        spans.append((cuts[-1][0], chosen))
    return spans


def cached(name, expected, builder):
    path = WORK / (name + ".json")
    if path.is_file() and data.base.file_digest(path) == expected:
        return json.loads(path.read_bytes())
    raw = json.dumps(builder(), separators=(",", ":")).encode()
    if data.base.digest(raw) != expected:
        raise SystemExit(f"{name} 与冻结缓存不符")
    path.write_bytes(raw)
    return json.loads(raw)


def cases(rows, spans, marks, counts):
    from pypinyin import lazy_pinyin

    # Reuse the v7/v8 paired sentence tasks for 2–4 Hanzi words. Keep
    # single-character full spellings as a separate regression control.
    extra, singles, seen = iter(marks[len(rows):]), [], set()
    multiple, filtered = [], marks[:len(rows)]
    for (source, unit, text), (cut, selected), (old, known, _) in zip(rows, spans, marks[:len(rows)], strict=True):
        keep = []
        for a, b in selected:
            history, trained, bits = mark = next(extra)
            if b - a != 1:
                keep.append((a, b))
                filtered.append(mark)
                continue
            window = text[a-4:b]
            if old or known or history or trained or window in seen:
                continue
            seen.add(window)
            syllables = lazy_pinyin(window)
            if len(syllables) != 5 or not re.fullmatch("[a-z]+", syllables[-1]):
                continue
            event = data.base.Event(source, unit, unit, text[max(0, a-12):a], text[a:b], not (bits & 1), ("single",))
            singles.append(("control", event, event.context, syllables[-1]))
            counts[source, "single"] += 1
        multiple.append((cut, keep))
    if next(extra, None) is not None:
        raise SystemExit("排重标记数量不匹配")
    tails, queries = prior.cases(rows, multiple, filtered, counts)
    static = [e._replace(context=e.context[-12:]) for e in tails]
    requests = []
    for stage, event, left, code in queries:
        event = event._replace(context=event.context[-12:])
        left = left[-12:]
        requests.append((stage, event, left, code))
        if stage != "initial-context":
            continue
        syllables = lazy_pinyin(event.target)
        if (len(syllables) != len(code) or "".join(s[0] for s in syllables) != code
                or not all(re.fullmatch("[a-z]+", s) for s in syllables)):
            raise SystemExit("词语读音与首字母不匹配")
        # No label is sent to the engine. Matched rows use the same prior
        # 12 Hanzi and the same reference word, varying only the typed keys.
        static.append(event._replace(labels=("matched",)))
        if len(syllables[-1]) > 1:
            requests.append(("extend-last", event, left, code + syllables[-1][1]))
            counts[event.source, "extend"] += 1
        if len(syllables[0]) > 1:
            requests.append(("expand-first", event, left, syllables[0][:2] + code[1:]))
        if len(code) >= 3:
            requests.append(("complete-two", event, left, code[:2]))
            counts[event.source, "complete"] += 1
    return static, requests + singles + list(v8.typos(requests))


def coverage(counts):
    fields = ("unique", "sample", "history", "train", "tail", "windows", "window_history",
              "window_train", "repeat", "unreadable", "intents", "single", "extend", "complete")
    yield ("source", *fields)
    for source in SPLITS:
        yield (source, *(counts[source, key] for key in fields))


def prepare(fetch):
    WORK.mkdir(parents=True, exist_ok=True)
    rows, counts = sample(fetch)
    manifest = json.dumps(rows, separators=(",", ":")).encode()
    if data.base.digest(manifest) != ROW_HASH:
        raise SystemExit("原始抽样与锁定版本不符")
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
            spans = cached("windows", WINDOW_HASH, lambda: windows(rows))
            marks = cached("audit", AUDIT_HASH, lambda: prior.audit(rows, spans, historical()))
            tasks = cases(rows, spans, marks, counts)
        finally:
            sys.path.pop(0)
    digest = data.base.digest(json.dumps(tasks, ensure_ascii=False, separators=(",", ":")).encode())
    print("任务清单 SHA-256", digest, flush=True)
    if digest != TASK_HASH:
        raise SystemExit("任务或注音与锁定版本不符")
    for row in coverage(counts):
        print(*row, sep="\t")
    return tasks, counts


def fingerprints(previous, current):
    hashes = prior.fingerprints(previous, current)
    for name in ("v8_holdout.py", "v9_holdout.py"):
        hashes.append((name, data.base.file_digest(Path(__file__).with_name(name))))
    for name in SOURCES:
        hashes.append((name, data.base.file_digest(WORK / name)))
    for name in ("thulac.whl", "pypinyin.whl"):
        hashes.append((name, data.base.file_digest(data.WORK / name)))
    return hashes


def transitions(changes):
    """Counts on one fixed cohort. A loss is a hit before, miss after."""
    yield ("stage", "history", "n", "cutoff", "old_before", "old_after", "old_gain", "old_loss",
           "new_before", "new_after", "new_gain", "new_loss")
    for (stage, subset), rows in sorted(changes.items()):
        for k in (1, 5, 9):
            values = []
            for a, b in ((0, 1), (2, 3)):
                before = [0 < r[a] <= k for r in rows]
                after = [0 < r[b] <= k for r in rows]
                gain = sum(not x and y for x, y in zip(before, after))
                loss = sum(x and not y for x, y in zip(before, after))
                values.extend((sum(before), sum(after), gain, loss))
            yield (stage, subset, len(rows), k, *values)


def compare(previous, current, static, queries):
    from concurrent.futures import ThreadPoolExecutor

    def predict(engine):
        tail = blind.static_lookup(*engine, static)
        _, words = correction.corrections([(left, code) for _, _, left, code in queries], *engine)
        return tail, words

    # Independent in-memory processes. No timing claims from concurrent runs.
    with ThreadPoolExecutor(max_workers=2) as pool:
        (before, old), (after, new) = pool.map(predict, (previous, current))
    groups, changes = defaultdict(list), defaultdict(list)
    for event in static:
        blind.aggregate(groups, "static", event, list(event.labels), before[event.context], after[event.context])
    last = None
    for (stage, event, _, _), a, b in zip(queries, old, new, strict=True):
        blind.aggregate(groups, stage, event, list(event.labels), a, b)
        if stage == "initial-context":
            last = event, blind.rank(event.target, a), blind.rank(event.target, b)
        elif stage in ("extend-last", "expand-first"):
            if not last or last[0] != event:
                raise SystemExit("扩拼配对顺序不匹配")
            ranks = last[1], blind.rank(event.target, a), last[2], blind.rank(event.target, b)
            changes[stage, "all"].append(ranks)
            if event.unseen:
                changes[stage, "unseen4"].append(ranks)
    return groups, changes


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--prepare", action="store_true", help="只校验样本，不读取引擎")
    mode.add_argument("--baseline-dir", type=Path, help="旧版工具、词典和配套模型目录")
    parser.add_argument("--fetch", action="store_true", help="仅下载缺失的四份外部留出语料")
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
    args.output.mkdir(parents=True, exist_ok=True)
    hashes = [("tasks", TASK_HASH), ("rows", ROW_HASH), ("windows", WINDOW_HASH), ("audit", AUDIT_HASH)]
    v5.write(args.output / "hashes.tsv", hashes + before)
    v5.write(args.output / "coverage.tsv", coverage(counts))
    print("程序和任务已冻结，开始配对回放", flush=True)
    groups, changes = compare(previous, current, *tasks)
    if before != fingerprints(previous, current):
        raise SystemExit("评测期间程序、脚本或模型发生变化")
    print("回放完成，计算分层置信区间", flush=True)
    v5.write(args.output / "transitions.tsv", transitions(changes))
    rows = ([cell if cell != "" else "NA" for cell in row] for row in holdout.summary(groups))
    v5.write(args.output / "summary.tsv", rows)
    print("汇总 SHA-256", data.base.file_digest(args.output / "summary.tsv"))


if __name__ == "__main__":
    main()
