"""Add specialist terms and place names without retraining base frequencies."""

import json
from pathlib import Path
from typing import Callable, Iterator

Source = Callable[[str, str], str]
THUOCL = "thunlp/THUOCL/a30ce79d895d01ab5132a5c74c29703ff7efb4cc/data"
CLDR = ("unicode-org/cldr-json/4d06be52b51bb2f75688d0abe55c52a66afed790/"
        "cldr-json/cldr-localenames-full/main/zh")
DISTRICTS = "modood/Administrative-divisions-of-China/c49d495b40ac73eb1a66f6eeae5f8fd10696f035/dist"

# Document frequency is local to the CSDN or Sina corpus. Avoid short fragments
# (notably personal names in the medical list) and rare blog-specific phrases.
# Field name, minimum document count, minimum length, SHA-256
FIELDS = (
    ("IT", 400, 3, "e8cd42c9f5559735fa3bfb91515cbe051f991efd4a803038a1d5c0da85af3526"),
    ("caijing", 100, 3, "68e63d2009e59c6f388eeaa789d19b6a681657de3e8e56cc3479b21cd8548542"),
    ("chengyu", 21, 4, "c339d5d6e37d4f8ecdcb82f2a02b7fdfc66796f0a5215155f2aff8a77e89a7eb"),
    ("medical", 50, 4, "a01f39f1677af0b6a620bbc68bf293e8e436f06248b74adb625cd61d9ad7bbcd"),
)

# Context-sensitive readings that cannot be inferred from a short prefix.
READINGS = {
    "信号传输": "xin hao chuan shu",
    "删除行": "shan chu hang", "添加行": "tian jia hang", "行转列": "hang zhuan lie",
    "行缓冲": "hang huan chong", "行地址": "hang di zhi", "行编辑": "hang bian ji",
    "行扫描": "hang sao miao",
    "多行": "duo hang", "单行": "dan hang", "首行": "shou hang",
    "多重": "duo chong", "重入": "chong ru", "重放": "chong fang",
    "二重": "er chong", "反调试": "fan tiao shi", "调优": "tiao you",
    "里急后重": "li ji hou zhong", "礼轻情意重": "li qing qing yi zhong",
    "出血性": "chu xue xing", "放血": "fang xue", "恶寒": "wu han",
    "还珠": "huan zhu", "还一报": "huan yi bao", "一着不慎": "yi zhao bu shen",
    "三省": "san xing", "一物降一物": "yi wu xiang yi wu", "仇深似海": "chou shen si hai",
    "草长": "cao zhang", "此风不可长": "ci feng bu ke zhang", "三十六行": "san shi liu hang",
    "先得": "xian dei", "还房贷": "huan fang dai", "睡不着觉": "shui bu zhao jiao",
    "长上下文": "chang shang xia wen", "幸运咖": "xing yun ka",
    "马都拉语": "ma du la yu", "什": "shi", "都": "du", "蚌山区": "beng shan qu",
    "龙圩区": "long xu qu",
    "召陵区": "shao ling qu", "六合区": "lu he qu", "吴堡县": "wu bu xian",
}


def terms(source: Source) -> Iterator[tuple[str, int]]:
    for field, minimum, length, checksum in FIELDS:
        for line in source(f"{THUOCL}/THUOCL_{field}.txt", checksum).splitlines():
            word, count = line.split("\t")
            word, df = word.strip(), int(count)
            if len(word) < length or df < minimum:
                continue
            # Limit mixed initials (threshold 30) and prefix completions
            # (threshold 100) to frequent software terms.
            if field == "IT" and df >= 2000:
                yield word, min(180, 30 + df // 200)
            else:
                yield word, min(28, 4 + df.bit_length())

    for key, checksum in (
        ("languages", "c38a6432f03549aa933674bba9880e3bae890135922231775818ae5cbe7b3ee3"),
        ("territories", "18f1426f1e8981a671517a4857a8d4e56060909906c4cfd9b9a43a8a18b9ab6f"),
    ):
        names = json.loads(source(f"{CLDR}/{key}.json", checksum))
        for identifier, word in names["main"]["zh"]["localeDisplayNames"][key].items():
            if identifier not in {"XA", "XB", "ZZ", "und", "zxx"}:
                yield word, 6


def merge(entries: dict[tuple[str, str], int], source: Source) -> None:
    # Freeze the original vocabulary before inferring pronunciations. Longest
    # matching compounds preserve readings like 银行 vs. 执行 at word boundaries.
    readings = {}
    best = {}
    for (code, word), weight in entries.items():
        if weight > readings.get(word, (0, ""))[0]:
            readings[word] = (weight, code)
        raw = code.replace(" ", "")
        best[raw] = max(weight, best.get(raw, 0))

    def spell(word: str) -> str:
        result = []
        start = 0
        while start < len(word):
            for end in range(len(word), start, -1):
                part = word[start:end]
                if part in READINGS or part in readings:
                    result.append(READINGS.get(part) or readings[part][1])
                    start = end
                    break
            else:
                raise ValueError(f"No reading for {word!r}")
        return " ".join(result)

    def add(word: str, weight: int, code: str = "", *, curated: bool = False) -> None:
        if word in readings or not 2 <= len(word) <= 10 or not all(c in readings for c in word):
            return
        code = code or spell(word)
        # Preserve exact homophones, even across syllable boundaries. For
        # curated usage, prefer a modern word over a rare base match (e.g.
        # 算力 vs. 酸李), keeping its weight below the mixed-initial threshold.
        ceiling = best.get(code.replace(" ", ""))
        if ceiling is not None:
            weight = min(weight, 29 if curated and ceiling < 29 else ceiling // 2)
        if weight:
            key = code, word
            entries[key] = max(weight, entries.get(key, 0))

    for word, weight in terms(source):
        add(word, weight)

    cities = json.loads(source(
        f"{DISTRICTS}/cities.json", "3f569aaa0bfbeba72f1597657511c64f54107baae71710fef7146f390a41af32"))
    areas = json.loads(source(
        f"{DISTRICTS}/areas.json", "fbe1575eecba4ffd4d50c3d2d6887bd873ceca6a203fb2d66698b5007826b6b6"))
    parents = {city["code"]: city["name"] for city in cities if city["name"].endswith("市")}
    parents.update({"1101": "北京市", "1201": "天津市", "3101": "上海市", "5001": "重庆市"})
    for city in parents.values():
        add(city, 18)
    for area in areas:
        name = area["name"]
        if not 3 <= len(name) <= 5 or not name.endswith(("区", "县", "市", "旗")):
            continue
        add(name, 12)
        city = parents.get(area["cityCode"])
        if city and name.endswith("区") and name != "市辖区" and not name.startswith(city[:-1]):
            add(city + name, 7, spell(city) + " " + spell(name))

    for line in Path(__file__).with_name("contemporary.txt").read_text(encoding="utf-8").splitlines():
        if not line or line.startswith("#"):
            continue
        for word in line.split():
            if not 2 <= len(word) <= 10 or not all(c in readings for c in word):
                raise ValueError(f"Invalid contemporary term: {word}")
            add(word, 220 if len(word) > 2 else 68, curated=True)
