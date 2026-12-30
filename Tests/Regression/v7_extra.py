"""Extra holdout from untouched recording groups and document IDs.

    python3 -B Tests/Regression/v7_extra.py --prepare --fetch
    python3 -B Tests/Regression/v7_extra.py --baseline-dir build/v7/base

Run --prepare before evaluating either build. Requires the local, verified
v3/v4/v5 caches described in v5.md. --fetch retrieves only new SmoothConv
transcript JSONs. The v5 data use restrictions apply. No raw text, per-query
outputs or speaker metadata are exported. The sources are familiar, the
evaluation groups are new.

Exclude the first 320 SmoothConv recording groups, plus every dialogue or
document ID previously sampled for v5. From each remaining source, take at
most 2,000 unique 6–64 Hanzi fragments by a fixed hash, without replacement
after filtering. Reject any fragment contained in prior evaluations, earlier
sampled documents, or the v5 training streams. Apply the same test again to
the 6–8 Hanzi spans used for sentence conversion. This still allows known
words, overlaps with dictionaries and shorter shared substrings.

Measure the last segmented word given a minimum of four preceding characters,
and separately replay identical sets of word initials and sentence spellings.
Summary columns and recording/document-level paired intervals follow v5.md.
In sentence rows unseen4 refers to the four characters before the final word.
"""
import argparse
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
from contextlib import redirect_stdout
from itertools import accumulate, chain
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


ROOT = data.base.ROOT
WORK = ROOT / "build/v7/extra"
PER_SOURCE = 2000
CHAT_HASH = "b96f882dd07a0740acf3f7b4516479746630d346ea8d6f52f2652cb231e5a093"
ROW_HASH = "8e3102055701703e7e7d3a70819a05bbbfb29e812a7546252f0017fd3d248c2c"
WINDOW_HASH = "17fb418c4fc8712ad062f34e92e8c8e5086b20def8dfbb6d6360768718b16b62"
AUDIT_HASH = "0fecd5a60a60eb2b49c8199baf6a0a4fa5e77c869e0870e44245bab0f6993e8e"
TASK_HASH = "9f2dbae760af04215dfdf6a496421cf1aa98a558db9cfd8abc4d26e31f89dfe3"


def extra_chats(fetch):
    # data.verify has checked the inventory. Reuse exactly the original
    # recording partition and clip selection, taking only the unused suffix.
    inventory = json.loads((data.WORK / "smooth-source.json").read_bytes())
    names = [f["rfilename"] for f in inventory["siblings"]
             if f["rfilename"].startswith("none_edu_70h_2ch/") and f["rfilename"].endswith(".json")]
    clips = {}
    for name in sorted(names, key=lambda n: data.key("clip", n)):
        clips.setdefault(name.split("_seg", 1)[0], name)
    ordered = sorted(clips, key=lambda r: data.key("partition", r))
    files = [clips[r] for r in ordered[data.CHAT_COUNT:]]
    (WORK / "chat").mkdir(exist_ok=True)

    def get(name):
        path = WORK / "chat" / Path(name).name
        data.download(data.SMOOTH + name, path, fetch)
        return path

    with ThreadPoolExecutor(max_workers=4) as pool:
        paths = list(pool.map(get, files))
    checks = "".join(f"{data.base.file_digest(p)}  {n}\n" for p, n in zip(paths, files))
    if len(files) != 83 or data.base.digest(checks.encode()) != CHAT_HASH:
        raise SystemExit("SmoothConv 留出录音校验失败")
    return paths


def sample(fetch):
    previous = data.verify(False)
    old, _ = data.fragments(previous)
    used = {(source, unit) for source, unit, _, _ in old}
    historical = []
    for source, unit, _, line in data.utterances(previous):
        if source == "smooth" or (source, unit) in used:
            historical.extend(data.base.HAN.findall(line))
    counts, seen, buckets = Counter(), set(), defaultdict(list)
    for source, unit, _, line in data.utterances(extra_chats(fetch)):
        if source == "smooth":
            unit += data.CHAT_COUNT
        elif (source, unit) in used:
            continue
        for text in data.base.HAN.findall(line):
            if 6 <= len(text) <= 64 and text not in seen:
                seen.add(text)
                buckets[source].append((source, str(unit), text))
                counts[source, "unique"] += 1
    rows = []
    for source in data.SPLITS:
        ranked = sorted(buckets[source], key=lambda row: data.key("extra-v7", source, row[-1]))
        rows.extend(ranked[:PER_SOURCE])
        counts[source, "sample"] = min(len(ranked), PER_SOURCE)
    return rows, historical, counts


def windows(rows):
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
        # One tail and at most one 2-, 3- and 4-character word per fragment.
        chosen = []
        for size in (2, 3, 4):
            options = [(a, b) for a, b in cuts if a >= 4 and b - a == size]
            if options:
                chosen.append(min(options, key=lambda pair: data.v4.key("initials", text, *pair)))
        spans.append((cuts[-1][0], chosen))
    return spans


def audit(rows, spans, historical):
    # Exclude full runs as well as the actual 6–8 character sentence
    # targets. Training overlap also marks previously unseen four-grams.
    probes = list(rows)
    for (src, unit, text), (_, selected) in zip(rows, spans):
        probes.extend((src, unit, text[a-4:b]) for a, b in selected)
    history = data.scan(probes, chain(data.historical_texts(), historical))
    training = data.scan(probes, data.training_texts())
    return [[h[0], *t] for h, t in zip(history, training)]


def cached(name, expected, builder):
    path = WORK / (name + ".json")
    if path.exists() and data.base.file_digest(path) == expected:
        return json.loads(path.read_bytes())
    raw = json.dumps(builder(), separators=(",", ":")).encode()
    if data.base.digest(raw) != expected:
        raise SystemExit(f"缓存 {name} 与冻结版本不符")
    path.write_bytes(raw)
    return json.loads(raw)


def cases(rows, spans, marks, counts):
    from pypinyin import lazy_pinyin, Style

    static, queries, seen = [], [], set()
    total = len(rows)
    if len(rows) != len(spans) or len(marks) != total + sum(len(cuts) for _, cuts in spans):
        raise SystemExit("片段、词界与排重标记不匹配")
    windows_only = iter(marks[total:])
    for (source, unit, text), (cut, selected), (old, trained, mask) in zip(rows, spans, marks[:total]):
        windows = [(a, b, next(windows_only)) for a, b in selected]
        if old or trained:
            counts[source, "history" if old else "train"] += 1
            continue
        if cut >= 4:
            counts[source, "tail"] += 1
            labels = ("tail-word", "tail-multi") if len(text) - cut > 1 else ("tail-word",)
            static.append(data.base.Event(source, unit, unit, text[:cut], text[cut:],
                                          not (mask & (1 << (cut - 4))), labels))
        for a, b, (prior, known, bits) in windows:
            counts[source, "windows"] += 1
            target = text[a-4:b]
            if prior or known or target in seen:
                reason = "window_history" if prior else "window_train" if known else "repeat"
                counts[source, reason] += 1
                continue
            seen.add(target)
            syllables = lazy_pinyin(target)
            initials = "".join(lazy_pinyin(text[a:b], style=Style.FIRST_LETTER))
            if (len(syllables) != len(target) or not all(re.fullmatch("[a-z]+", s) for s in syllables)
                    or len(initials) != b - a or not re.fullmatch("[a-z]+", initials)):
                counts[source, "unreadable"] += 1
                continue
            counts[source, "intents"] += 1
            word = data.base.Event(source, unit, unit, text[:a], text[a:b], not (bits & 1), ("all",))
            queries.append(("initial-context", word, word.context, initials))
            queries.append(("initial-plain", word, "-", initials))
            for mode, code in (
                ("full", "".join(syllables)),
                ("tail", "".join(syllables[:4]) + initials),
                ("alternate", "".join(s[0] if i % 2 else s for i, s in enumerate(syllables))),
            ):
                event = data.base.Event(source, unit, unit, "", target, word.unseen, (mode,))
                queries.append(("sentence", event, "-", code))
    return static, queries


def coverage(counts):
    fields = ("unique", "sample", "history", "train", "tail", "windows", "window_history",
              "window_train", "repeat", "unreadable", "intents")
    yield ("source", *fields)
    for source in data.SPLITS:
        yield (source, *(counts[source, key] for key in fields))


def prepare(fetch):
    WORK.mkdir(parents=True, exist_ok=True)
    rows, historical, counts = sample(fetch)
    manifest = json.dumps(rows, separators=(",", ":")).encode()
    if data.base.digest(manifest) != ROW_HASH:
        raise SystemExit("留出片段与冻结版本不符")
    with TemporaryDirectory(dir=WORK) as tmp:
        for name in ("thulac", "pypinyin"):
            with ZipFile(data.WORK / (name + ".whl")) as z:
                for member in z.namelist():
                    if member.startswith(name + "/"):
                        z.extract(member, tmp)
        sys.path.insert(0, tmp)
        try:
            spans = cached("windows", WINDOW_HASH, lambda: windows(rows))
            marks = cached("audit", AUDIT_HASH, lambda: audit(rows, spans, historical))
            tasks = cases(rows, spans, marks, counts)
        finally:
            sys.path.pop(0)
    digest = data.base.digest(json.dumps(tasks, ensure_ascii=False, separators=(",", ":")).encode())
    print("任务清单 SHA-256", digest, flush=True)
    if digest != TASK_HASH:
        raise SystemExit("任务顺序、读音或参考词与冻结版本不符")
    for row in coverage(counts):
        print(*row, sep="\t")
    return tasks, counts


def compare(previous, current, static, queries):
    groups = defaultdict(list)
    before = blind.static_lookup(*previous, static)
    after = blind.static_lookup(*current, static)
    for event in static:
        blind.aggregate(groups, "static", event, list(event.labels), before[event.context], after[event.context])

    # As in sentences.py, only the correction-enabled arm counts. Incomplete
    # choices keep their ranking slots but cannot score a hit.
    inputs = [(left, code) for _, _, left, code in queries]
    _, old = correction.corrections(inputs, *previous)
    _, new = correction.corrections(inputs, *current)
    for (stage, event, _, _), a, b in zip(queries, old, new):
        blind.aggregate(groups, stage, event, list(event.labels), a, b)
    return groups


def fingerprints(previous, current):
    files = v5.fingerprints(previous, current)
    for name in ("correction.py", "v7_extra.py"):
        files.append((name, data.base.file_digest(Path(__file__).with_name(name))))
    return files


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--prepare", action="store_true", help="只校验样本，不读取引擎")
    mode.add_argument("--baseline-dir", type=Path, help="旧版程序、词典和配套模型目录")
    parser.add_argument("--fetch", action="store_true", help="仅检索缺少的新录音文字标注")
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
    groups = compare(previous, current, *tasks)
    if before != fingerprints(previous, current):
        raise SystemExit("评测期间程序、脚本或模型发生变化")
    args.output.mkdir(parents=True, exist_ok=True)
    v5.write(args.output / "hashes.tsv", [("tasks", TASK_HASH), *before])
    v5.write(args.output / "coverage.tsv", coverage(counts))
    v5.write(args.output / "summary.tsv", holdout.summary(groups))
    print("汇总 SHA-256", data.base.file_digest(args.output / "summary.tsv"))


if __name__ == "__main__":
    main()
