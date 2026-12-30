"""Construct v5 blind evaluation tasks from public human-authored sources.

Never imported by the product or its training tools. See v5.md for the protocol.
"""
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
from itertools import accumulate
import gzip
import json
from pathlib import Path
import re
import shutil
import sys
import tempfile
import time
import urllib.request
from zipfile import ZipFile

import blind_data as base
import holdout_data as v4


WORK = base.ROOT / "build/v5blind"
REVISION = "cd74b4fca285a66d6ac8c16228d0953ff1e0cda2"
SMOOTH = "https://huggingface.co/datasets/qualialabsAI/SmoothConv/resolve/" + REVISION + "/"
INVENTORY = "https://huggingface.co/api/datasets/qualialabsAI/SmoothConv/revision/" + REVISION
LIST_HASH = "0745ff220a6636eb2544b69ebe659192c596eee1fdb568644f3ce5410d0f1513"
CHAT_HASH = "305d9054f308a4f513191cb03d9d06b199f05790312db5c741a1624ddc75190c"
SOURCES = {
    "tnews.zip": ("https://storage.googleapis.com/cluebenchmark/tasks/tnews_public.zip",
                  "77c476e70cfe0b014a81b84c6e1db2142a8a2f52f4ae0a8216aa75e673933462"),
    "iflytek.zip": ("https://storage.googleapis.com/cluebenchmark/tasks/iflytek_public.zip",
                    "c59b961b29f1d0bad0c5e01aa62e4a61a80e9cfb980ce89b06c000851fbb3b06"),
    "c3-d-test.json": ("https://raw.githubusercontent.com/nlpdata/c3/1f41682ebb684d63afe7c583c8f38e137fc8a826/data/c3-d-test.json",
                       "e9920491b31f9d00ecf31e51727b495dd6b0d05f4a96f273a343e81b6775a8f0"),
    "pypinyin.whl": v4.SOURCES["pypinyin.whl"],
    "thulac.whl": v4.SOURCES["thulac.whl"],
}
SPLITS = ("smooth", "c3", "tnews", "iflytek")
CHAT_COUNT = 320
PERSONAL = 150
PER_SOURCE = 4000


def key(*args):
    return base.digest("\0".join(("keyboard-v5", *map(str, args))).encode("utf-8"))


def download(url, path, fetch):
    if path.exists():
        return
    if not fetch:
        raise SystemExit(f"缺少评测输入 {path.name}，请使用 --fetch")
    for delay in (1, 2, 4, 8, 16, None):
        try:
            with urllib.request.urlopen(url, timeout=60) as response:
                raw = response.read()
            path.write_bytes(raw)
            return
        except OSError:
            if delay is None:
                raise
            time.sleep(delay)


def chat_files(fetch):
    index = WORK / "smooth-source.json"
    download(INVENTORY, index, fetch)
    listing = json.loads(index.read_bytes())
    names = sorted(f["rfilename"] for f in listing["siblings"]
                   if f["rfilename"].startswith("none_edu_70h_2ch/") and f["rfilename"].endswith(".json"))
    if listing["sha"] != REVISION or base.digest(("\n".join(names) + "\n").encode()) != LIST_HASH:
        raise SystemExit("SmoothConv 路径或版本不匹配")
    # One segment per recording. Choose and partition before accessing text.
    by_recording = {}
    for name in sorted(names, key=lambda n: key("clip", n)):
        by_recording.setdefault(name.split("_seg", 1)[0], name)
    chosen = sorted(by_recording, key=lambda r: key("partition", r))[:CHAT_COUNT]
    files = [by_recording[r] for r in chosen]
    (WORK / "chat").mkdir(exist_ok=True)

    def get(name):
        path = WORK / "chat" / Path(name).name
        download(SMOOTH + name, path, fetch)
        return path

    with ThreadPoolExecutor(max_workers=4) as pool:
        paths = list(pool.map(get, files))
    checks = "".join(f"{base.file_digest(p)}  {n}\n" for p, n in zip(paths, files))
    if len(files) != CHAT_COUNT or base.digest(checks.encode()) != CHAT_HASH:
        raise SystemExit("SmoothConv 录音清单不匹配 " + base.digest(checks.encode()))
    return paths


def verify(fetch):
    WORK.mkdir(parents=True, exist_ok=True)
    for name, (url, expected) in SOURCES.items():
        path = WORK / name
        if name.endswith(".whl") and not path.exists() and (v4.WORK / name).is_file():
            shutil.copyfile(v4.WORK / name, path)
        download(url, path, fetch)
        if base.file_digest(path) != expected:
            raise SystemExit(f"{name} 评测输入校验失败")
    for name, (_, expected) in base.TRAIN_FILES.items():
        if base.file_digest(base.TRAINING / "source" / name) != expected:
            raise SystemExit(f"{name} 训练输入校验失败")
    if base.file_digest(v4.EXTRA) != v4.EXTRA_HASH:
        raise SystemExit("附加训练流不匹配")
    return chat_files(fetch)


def utterances(chats):
    for i, path in enumerate(chats):
        turns = json.loads(path.read_bytes())["instances"]
        by_speaker = defaultdict(list)
        for turn in sorted(turns, key=lambda t: t["start"]):
            tags = turn.get("attributes", {})
            who = tags.get("speaker", "")
            if (turn.get("sensitiveRedacted") or tags.get("turn") != "complete"
                    or not re.fullmatch("[A-Z][0-9]+", who)):
                continue
            # Inline events such as pauses and noises always break a run.
            text = re.sub("<[^<>]*>", "|", turn.get("text", ""))
            by_speaker[who].append(text)
        for j, speaker in enumerate(sorted(by_speaker)):
            for line in by_speaker[speaker]:
                yield "smooth", i, f"chat-{i}-{j}", line
    for i, (dialogue, _, _) in enumerate(json.loads((WORK / "c3-d-test.json").read_bytes())):
        for turn in dialogue:
            yield "c3", i, f"c3-{i}", turn
    for source in ("tnews", "iflytek"):
        with ZipFile(WORK / (source + ".zip")) as z, z.open("test.json") as stream:
            for i, line in enumerate(stream):
                yield source, i, f"{source}-{i}", json.loads(line)["sentence"]


def personal(source, unit):
    return source == "smooth" and unit < PERSONAL


def fragments(chats):
    counts, rows, seen = Counter(), defaultdict(list), set()
    chronology = []
    for source, unit, session, line in utterances(chats):
        for text in base.HAN.findall(line):
            counts[source, "runs"] += 1
            if not 6 <= len(text) <= 64:
                continue
            counts[source, "length"] += 1
            if text in seen:
                continue
            seen.add(text)
            counts[source, "unique"] += 1
            row = (source, unit, session, text)
            if personal(source, unit):
                chronology.append(row)
            else:
                rows[source].append(row)

    chosen = list(chronology)
    for source in SPLITS:
        order = sorted(rows[source], key=lambda r: key("sample", source, r[3]))
        chosen.extend(order[:PER_SOURCE])
    for source, *_ in chosen:
        counts[source, "sample"] += 1
    return chosen, counts


def historical_texts():
    """Optional audit of the prior exclusion indices. Do not download old data."""
    for suite in (base, v4):
        for name, (_, expected) in suite.SOURCES.items():
            if not name.endswith(".whl") and base.file_digest(suite.WORK / name) != expected:
                raise SystemExit(f"历史语料 {name} 校验失败")
    for _, _, _, text, _ in base.utterances():
        yield text
    for _, _, text, _ in v4.utterances():
        yield text
    for split, expected in (
        ("test", "cf8757587bdb8f360cc94fc38baadf9e185bad65a26155527a8430c048676016"),
        ("valid", "5cc27e7ac3447c5a31386178f82ff01cab56e27827445ef8d429809301491759"),
    ):
        path = base.TRAINING / "source" / f"lccc_base_{split}.jsonl.gz"
        if base.file_digest(path) != expected:
            raise SystemExit(f"历史语料 {split} 校验失败")
        with gzip.open(path, "rt", encoding="utf-8") as stream:
            for line in stream:
                yield from base.HAN.findall(line.replace(" ", ""))
    for name in ("association", "native-scenes", "native-extra", "pinyin", "field", "holdout"):
        path = Path(__file__).with_name(name + ".tsv")
        for line in path.read_text(encoding="utf-8").splitlines():
            fields = line.split("\t")
            prefix = fields[1] if len(fields) == 4 and fields[1] != "-" else ""
            for option in fields[-1].split("|"):
                yield from base.HAN.findall(prefix + option)


def training_texts():
    for name in base.TRAIN_FILES:
        opener = gzip.open if name.endswith(".gz") else open
        with opener(base.TRAINING / "source" / name, "rt", encoding="utf-8") as stream:
            for line in stream:
                yield from base.HAN.findall(line.replace(" ", ""))
    with v4.EXTRA.open(encoding="utf-8") as stream:
        for line in stream:
            text = line.rstrip("\r\n")
            if not base.HAN.fullmatch(text):
                raise SystemExit("附加训练流不是纯汉字段")
            yield text


def scan(rows, corpus):
    """Find whole test runs even inside longer training spans. Separately mark
    every four-character history that has occurred anywhere before pruning."""
    prefixes, needed = defaultdict(list), set()
    for *_, text in rows:
        prefixes[text[:4]].append(text)
        needed.update(text[i:i+4] for i in range(len(text) - 4))
    seen, duplicates = set(), set()
    for span in corpus:
        for i in range(len(span) - 3):
            quad = span[i:i+4]
            if quad in needed:
                seen.add(quad)
                for text in prefixes.get(quad, ()):
                    if span.startswith(text, i):
                        duplicates.add(text)
    return [[int(t in duplicates), sum(1 << i for i in range(len(t) - 4) if t[i:i+4] in seen)]
            for *_, t in rows]


def history_overlap(rows):
    return [i for i, (match, _) in enumerate(scan(rows, historical_texts())) if match]


def boundaries(rows):
    with tempfile.TemporaryDirectory(dir=WORK) as tmp, ZipFile(WORK / "thulac.whl") as archive:
        for name in archive.namelist():
            if name.startswith("thulac/"):
                archive.extract(name, tmp)
        sys.path.insert(0, tmp)
        from contextlib import redirect_stdout
        with redirect_stdout(None):
            import thulac
            tokenizer = thulac.thulac(seg_only=True)
        result = []
        for *_, text in rows:
            words = [word for word, _ in tokenizer.cut(text)]
            if "".join(words) != text:
                raise SystemExit("THULAC 未保留原文")
            result.append(list(map(len, words)))
        return result


# Zero-based indices of fragments found inside earlier evaluation material.
# The audit replays the calculation on old, verified local sources.
PREVIOUS = (
    23, 337, 506, 509, 877, 1038, 1219, 1376, 1568, 1686, 1928, 2112, 2323,
    2345, 2615, 2714, 2842, 2851, 2936, 2984, 3085, 3089, 3146, 3309, 3342,
    3774, 3939, 4023, 4038, 4182, 5401, 5459, 5465, 5527, 5593, 6172, 6372,
    6752, 6872, 6917, 7033, 7456, 7519, 7592, 7619, 7640, 7669, 7674, 7704,
    7844, 7959, 8041, 8071, 8097, 8303, 8306, 8498, 8561, 8597, 8715, 9123,
    9204, 9227, 9275, 9508, 9540, 9561, 9763, 9832, 10005, 10006, 10141,
    10418, 10637, 10762, 10834, 10908, 11060, 11087, 11344, 11385, 11424,
    12048, 12321, 12739, 13094, 13583, 14853, 14959, 15428, 17042, 17108,
)
BOUNDARIES = "a542c4ecc204abc0ba8b6f56a3e374abc895b981e58edf298a2caa0acb143439"
OVERLAP = "fd1606e491d8662d8360c62dbfa45d1e353dfe40dc88dcaa41f48fcf10a51592"


def cache(name, expected, builder):
    path = WORK / (name + ".json")
    if path.is_file() and base.file_digest(path) == expected:
        return json.loads(path.read_bytes())
    raw = json.dumps(builder(), separators=(",", ":")).encode("ascii")
    if base.digest(raw) != expected:
        raise SystemExit(f"缓存 {name} 与冻结版本不符")
    path.write_bytes(raw)
    return json.loads(raw)


def generate(rows, lengths, overlap, counts, initials):
    if not len(rows) == len(lengths) == len(overlap):
        raise SystemExit("任务、词界和排重标记不等长")
    static, replay, codes = [], [], []
    for idx, (source, unit, session, text) in enumerate(rows):
        duplicate, mask = overlap[idx]
        if idx in PREVIOUS:
            counts[source, "previous"] += 1
            continue
        if duplicate:
            counts[source, "training"] += 1
            continue
        sizes = lengths[idx]
        offsets = [0, *accumulate(sizes)]
        if not sizes or min(sizes) < 1 or offsets[-1] != len(text):
            raise SystemExit("无效词界")
        spans = list(zip(offsets, offsets[1:]))

        def event(a, b, labels):
            return base.Event(source, str(unit), session, text[:a], text[a:b],
                              not (mask & (1 << (a - 4))), tuple(labels))

        if personal(source, unit):
            counts[source, "replay"] += 1
            replay.extend(event(a, b, ["all"]) for a, b in spans if a >= 4)
            continue
        counts[source, "static"] += 1
        for (a, b), labels in v4.static_tasks(text, spans).items():
            static.append(event(a, b, labels))
        for size in (2, 3, 4):
            choices = [(a, b) for a, b in spans if a >= 4 and b - a == size]
            if not choices:
                continue
            a, b = min(choices, key=lambda span: v4.key("initials", text, *span))
            code = initials(text[a:b])
            if not re.fullmatch("[a-z]{%d}" % size, code):
                counts[source, "unreadable"] += 1
                continue
            codes.append((event(a, b, ["all", f"len{size}"]), code))
    return static, replay, codes


def prepare(fetch, audit_history):
    rows, counts = fragments(verify(fetch))
    if audit_history and tuple(history_overlap(rows)) != PREVIOUS:
        raise SystemExit("旧评测排重清单与冻结版本不符")
    lengths = cache("boundaries", BOUNDARIES, lambda: boundaries(rows))
    overlap = cache("overlap", OVERLAP, lambda: scan(rows, training_texts()))
    with tempfile.TemporaryDirectory(dir=WORK) as tmp, ZipFile(WORK / "pypinyin.whl") as archive:
        for name in archive.namelist():
            if name.startswith("pypinyin/"):
                archive.extract(name, tmp)
        sys.path.insert(0, tmp)
        from pypinyin import lazy_pinyin, Style

        def initials(word):
            return "".join(lazy_pinyin(word, style=Style.FIRST_LETTER))

        tasks = generate(rows, lengths, overlap, counts, initials)
    return tasks, counts
