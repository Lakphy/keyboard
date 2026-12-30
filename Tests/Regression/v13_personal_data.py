"""Isolated v13 author-session replay inputs. No engine imports or user data."""
from collections import Counter, defaultdict
from contextlib import redirect_stdout
import json
import re
import subprocess
import sys
from tempfile import TemporaryDirectory
import urllib.request
from zipfile import ZipFile

import v5_data as data
import v12_adaptation as previous

ROOT = data.base.ROOT
WORK = ROOT / "build/v13/personal-eval"
REVISION = "0b617c7fb65b2e56a0eb082d50506596bf07d0ff"
SOURCE = f"https://huggingface.co/datasets/KrisTHL181/zhihu-qa/resolve/{REVISION}/shards/part-000001.jsonl.zst"
PREFIX = "8da867628bfff989606bde60c6c8d11180b63227cea8f0214cabe91485c499c1"
AUTHORS, SESSIONS = 32, 8
ROWS = "dd7cf09e3184abd2c1de7f2c0cf4263b3ecc081da68a4e01ad27f3b596ba0b95"
BOUNDS = "bd5ca8494b2fbada136147bf57ef1902c4e9efaeecb3c76bf66273d458c660d9"
AUDIT = "edd6b4aa1119c85f4ebd0e1a741b88548caf8ac483dcd58ec11f4ac34f03f373"
TASKS = "7c5f3d3c0e8fc19e26c8de96fffe18b4e8c1811a9bc10edd9d977c3a8d98d43b"


def check(name, actual, expected):
    if actual != expected:
        raise SystemExit(f"{name} 指纹不符")
    print(name, actual, flush=True)


def records(fetch):
    # A fixed compressed prefix. Stop before the incomplete frame's EOF.
    path = WORK / "part1-16MiB.zst"
    if fetch and not path.exists():
        with urllib.request.urlopen(SOURCE, timeout=120) as response:
            raw = response.read(16 * 1024 * 1024)
        check("source", data.base.digest(raw), PREFIX)
        with path.open("xb") as out:
            out.write(raw)
    check("source", data.base.file_digest(path), PREFIX)
    with subprocess.Popen(["zstd", "-dc", path], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as p:
        try:
            for _ in range(7500):
                yield json.loads(p.stdout.readline())
        finally:
            p.terminate()


def sample(fetch):
    by_author = defaultdict(list)
    for r in records(fetch):
        if not (r["author_token"] and r["created_time"] > 0 and r["question_id"]):
            continue
        runs = []
        body = re.sub(r"(?s)\x60{3}.*?\x60{3}", "\n", r["content"])
        for line in body.splitlines():
            if line.lstrip().startswith((">", "#", "![")):
                continue
            runs.extend(t for t in data.base.HAN.findall(line) if 6 <= len(t) <= 64)
        if len(runs) >= 8:
            by_author[data.key("author-v13", r["author_token"])].append(
                (r["created_time"], r["id"], r["question_id"], runs[:36]))

    rows, spans = [], []
    for author in sorted(by_author):
        days, questions = {}, set()
        for ts, _, question, runs in sorted(by_author[author]):
            day = ts // 86400
            if day not in days and question not in questions:
                days[day] = runs
                questions.add(question)
        dates = list(days)
        for pos in range(len(dates) - SESSIONS + 1):
            window = dates[pos:pos + SESSIONS]
            if window[-1] - window[0] >= 30:
                continue
            for session, day in enumerate(window):
                rows.extend((len(spans), session, text) for text in days[day])
            spans.append(window[-1] - window[0])
            break
        if len(spans) == AUTHORS:
            break
    return rows, spans


def historical():
    yield from data.historical_texts()
    yield from previous.history()
    for _, _, text in previous.sample():
        yield text


def cuts(rows, lengths):
    for (author, session, text), sizes in zip(rows, lengths, strict=True):
        start = 0
        for size in sizes:
            if start >= 4 and size <= 4:
                yield author, session, text, start, size
            start += size


def audit(rows, lengths):
    windows = [(a, s, text[i - 4:i + n]) for a, s, text, i, n in cuts(rows, lengths)]
    probes = rows + windows
    for name, (_, expected) in data.base.TRAIN_FILES.items():
        check(name, data.base.file_digest(data.base.TRAINING / "source" / name), expected)
    check("extra", data.base.file_digest(data.v4.EXTRA), data.v4.EXTRA_HASH)
    history = data.scan(probes, historical())
    print("History scanned", flush=True)
    train = data.scan(probes, data.training_texts())
    return [[h[0], t[0], t[1] & 1] for h, t in zip(history, train, strict=True)]


def boundaries(rows):
    with redirect_stdout(None):
        import thulac
        tokenizer = thulac.thulac(seg_only=True)
    lengths = []
    for _, _, text in rows:
        parts = [w for w, _ in tokenizer.cut(text)]
        if "".join(parts) != text or not all(parts):
            raise SystemExit("分词与原文不符")
        lengths.append(list(map(len, parts)))
    return lengths


def cached(name, expected, builder):
    path = WORK / (name + ".json")
    if path.is_file():
        check(name, data.base.file_digest(path), expected)
        return json.loads(path.read_bytes())
    value = builder()
    payload = json.dumps(value, separators=(",", ":")).encode()
    check(name, data.base.digest(payload), expected)
    path.write_bytes(payload)
    return value


def events(rows, lengths, marks, counts):
    from pypinyin import lazy_pinyin, Style
    seen, accepted = {}, set()
    for (author, _, text), (prior, known, _) in zip(rows, marks[:len(rows)], strict=True):
        if prior or known:
            counts["history_run" if prior else "train_run"] += 1
        elif text in seen and seen[text] != author:
            counts["other_author_run"] += 1
        else:
            seen[text] = author
            accepted.add((author, text))
            counts["accepted_run"] += 1
    stream = []
    windows = {}
    for (author, session, text, i, n), (prior, known, seen4) in zip(
            cuts(rows, lengths), marks[len(rows):], strict=True):
        if (author, text) not in accepted:
            continue
        if prior or known:
            counts["history_window" if prior else "train_window"] += 1
            continue
        context, target = text[max(0, i-48):i], text[i:i+n]
        window = context[-4:] + target
        if windows.setdefault(window, author) != author:
            counts["other_author_window"] += 1
            continue
        code = "".join(lazy_pinyin(target, style=Style.FIRST_LETTER))
        if not (len(code) == n and code.isascii() and code.isalpha()):
            raise SystemExit("首字母与词界不符")
        stream.append((author, session, context, target, code, not seen4))
    return stream


def prepare(fetch=False):
    WORK.mkdir(exist_ok=True, parents=True, mode=0o700)
    rows, spans = sample(fetch)
    check("rows", previous.digest(rows), ROWS)
    if len(spans) != AUTHORS:
        raise SystemExit("作者数量不符")
    counts = Counter(authors=len(spans), sessions=len(spans) * SESSIONS, runs=len(rows),
                     min_days=min(spans), max_days=max(spans))
    print(counts, flush=True)
    with TemporaryDirectory(dir=WORK) as tmp:
        for name in ("pypinyin.whl", "thulac.whl"):
            wheel = data.WORK / name
            check(name, data.base.file_digest(wheel), data.SOURCES[name][1])
            with ZipFile(wheel) as z:
                for member in z.namelist():
                    if member.startswith(name.split(".")[0] + "/"):
                        z.extract(member, tmp)
        sys.path.insert(0, tmp)
        try:
            lengths = cached("lengths", BOUNDS, lambda: boundaries(rows))
            marks = cached("audit", AUDIT, lambda: audit(rows, lengths))
            stream = events(rows, lengths, marks, counts)
        finally:
            sys.path.pop(0)
    check("tasks", previous.digest(stream), TASKS)
    counts["events"] = len(stream)
    counts["nonempty_sessions"] = len({(a, s) for a, s, *_ in stream})
    if counts["nonempty_sessions"] != counts["sessions"]:
        raise SystemExit("作者缺少会话")
    print(counts, flush=True)
    return stream, counts


if __name__ == "__main__":
    prepare("--fetch" in sys.argv)
