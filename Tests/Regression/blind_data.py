"""Fixed public evaluation data. Only --fetch downloads any files."""
from collections import Counter
from contextlib import redirect_stdout
import gzip
import hashlib
import json
from pathlib import Path
import re
import sys
import tempfile
from typing import NamedTuple
import urllib.request
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[2]
WORK = ROOT / "build/blind"
TRAINING = ROOT / "build/association"
sys.path.insert(0, str(ROOT / "Tools/Language"))
from corpus import SOURCES as TRAIN_FILES


SOURCES = {
    "spoken.zip": (
        "https://codeload.github.com/blculyn/The-spoken-L1-corpus/zip/7eaf1b14a0fd5cfdfaa7d4bca760906614891d33",
        "69040c9bd3ad11d370b38b403e8e039c38b71ba57ae49941cb5e35080282c804"),
    "crosswoz.zip": (
        "https://raw.githubusercontent.com/thu-coai/CrossWOZ/df82c9fdff91b9b130f2d6b89110d3870ba6260e/data/crosswoz/test.json.zip",
        "e57703894995211bba8638f130dc7df81e8992b71f3c05c10022ad23d6ca5310"),
    "gsdsimp.conllu": (
        "https://raw.githubusercontent.com/UniversalDependencies/UD_Chinese-GSDSimp/b79a1c2f7ba7f9b264808d91c6886a67b7f847a3/zh_gsdsimp-ud-test.conllu",
        "5af5c5b74afb334f2d4f6e95e32764a22569c809726edaa2be59761616452f0b"),
    "thulac.whl": (
        "https://files.pythonhosted.org/packages/7c/d1/1529cba069658689b8d9fb90205e0a8d1ff41a507fb9c458e17aa8217cdf/thulac-0.2.2-py3-none-any.whl",
        "642503118cb08afdd3ed0b0e5d0a8d1305185b7b2fd7fececee27b204a586320")
}
LEXICON = TRAINING / "baseline/pinyin.tsv"
LEXICON_HASH = "4692dc734c699a2e59fea08001836aab7273ab74c005b1d2d800007541b69e33"
OVERLAP_HASH = "9ded1fe294c621ba72316ee15114668822d92f7c8ee1e5e0defe9da0510bd4de"
BOUNDARIES_HASH = "e83d84248a4f9ce8dd9a3fef7abce33dcaad5db4ae93af2048dbcc0498bec209"
HAN = re.compile("[一-鿿]+")
MIN_LEN, MAX_LEN = 6, 64


class Event(NamedTuple):
    source: str
    unit: str
    session: str
    context: str
    target: str
    unseen: bool
    labels: tuple


def digest(data):
    return hashlib.sha256(data).hexdigest()


def file_digest(path):
    h = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def verify(fetch=False):
    WORK.mkdir(parents=True, exist_ok=True)
    for name, (url, expected) in SOURCES.items():
        path = WORK / name
        if not path.exists() and fetch:
            with urllib.request.urlopen(url, timeout=180) as stream:
                data = stream.read()
            if digest(data) != expected:
                raise SystemExit(f"{name} 下载校验失败")
            path.write_bytes(data)
        if not path.is_file():
            raise SystemExit(f"缺少 {name}，使用 --fetch 获取评测资源")
        if file_digest(path) != expected:
            raise SystemExit(f"{name} 与冻结版本不符")
    for name, (_, expected) in TRAIN_FILES.items():
        if file_digest(TRAINING / "source" / name) != expected:
            raise SystemExit(f"训练输入 {name} 与冻结版本不符")
    if file_digest(LEXICON) != LEXICON_HASH:
        raise SystemExit("旧口径评测词表与冻结版本不符")


def utterances():
    """Return source, cluster, within-session profile, text and known word lengths."""
    with ZipFile(WORK / "spoken.zip") as archive:
        names = sorted(n for n in archive.namelist() if "/Transcripts of L1 speech/" in n and n.endswith(".txt"))
        for name in names:
            session = Path(name).stem
            for line in archive.read(name).decode("utf-8-sig").splitlines():
                for text in HAN.findall(line):
                    yield "spoken", session.split("-")[0], session, text, ()
    with ZipFile(WORK / "crosswoz.zip") as archive:
        sessions = json.loads(archive.read("test.json"))
        for session, chat in sessions.items():
            # Anonymous worker numbers allow clustering repeated participants.
            worker = str(chat["sys-usr"][1])
            for turn in chat["messages"]:
                if turn["role"] != "usr":
                    continue
                for text in HAN.findall(turn["content"]):
                    yield "crosswoz", worker, session, text, ()
    raw = (WORK / "gsdsimp.conllu").read_text(encoding="utf-8")
    for i, sentence in enumerate(raw.strip().split("\n\n")):
        tokens = [line.split("\t")[1] for line in sentence.splitlines() if line.split("\t")[0].isdigit()]
        words = []
        for token in tokens + [""]:
            if HAN.fullmatch(token):
                words.append(token)
            elif words:
                yield "gsd", str(i), str(i), "".join(words), tuple(map(len, words))
                words = []


def fragments():
    seen = set()
    rows = []
    counts = Counter()
    for source, unit, session, text, lengths in utterances():
        counts[source, "total"] += 1
        if not MIN_LEN <= len(text) <= MAX_LEN:
            continue
        counts[source, "length"] += 1
        if text in seen:
            continue
        seen.add(text)
        rows.append((source, unit, session, text, lengths))
        counts[source, "unique"] += 1
    return rows, counts


def cache(name, expected, build):
    path = WORK / name
    if path.is_file() and file_digest(path) == expected:
        return json.loads(path.read_bytes())
    data = json.dumps(build(), separators=(",", ":")).encode("ascii")
    if expected and digest(data) != expected:
        raise SystemExit(f"{name} 重建结果与冻结版本不符")
    path.write_bytes(data)
    return json.loads(data)


def scan(rows):
    """A match can occur anywhere in a raw run, regardless of model pruning."""
    full = {r[3] for r in rows}
    windows = {t[i:i+4] for t in full for i in range(len(t)-4)}
    matched, seen = set(), set()
    for name in TRAIN_FILES:
        opener = gzip.open if name.endswith(".gz") else open
        with opener(TRAINING / "source" / name, "rt", encoding="utf-8") as stream:
            for line in stream:
                for span in HAN.findall(line.replace(" ", "")):
                    if span in full:
                        matched.add(span)
                    for i in range(len(span)-3):
                        quad = span[i:i+4]
                        if quad in windows:
                            seen.add(quad)
    # Cache a flag per span and one bit per possible context length, never text.
    return [[int(t in matched), sum(1 << i for i in range(len(t)-4) if t[i:i+4] in seen)]
            for _, _, _, t, _ in rows]


def boundaries(rows):
    with tempfile.TemporaryDirectory(dir=WORK) as path, ZipFile(WORK / "thulac.whl") as archive:
        if file_digest(WORK / "thulac.whl") != SOURCES["thulac.whl"][1]:
            raise SystemExit("分词工具校验失败")
        for name in archive.namelist():
            if name.startswith("thulac/"):
                archive.extract(name, path)
        sys.path.insert(0, path)
        with redirect_stdout(None):
            import thulac
            tokenizer = thulac.thulac(seg_only=True)
        result = []
        for _, _, _, text, lengths in rows:
            if not lengths:
                words = [word for word, _ in tokenizer.cut(text)]
                if "".join(words) != text:
                    raise SystemExit("分词未保留原文字，请检查资源版本")
                lengths = tuple(map(len, words))
            result.append(lengths)
        return result


def legacy_words():
    """Only used for the separately labelled old two-character metric."""
    words = set()
    with LEXICON.open(encoding="utf-8") as stream:
        for line in stream:
            if not line.strip() or line.startswith("#"):
                continue
            code, word, _ = line.rstrip("\n").split("\t")
            if len(word) == len(code.split()) == 2 and re.fullmatch("[a-z ]+", code):
                words.add(word)
    return words


def order(*parts):
    key = "\0".join(str(p) for p in ("keyboard-blind-v1", *parts))
    return digest(key.encode("utf-8"))


def split_units(rows):
    """Keep participants disjoint across the static and chronological tasks."""
    personal = set()
    for source, count in (("spoken", 9), ("crosswoz", 20)):
        people = {u for s, u, _, _, _ in rows if s == source}
        chosen = sorted(people, key=lambda u: order("person", source, u))[:count]
        personal.update((source, u) for u in chosen)
    return personal


def static_labels(text, spans, lexicon):
    """One query at a position can contribute to several separate metrics."""
    targets = {}
    def include(span, group):
        if span[0] >= 4:
            targets.setdefault(span, []).append(group)

    include(spans[-1], "tail-word")
    if spans[-1][1] - spans[-1][0] >= 2:
        include(spans[-1], "tail-multi")
    suffix = (len(text) - 2, len(text))
    include(suffix, "tail-raw2")
    if text[-2:] in lexicon:
        include(suffix, "tail-legacy2")
    inside = [(a, b) for a, b in spans if a >= 4 and b + 2 <= len(text)]
    if inside:
        chosen = min(inside, key=lambda span: order("mid", text, *span))
        include(chosen, "mid-word")
    pairs = [(a, b) for a, b in inside if b - a == 2]
    if pairs:
        include(min(pairs, key=lambda span: order("mid2", text, *span)), "mid-two")
    return targets


def generate(rows, overlaps, lengths, counts):
    from itertools import accumulate
    if not len(rows) == len(overlaps) == len(lengths):
        raise SystemExit("分词、排重与语料规模不一致")
    personal = split_units(rows)
    lexicon = legacy_words()
    static, replay = [], []
    for row, (duplicate, mask), sizes in zip(rows, overlaps, lengths):
        source, unit, session, text, _ = row
        if duplicate:
            counts[source, "excluded"] += 1
            continue
        offsets = [0, *accumulate(sizes)]
        if offsets[-1] != len(text) or min(sizes) < 1:
            raise SystemExit("无效分词边界")
        spans = list(zip(offsets, offsets[1:]))
        is_replay = (source, unit) in personal
        counts[source, "personal" if is_replay else "static"] += 1
        if is_replay:
            targets = {span: ["all"] for span in spans if span[0] >= 4}
        else:
            targets = static_labels(text, spans, lexicon)
        for (a, b), labels in targets.items():
            event = Event(source, unit, source + "-" + session, text[:a], text[a:b],
                          not (mask & (1 << (a - 4))), tuple(labels))
            (replay if is_replay else static).append(event)
    return static, replay
