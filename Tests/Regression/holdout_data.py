"""Frozen external holdout. Public data stays in build/holdout."""
from collections import Counter, defaultdict
from contextlib import redirect_stdout
import io
from itertools import accumulate
import json
import re
import shutil
import sys
import tempfile
import urllib.request
from zipfile import ZipFile

import blind_data as prior


WORK = prior.ROOT / "build/holdout"
KD = "https://raw.githubusercontent.com/thu-coai/KdConv/653db76432de09a004ba708a68f8bbd5500e6bec/data/"
SOURCES = {
    "film.json": (KD + "film/test.json", "5ba2b79f9791bedbe5fe8a1bf5d7cbf277697743ee426ecd05459d9e28bcf21b"),
    "music.json": (KD + "music/test.json", "46f048c5db9dde45127cf6630b2fa06b685be369b71c5bc2dc3022d3f4bbad65"),
    "travel.json": (KD + "travel/test.json", "730426b0997b8375c8477c7e658c0ec645fced6ab8d546adda114b21cf30faac"),
    "risawoz.json": (
        "https://raw.githubusercontent.com/terryqj0107/RiSAWOZ/1e2d3be2b25a0540519db1664a172d85ddd62b29/RiSAWOZ-data/source-data.zip",
        "39aad40f53576c9ce0e100349b744f764ce0804544d085009a308e26326fcb4f"),
    "cfl.conllu": (
        "https://raw.githubusercontent.com/UniversalDependencies/UD_Chinese-CFL/9cb1724ff3f633efe8e5b59d8f577841cc12577d/zh_cfl-ud-test.conllu",
        "5eb666265585bc1cd1a04ea5ca2d94f2ddc6f00b782ae7dfe815e08504879923"),
    "pypinyin.whl": (
        "https://files.pythonhosted.org/packages/b9/7b/4cabc76fcc21c3c7d5c671d8783984d30ac9d3bb387c4ba784fca3cdfa3a/pypinyin-0.55.0-py2.py3-none-any.whl",
        "d53b1e8ad2cdb815fb2cb604ed3123372f5a28c6f447571244aca36fc62a286f"),
    "thulac.whl": prior.SOURCES["thulac.whl"],
}
OLD_MASK = "2507ec9a20c421772d340931b6c2cf9f0e3b4a9125486d5ef9d276f1fcc7f592"
LENGTHS = "be01babb07c38cb934ba430c532a2701c86f6d581a62025fa4d19c3d391914e3"
HAN = prior.HAN


def verify(fetch=False):
    WORK.mkdir(exist_ok=True, parents=True)
    for name, (url, expected) in SOURCES.items():
        path = WORK / name
        if not path.exists() and name == "thulac.whl" and (prior.WORK / name).is_file():
            shutil.copyfile(prior.WORK / name, path)
        if not path.exists() and fetch:
            with urllib.request.urlopen(url, timeout=180) as response:
                data = response.read()
            if name == "risawoz.json":
                with ZipFile(io.BytesIO(data)) as archive:
                    data = archive.read("source-data/all_test600_new.json")
            if prior.digest(data) != expected:
                raise SystemExit(f"{name} 下载文件不匹配")
            path.write_bytes(data)
        if prior.file_digest(path) != expected:
            raise SystemExit(f"{name} 未通过冻结哈希校验")
    for name, (_, expected) in prior.TRAIN_FILES.items():
        if prior.file_digest(prior.TRAINING / "source" / name) != expected:
            raise SystemExit(f"{name} 与预期训练流不符")


def cuts(tokens):
    """Only keep contiguous pure Han words with original word boundaries."""
    words = []
    for token in tokens + [""]:
        if HAN.fullmatch(token):
            words.append(token)
        elif words:
            yield "".join(words), tuple(map(len, words))
            words.clear()


def utterances():
    for domain in ("film", "music", "travel"):
        dialogs = json.loads((WORK / (domain + ".json")).read_bytes())
        for i, dialog in enumerate(dialogs):
            session = f"{domain}-{i}"
            for turn in dialog["messages"]:
                for run in HAN.findall(turn["message"]):
                    yield "kdconv", session, run, ()
    dialogs = json.loads((WORK / "risawoz.json").read_bytes())
    for i, dialog in enumerate(dialogs):
        session = f"risa-{i}"
        last = -1
        for turn in dialog["dialogue"]:
            current = int(turn["turn_id"])
            if current <= last:
                raise SystemExit("RiSAWOZ 时间顺序异常")
            last = current
            words = turn["segmented_user_utterance"]
            if isinstance(words, str):
                words = words.split()
            if "".join(words) != "".join(turn["user_utterance"].split()):
                raise SystemExit("RiSAWOZ 切词与原消息不一致")
            for run, spans in cuts(words):
                yield "risawoz", session, run, spans
    text = (WORK / "cfl.conllu").read_text(encoding="utf-8")
    for i, sentence in enumerate(text.strip().split("\n\n")):
        fields = [line.split("\t") for line in sentence.splitlines()]
        for run, spans in cuts([v[1] for v in fields if v[0].isdigit()]):
            yield "cfl", f"sentence-{i}", run, spans


def fragments():
    seen = set()
    rows, counts = [], Counter()
    for src, unit, text, sizes in utterances():
        counts[src, "runs"] += 1
        if not 6 <= len(text) <= 64:
            continue
        counts[src, "length"] += 1
        if text in seen:
            continue
        seen.add(text)
        rows.append((src, unit, unit, text, sizes))
        counts[src, "unique"] += 1
    return rows, counts


def cached(name, expected, build):
    path = WORK / name
    if path.exists() and prior.file_digest(path) == expected:
        return json.loads(path.read_bytes())
    data = json.dumps(build(), separators=(",", ":")).encode("ascii")
    if prior.digest(data) != expected:
        raise SystemExit(f"{name} 和冻结结果不一致")
    path.write_bytes(data)
    return json.loads(data)


def boundaries(rows):
    with tempfile.TemporaryDirectory(dir=WORK) as tmp, ZipFile(WORK / "thulac.whl") as archive:
        for name in archive.namelist():
            if name.startswith("thulac/"):
                archive.extract(name, tmp)
        sys.path.insert(0, tmp)
        with redirect_stdout(None):
            import thulac
            segment = thulac.thulac(seg_only=True)
        lengths = []
        for _, _, _, text, sizes in rows:
            if not sizes:
                words = [token for token, _ in segment.cut(text)]
                if "".join(words) != text:
                    raise SystemExit("THULAC 改变原文，停止")
                sizes = tuple(map(len, words))
            lengths.append(sizes)
        return lengths


# Zero-based indices of exact whole-run intersections with the preceding suite.
# Rebuild using sorted(i for i, row in enumerate(rows) if row[3] in old_texts),
# where old_texts = {row[3] for row in prior.utterances()}. No old case is used.
PRIOR = {
    1796, 8423, 8494, 8598, 8643, 8734, 8811, 9064, 9105, 9136, 9224, 9361, 9366,
    9403, 9508, 9628, 9637, 9710, 9917, 9957, 10197, 10237, 10251, 10309, 10316,
    10320, 10395, 10465, 10513, 10550, 10631, 10737, 11147, 11157, 11230, 11255,
    11268, 11386, 11425, 11533, 11561, 11622, 11664, 11696, 11733, 11761, 11852,
    11906, 11936, 11938, 11945, 11984, 11986, 12025, 12072, 12088, 12107, 12117,
    12167, 12222, 12232, 12339, 12686, 12731, 12848, 13029, 13246, 13250, 13356,
    13518, 13790, 13924, 14293, 14391, 14438, 14660, 14943, 15215, 15999, 16059,
}
EXTRA = prior.ROOT / "build/v4/input/zh.txt"
EXTRA_HASH = "f1e667b167fca92370ffde7d3c2a03830b32413bba1ebcec20d7ad5cf718b7f0"
NEW_MASK = "2b1668c8ef4721a7964f0903f7972c1b3f2a3c2027fe62e783ed8d067242f02b"


def scan_extra(rows):
    full = {r[3] for r in rows}
    needed = {t[i:i + 4] for t in full for i in range(len(t) - 4)}
    matched, seen = set(), set()
    with EXTRA.open(encoding="utf-8") as stream:
        for line in stream:
            text = line.rstrip("\r\n")
            if not HAN.fullmatch(text):
                raise SystemExit("附加训练流应为每行一个连续汉字段")
            if text in full:
                matched.add(text)
            for i in range(len(text) - 3):
                quad = text[i:i + 4]
                if quad in needed:
                    seen.add(quad)
    return [[int(t in matched), sum(1 << i for i in range(len(t) - 4) if t[i:i + 4] in seen)]
            for _, _, _, t, _ in rows]


def key(*parts):
    return prior.digest("\0".join(str(i) for i in ("keyboard-holdout-1", *parts)).encode("utf-8"))


def static_tasks(text, spans):
    labels = defaultdict(list)
    if spans[-1][0] >= 4:
        labels[spans[-1]].append("tail-word")
        if spans[-1][1] - spans[-1][0] >= 2:
            labels[spans[-1]].append("tail-multi")
    labels[len(text) - 2, len(text)].append("tail-raw2")
    inside = [(i, j) for i, j in spans if i >= 4 and j + 2 <= len(text)]
    for name, allowed in (("mid-word", inside), ("mid-two", [p for p in inside if p[1] - p[0] == 2])):
        if allowed:
            chosen = min(allowed, key=lambda span: key(name, text, *span))
            labels[chosen].append(name)
    return labels


def generate(rows, lengths, old, new, counts, initials):
    static, replay, codes = [], [], []
    if not len(rows) == len(lengths) == len(old) == len(new):
        raise SystemExit("排重表或词界数量不正确")
    sessions = {r[1] for r in rows if r[0] == "risawoz"}
    held = set(sorted(sessions, key=lambda x: key("replay", x))[:300])
    for idx, ((source, unit, session, text, _), sizes) in enumerate(zip(rows, lengths)):
        if idx in PRIOR:
            counts[source, "previous"] += 1
            continue
        if old[idx][0] or new[idx][0]:
            counts[source, "training"] += 1
            continue
        personal = session in held
        counts[source, "replay" if personal else "static"] += 1
        offsets = [0, *accumulate(sizes)]
        if offsets[-1] != len(text) or min(sizes) < 1:
            raise SystemExit("无效词界")
        spans = list(zip(offsets, offsets[1:]))
        mask = old[idx][1] | new[idx][1]

        def event(a, b, labels):
            return prior.Event(source, unit, session, text[:a], text[a:b],
                               not (mask & (1 << (a - 4))), tuple(labels))

        if personal:
            replay.extend(event(a, b, ["all"]) for a, b in spans if a >= 4)
            continue
        for (a, b), labels in static_tasks(text, spans).items():
            static.append(event(a, b, labels))
        for size in (2, 3, 4):
            eligible = [(a, b) for a, b in spans if a >= 4 and b - a == size]
            if not eligible:
                continue
            a, b = min(eligible, key=lambda span: key("initials", text, *span))
            code = initials(text[a:b])
            if not re.fullmatch("[a-z]{%d}" % size, code):
                counts[source, "unreadable"] += 1
                continue
            codes.append((event(a, b, ["all", f"len{size}"]), code))
    return static, replay, codes


def prepare(fetch):
    verify(fetch)
    rows, counts = fragments()
    lengths = cached("boundaries.json", LENGTHS, lambda: boundaries(rows))
    old = cached("old-mask.json", OLD_MASK, lambda: prior.scan(rows))
    if prior.file_digest(EXTRA) != EXTRA_HASH:
        raise SystemExit("附加训练流不匹配")
    new = cached("new-mask.json", NEW_MASK, lambda: scan_extra(rows))
    with tempfile.TemporaryDirectory(dir=WORK) as tmp, ZipFile(WORK / "pypinyin.whl") as archive:
        for name in archive.namelist():
            if name.startswith("pypinyin/"):
                archive.extract(name, tmp)
        sys.path.insert(0, tmp)
        from pypinyin import lazy_pinyin, Style

        def initials(word):
            return "".join(lazy_pinyin(word, style=Style.FIRST_LETTER))

        tasks = generate(rows, lengths, old, new, counts, initials)
    return tasks, counts
