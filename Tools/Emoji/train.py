"""Build the offline Emoji search table and train its character association model.

Run from any directory. No user input, network or third-party packages required.
"""
import argparse
from collections import Counter, defaultdict
import math
from pathlib import Path
import struct
import unicodedata

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "Data/Emoji"
TARGET = ROOT / "Sources/KeyboardPinyin/Resources/emoji.kbi"

# Broad CLDR descriptors and frequent Chinese function words belong in the
# explicit search results. They are poor evidence for displacing a text choice.
WEAK = set("""今天 明天 现在 时候 自己 可以 没有 什么 怎么 这个 那个 他们 我们 你们 一个 一些 需要
工作 事情 时间 使用 提供 文档 内容 信息 选择 输入 语言 数据 知道 因为 问题 感觉 可能 一起
正在 出现 包括 其他 其他人 不同 方向 里面 之前 之后 上面 下面 国家 地区 东西 看到 表示
动作 表情 人物 男人 女人 男性 女性 颜色 形状 标志 符号 图标 方式 功能 按钮 进行
服务 基本 两个 简单 中心 身体 充满 回答 答案 自然 科学 只是 作为 见到 攻击 大小 要是 怎么样""".split())
STOP = set("的了呢吗个是在有我你他她它我们这那一也都还就要好太很真想不没和到会来上去里下又啊呀")

def normalize(text):
    text = unicodedata.normalize("NFKC", text).lower()
    return "".join(c for c in text if c.isalnum())

def grams(text):
    return ({c for c in text if c not in STOP}
            | {text[i:i+2] for i in range(len(text)-1) if not set(text[i:i+2]) <= STOP})

def features(examples):
    """Inverted, quantized class weights for 1- and 2-character features.

    Each label learns a sparse centroid from its aliases. Use log-attenuated
    term frequency, inverse label frequency and a penalty for diffuse labels.
    Only retain the strongest eight associations per feature.
    """
    counts = defaultdict(Counter)
    mass = Counter()
    for (word, label), weight in sorted(examples.items()):
        for gram in grams(word):
            counts[gram][label] += weight
        mass[label] += weight
    for gram, labels in sorted(counts.items()):
        if len(labels) > 48:
            continue
        idf = math.log((1 + len(mass)) / (1 + len(labels)))
        scale = (13 if len(gram) == 2 else 6) * idf
        weights = [(int(scale * math.log1p(count) / math.log(2 + mass[label])),
                    label) for label, count in labels.items()]
        yield "~" + gram, [(i, min(255, score)) for score, i in
                          sorted(weights, key=lambda item: (-item[0], item[1]))[:8] if score >= 6]

def compile_rows():
    rows = [line.split("\t") for line in (SOURCE / "unicode.tsv").read_text().splitlines()]
    glyphs = {row[0]: i for i, row in enumerate(rows)}
    if len(glyphs) != len(rows) or len(rows) != 3972:
        raise ValueError("Expected the complete, unique Unicode Emoji 18.0 repertoire")
    names = {row[0]: row[2] for row in rows}
    choices = defaultdict(dict)
    examples = {}
    direct = {}
    literals = set()
    names_by_key = defaultdict(set)
    # A name like 钥匙 (yaoshi) shares its spelling with the much more
    # frequent 要是. Allow the decoded text to decide on these input codes.
    common = {}
    with (ROOT / "Data/pinyin.tsv").open(encoding="utf-8") as source:
        for line in source:
            if line.startswith("#"):
                continue
            spelling, word, frequency = line.rstrip("\n").split("\t")
            if int(frequency) < 3000:
                break
            common.setdefault(spelling.replace(" ", ""), word)
    frequent = set(common.values())
    def add(key, i, priority):
        if key and len(key.encode()) <= 240:
            choices[key][i] = max(choices[key].get(i, 0), priority)
    def train(word, i, importance):
        if (2 <= len(word) <= 12 and word not in WEAK
                and all("\u3400" <= c <= "\u9fff" for c in word)):
            examples[word, i] = max(importance, examples.get((word, i), 0))

    for i, (glyph, group, zh, en, chinese, english, pinyin) in enumerate(rows):
        variant = group == "Component" or any("🏻" <= c <= "🏿" for c in glyph)
        for aliases, primary, priority in [(chinese, zh, 68), (english, en, 65), (pinyin, pinyin.split("|")[0], 56)]:
            for alias in [primary, *aliases.split("|")]:
                key = normalize(alias)
                if not key:
                    continue
                exact = alias == primary
                value = priority + (20 if exact else 0)
                if exact:
                    names_by_key[key].add(i)
                if priority == 65 and exact:
                    literals.add(key)
                if group == "Flags" and zh.startswith("旗: "):
                    value = 100
                    if priority == 65:
                        literals.add(key)
                if variant and not exact:
                    value -= 35
                add(key, i, value)
                if not variant and group not in ("Flags", "Symbols"):
                    train(key, i, 2 if exact else 1)

    for n, line in enumerate((SOURCE / "modern.tsv").read_text().splitlines(), 1):
        level, words, spellings, symbols = line.split("\t")
        ids = list(dict.fromkeys(glyphs[symbol] for symbol in symbols.split()))
        if not ids or level not in ("0", "1", "2"):
            raise ValueError(f"Invalid modern.tsv row {n}")
        for value in (words + "|" + spellings).split("|"):
            key = normalize(value)
            if not key:
                continue
            literal = key.isascii() and value in words.split("|")
            if literal:
                literals.add(key)
            else:
                literals.discard(key)
            strength = min(int(level), len(ids))
            if key in common and not literal and common[key] not in words.split("|") and key not in {"mao", "gou", "xiao"}:
                strength = 0
            if key in direct:
                raise ValueError(f"Duplicate normalized alias {key!r} at modern.tsv:{n}")
            direct[key] = strength
            for rank, i in enumerate(ids):
                add(key, i, (230 if literal else 200) - 10 * rank + int(level))
                if level != "0" and rank < 4:
                    train(key, i, 10 if rank == 0 else 4)

    # Code completion is confined to explicit browsing. Index bounded prefixes
    # for live filtering while the user is still typing a long name.
    for key, labels in list(choices.items()):
        if key.isascii():
            for size in range(2, min(len(key), 13)):
                prefix = "^" + key[:size]
                if len(choices[prefix]) > 200:
                    continue
                for i, score in labels.items():
                    add(prefix, i, max(1, score - min(30, len(key) - size)))
    rows = {}
    for key, scores in choices.items():
        # Reserve headroom for homophones of official names when a broad
        # chat intent contributes many secondary related symbols.
        exact = names_by_key.get(key, ())
        def order(item):
            label, weight = item
            return (-max(weight, 165 if label in exact else 0), -weight, label)
        items = sorted(scores.items(), key=order)[:32]
        strength = direct.get(key, 0)
        if key not in direct and not key.startswith("^") and key not in WEAK:
            score = items[0][1]
            if key.isascii():
                # Bare short pinyin is too ambiguous without Hanzi evidence.
                strength = int(key not in common and score >= 65 and len(key) >= (4 if score >= 85 else 6))
            elif score >= 85 or (score >= 65 and len(key) > 1 and key not in frequent):
                strength = 1
        # Store ranking policy separately from the weights. The low two bits
        # are the display budget. Bits 2 and 3 mark curated and literal keys.
        policy = strength | (4 if key in direct else 0) | (8 if key in literals else 0)
        rows[key] = (policy, items)
    for key, items in features(examples):
        if items:
            rows[key] = (0, items)
    print(f"{len(glyphs)} glyphs, {len(choices)} lookups, {len(examples)} labeled pairs, "
          f"{len(rows) - len(choices)} learned features")
    return names, rows

def encode(names, rows):
    # Lexicon.step, linear probing, exact byte comparison on every hit.
    slots = 1 << (len(rows) * 2).bit_length()
    data = bytearray(16 + slots * 4)
    for glyph, name in names.items():
        for field in (glyph, name):
            encoded = field.encode()
            data.append(len(encoded))
            data.extend(encoded)
    for word, (policy, items) in sorted(rows.items()):
        key = word.encode()
        slot = 14695981039346656037
        for byte in key:
            slot = ((slot ^ byte) * 1099511628211) & (slots - 1)
        while struct.unpack_from("<I", data, 16 + 4 * slot)[0]:
            slot = (slot + 1) & (slots - 1)
        struct.pack_into("<I", data, 16 + 4 * slot, len(data))
        data.extend((len(key), policy, len(items)))
        data.extend(key)
        for i, weight in items:
            data.extend(struct.pack("<HB", i, weight))
    struct.pack_into("<4sIII", data, 0, b"EMJ1", slots, len(names), len(data))
    return data

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="Verify the committed artifact without modifying it")
    model = encode(*compile_rows())
    if parser.parse_args().check:
        if model != TARGET.read_bytes():
            raise SystemExit("Stale Emoji model. Run python3 Tools/Emoji/train.py")
    else:
        TARGET.parent.mkdir(parents=True, exist_ok=True)
        TARGET.write_bytes(model)
    print(f"{len(model):,} bytes")
