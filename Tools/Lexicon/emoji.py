#!/usr/bin/env python3
"""Build the ordered RGI palette and its search vocabulary. See THIRD_PARTY_NOTICES.md."""

import hashlib
import json
import sys
from pathlib import Path
from typing import Optional
from urllib.request import urlopen

DATA = Path(__file__).resolve().parents[2] / "Data"
EMOJI = "https://www.unicode.org/Public/18.0.0/emoji/emoji-test.txt"
CLDR = ("https://raw.githubusercontent.com/unicode-org/cldr-json/"
        "72ac80309c11b63a0a67f64211ac10274fa49bf7/cldr-json")
CHECKSUMS = {
    "emoji-test.txt": "8f3735cda1f92a779d78af67cf86066bb1f07143dc22f2ac29394d9bc57ab21a",
    "zh-annotations.json": "7d49968f977021fefe6ceea2613e0313de5ea416d8f3c0a8fe3032c9b7f2ebfb",
    "zh-annotationsDerived.json": "1b86f6dd0b295e64efddaf6028151b6c5c95616b8c98c15f5727cff2b2429d48",
    "zh-Hant-annotations.json": "38d8fc6cf4589cb55d24b0aa8becea2023ab83f3836b4c7a94ec8cacc66123e5",
    "zh-Hant-annotationsDerived.json": "57c0deca0cd81c4551c0724c586539a6d6f5c8dfcc61f4d798197ffc868a9551",
    "en-annotations.json": "6b6b6e0e5f211bc31cf3fa39f385d80dea6cd19ee19bbc6db9071fce3ae5d360",
    "en-annotationsDerived.json": "7aad034f689cb6553f8d7366bfee8c4ea2818c7776907bc5118aab575223dea3",
}

# Short forms for names that are mainly used in their long form by CLDR.
FLAG_ALIASES = {
    "ae": (["阿联酋", "阿聯酋"], ["uae"]),
    "cn": (["五星红旗", "五星紅旗", "中国国旗", "中國國旗"], ["prc"]),
    "gb": (["英国国旗", "英國國旗", "米字旗"], ["uk", "britain", "great britain"]),
    "hk": (["香港", "中国香港", "香港区旗", "香港區旗"], ["hong kong"]),
    "jp": (["日本国旗", "日本國旗", "日之丸"], []),
    "mo": (["澳门", "澳門", "中国澳门", "澳门区旗", "澳門區旗"], ["macau", "macao"]),
    "us": (["星条旗", "星條旗", "美国国旗", "美國國旗"], ["usa", "america"]),
}


def source(name: str, url: str, directory: Optional[Path]) -> str:
    if directory is None:
        with urlopen(url, timeout=90) as response:
            raw = response.read()
    else:
        raw = (directory / name).read_bytes()
    if hashlib.sha256(raw).hexdigest() != CHECKSUMS[name]:
        raise ValueError(f"Unexpected checksum for {name}")
    return raw.decode("utf-8")


def annotations(lang: str, directory: Optional[Path]) -> dict:
    result = {}
    for subdir, kind in (("annotations", "annotations"), ("annotations-derived", "annotationsDerived")):
        url = f"{CLDR}/cldr-{subdir}-full/{kind}/{lang}/annotations.json"
        raw = source(f"{lang}-{kind}.json", url, directory)
        result.update(json.loads(raw)[kind]["annotations"])
    return result


def repertoire(directory: Optional[Path]) -> list[tuple[str, str, str]]:
    raw = source("emoji-test.txt", EMOJI, directory)
    group = ""
    rows = []
    normalized = set()
    variants = set()
    counts = {"fully-qualified": 0, "component": 0}
    for line in raw.splitlines():
        if line.startswith("# group: "):
            group = line.removeprefix("# group: ")
        if not line or line.startswith("#"):
            continue
        codes, info = line.split("#", 1)
        points, status = codes.split(";")
        status = status.strip()
        text, _, name = info.split(maxsplit=2)
        if text != "".join(chr(int(value, 16)) for value in points.split()):
            raise ValueError(f"Sequence differs from Unicode code points in {line}")
        key = text.replace("\ufe0f", "")
        if status in ("unqualified", "minimally-qualified"):
            variants.add(key)
            continue
        if not group or key in normalized:
            raise ValueError(f"Missing group or duplicate sequence in {line}")
        normalized.add(key)
        counts[status] += 1
        rows.append((text, group, name))
    if counts != {"fully-qualified": 3963, "component": 9} or not variants <= normalized:
        raise ValueError("Expected all RGI emoji and components from Emoji 18.0")
    return rows


def pronunciations() -> dict[str, str]:
    # The bundled pinyin dictionary is in descending weight order. Keep whole
    # words (银行, 音乐) ahead of fallback single-character readings.
    readings = {}
    with (DATA / "pinyin.tsv").open(encoding="utf-8") as stream:
        for row in stream:
            if not row.startswith("#"):
                spelling, word, _ = row.split("\t")
                readings.setdefault(word, spelling.replace(" ", ""))
    readings.update({
        "嗮": "shai", "糥": "nuo", "睡着": "shuizhao", "重": "zhong", "咖": "ka",
        "酋长": "qiuzhang", "蘋果": "pingguo", "著": "zhe", "音樂": "yinyue",
        "樂器": "yueqi", "樂譜": "yuepu", "樂隊": "yuedui", "樂曲": "yuequ",
        "#": "jinghao", "*": "xinghao", "18": "shiba", "10": "shi",
    })
    readings.update(zip("0123456789", "ling yi er san si wu liu qi ba jiu".split()))
    return readings


def spelling(text: str, readings: dict[str, str]) -> str:
    result = ""
    while text:
        for end in range(len(text), 0, -1):
            if text[:end] in readings:
                result += readings[text[:end]]
                text = text[end:]
                break
        else:
            char, text = text[0], text[1:]
            if char.isascii() and char.isalpha():
                result += char.lower()
            elif char.isalpha():
                raise ValueError(f"Missing reading for {char}")
    return result


def row(glyph: str, group: str, name: str, labels: list[dict], readings: dict[str, str]) -> str:
    # CLDR keys omit the variation selector. It is preserved in the emitted
    # sequence along with all joiners, modifiers and subdivision tag characters.
    zh, hant, en = (table[glyph.replace("\ufe0f", "")] for table in labels)
    primary, alternate, english = (entry["tts"][0] for entry in (zh, hant, en))
    chinese = [alternate]
    latin = [name]
    if primary.startswith("旗: "):
        # CLDR gives these only the keyword "flag". Match the territory alone
        # without sending hundreds of identical hits for a generic flag query.
        territory = primary.removeprefix("旗: ")
        traditional = alternate.removeprefix("旗子：")
        country = english.removeprefix("flag: ")
        chinese += [territory, traditional, territory + "旗", traditional + "旗"]
        latin += [country, country + " flag"]
        if len(glyph) == 2 and all("🇦" <= char <= "🇿" for char in glyph):
            code = "".join(chr(ord("a") + ord(char) - ord("🇦")) for char in glyph)
            zh_aliases, en_aliases = FLAG_ALIASES.get(code, ([], []))
            chinese.extend(zh_aliases)
            latin += [code] + en_aliases
    elif len(glyph) > 1 and any("🏻" <= char <= "🏿" for char in glyph):
        # Avoid indexing the same generic keywords for all 5 or 25 tones.
        # Also match the natural modifier-first order, e.g. 较深肤色挥手.
        base, _, detail = primary.partition(": ")
        chinese.append((detail + base).replace("-", ""))
        subject, _, tone = english.partition(": ")
        latin.append(f"{tone} {subject}")
    else:
        # Some CLDR keyword lists contain more than one term inside a field.
        chinese.extend(word.strip() for term in zh["default"] + hant["default"]
                       for word in term.split("，") if word.strip())
        latin += en["default"]
        if glyph == "#️⃣":
            chinese += ["井号", "井号键"]
            latin += ["hash", "pound"]
        elif glyph == "*️⃣":
            chinese += ["星号", "星号键"]
            latin += ["star", "asterisk"]
        elif "肤色" in primary:
            chinese.append(primary.removeprefix("较").replace("-", ""))
    chinese = list(dict.fromkeys(word for word in chinese if word != primary))
    latin = list(dict.fromkeys(word for word in latin if word != english))
    keys = dict.fromkeys(spelling(word, readings) for word in [primary] + chinese)
    keys.pop("", None)
    if not keys or any(not key.isascii() or not key.islower() or not key.isalpha() for key in keys):
        raise ValueError(f"Invalid pinyin keys for {glyph}: {keys}")
    fields = [glyph, group, primary, english, "|".join(chinese), "|".join(latin), "|".join(keys)]
    return "\t".join(fields) + "\n"


def main() -> None:
    if len(sys.argv) > 2:
        raise SystemExit("Usage: python3 Tools/Lexicon/emoji.py [local-source-directory]")
    directory = Path(sys.argv[1]) if len(sys.argv) == 2 else None
    entries = repertoire(directory)
    labels = [annotations(lang, directory) for lang in ("zh", "zh-Hant", "en")]
    readings = pronunciations()
    output = "".join(row(*entry, labels, readings) for entry in entries).encode("utf-8")
    target = DATA / "Emoji" / "unicode.tsv"
    target.parent.mkdir(exist_ok=True)
    target.write_bytes(output)
    print(f"Emoji 18.0, CLDR 49.1, {len(entries)} RGI entries. SHA-256 {hashlib.sha256(output).hexdigest()}")


if __name__ == "__main__":
    main()
