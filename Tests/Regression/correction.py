"""Offline single-edit Pinyin stress test and clean-input guardrails.

    python3 -B Tests/Regression/correction.py --output build/correction/results

Default: compare off/on in one binary, counting only candidates that consume
the spelling. --baseline-dir compares two enabled engines with their own
models and dictionaries. --baseline-tool compares visible strings with a legacy binary
instead, including prefix candidates. Both runs have empty learning state.
Every distinct single edit of each fixed word counts, even if it forms a valid
different word. This is a synthetic diagnostic, not a typing-frequency model.
The overall score is micro-averaged, so QWERTY edits contribute more cases.
Existing full, abbreviated, mixed, sentence and contextual fixtures are clean
controls. Top1/5 losses count previously correct answers that drop out.
"""
import argparse
from collections import defaultdict
import csv
import hashlib
import json
import subprocess
from pathlib import Path

from association import Case, HERE, ROOT, associate


# Frozen before testing the correction engine. Keep everyday and technical
# vocabulary, including homophones and words whose unedited Top1 may be wrong.
WORDS = """
daima 代码 yuandaima 源代码 biancheng 编程 bianyi 编译 kaifa 开发
shuju 数据 shujuku 数据库 suanfa 算法 diaoshi 调试 jianpan 键盘
shurufa 输入法 pinyin 拼音 ciku 词库 lianxiang 联想 zhineng 智能
jiucuo 纠错 jishiben 记事本 yonghu 用户 shezhi 设置 xitong 系统
diannao 电脑 ruanjian 软件 wangluo 网络 wenjian 文件 xiaoxi 消息
jieshou 接收 fasong 发送 youjian 邮件 gongzuo 工作 huiyi 会议
xiangmu 项目 xuexi 学习 renwu 任务 wenti 问题 jiejue 解决
mingtian 明天 jintian 今天 houtian 后天 wanshang 晚上 zhoumo 周末
zaoshang 早上 pengyou 朋友 xiexie 谢谢 nihao 你好 zaijian 再见
duibuqi 对不起 meiguanxi 没关系 zenmeyang 怎么样 weishenme 为什么 dengyixia 等一下
gaoxing 高兴 kaixin 开心 xihuan 喜欢 zhidao 知道 juede 觉得
shijian 时间 difang 地方 beijing 北京 shanghai 上海 zhongguo 中国
chongqing 重庆 guangzhou 广州 shenzhen 深圳 ditie 地铁 huochezhan 火车站
gaotie 高铁 jichang 机场 chufa 出发 lvyou 旅游 tianqi 天气
shouji 手机 weixin 微信 pingguo 苹果 dianhua 电话 erji 耳机
chifan 吃饭 shuijiao 睡觉 kafei 咖啡 naicha 奶茶 shuiguo 水果
""".split()


def neighbors():
    keys = {}
    for y, (row, shift) in enumerate([("qwertyuiop", 0), ("asdfghjkl", .25), ("zxcvbnm", .75)]):
        for x, letter in enumerate(row):
            keys[letter] = x + shift, y
    return {key: [k for k, (a, b) in keys.items() if k != key and (a-x)**2 + (b-y)**2 <= 1.25**2]
            for key, (x, y) in keys.items()}


def mutations(code, near):
    for i, key in enumerate(code):
        left, right = code[:i], code[i + 1:]
        if right and right[0] != key:
            yield "swap", left + right[0] + key + right[1:]
        yield "missing", left + right
        yield "repeat", left + key + key + right
        for k in near[key]:
            yield "neighbor", left + k + right
            # Repeated characters belong only to the repeat group.
            if not left.endswith(k):
                yield "extra", left + k + key + right
            if not right.startswith(k):
                yield "extra", left + key + k + right


def controls():
    answers = defaultdict(list)
    for code, word in zip(WORDS[::2], WORDS[1::2]):
        answers["full", "-", code].append(word)
    for name in ("pinyin", "field", "holdout", "association"):
        for line in (HERE / (name + ".tsv")).read_text(encoding="utf-8").splitlines():
            group, *history, code, expected = line.split("\t")
            if code == "-":
                continue
            if group in ("chat", "office", "daily", "tech"):
                group = "full"
            answers[group, history[0] if history else "-", code].extend(expected.split("|"))
    return [Case("clean." + group, history, code, "|".join(dict.fromkeys(words)))
            for (group, history, code), words in answers.items()]


def classify(codes):
    # Derive the two collision tests from source data, never from the tested
    # candidate rankings. A syllabic string need not be a dictionary word.
    syllables, entries = set(), defaultdict(list)
    for name in ("pinyin.tsv", "Language/conversation.tsv"):
        with (ROOT / "Data" / name).open(encoding="utf-8") as rows:
            for row in rows:
                if row.startswith("#") or not row.strip():
                    continue
                spelling, text, _ = row.split("\t")
                if " " not in spelling and len(text) == 1 and "\u4e00" <= text <= "\u9fff":
                    syllables.add(spelling)
                code = spelling.replace(" ", "")
                if code in codes:
                    entries[code].append(text)

    def syllabic(code):
        ends = {0}
        for end in range(1, len(code) + 1):
            if any(code[start:end] in syllables for start in ends):
                ends.add(end)
        return len(code) in ends

    groups = {code: "word" if code in entries else "syllabic" if syllabic(code) else "broken"
              for code in sorted(codes)}
    # A legal competing word is also a clean-input control, counted once per code.
    conflicts = [Case("clean.collision", "-", code, "|".join(dict.fromkeys(words)))
                 for code, words in sorted(entries.items())]
    return groups, conflicts


def corrections(inputs, tool, index, model):
    """Keep empty slots for prefix candidates in both rankings."""
    data = "".join(f"{context}\t{code}\n" for context, code in inputs)
    raw = subprocess.check_output([tool, "check-correction", index, model], input=data, encoding="utf-8")
    pairs = [json.loads(line) for line in raw.splitlines()]
    if len(pairs) != len(inputs) or any(
        not isinstance(p, list) or len(p) != 2 or
        any(not isinstance(row, list) or not all(isinstance(w, str) for w in row) for row in p)
        for p in pairs
    ):
        raise ValueError("Expected one pair of candidate lists per spelling")
    return zip(*pairs)


def paired(inputs, tool, index, model, baseline_dir=None):
    off, current = corrections(inputs, tool, index, model)
    if baseline_dir is None:
        print("同一引擎关闭与开启纠错，按一次选词能完整上屏计分")
        return off, current
    print("新旧引擎各自开启纠错，按一次选词能完整上屏计分")
    _, previous = corrections(inputs, baseline_dir / "keyboard-tool", baseline_dir / "pinyin.kbd",
                              baseline_dir / "contexts.kbl")
    return previous, current


def main():
    parser = argparse.ArgumentParser(description="固定拼音单次误触与正常输入保护测试")
    parser.add_argument("--tool", type=Path, default=ROOT / ".build/release/keyboard-tool")
    baseline = parser.add_mutually_exclusive_group()
    baseline.add_argument("--baseline-tool", type=Path)
    baseline.add_argument("--baseline-dir", type=Path, help="旧版程序、词典索引和模型所在目录")
    parser.add_argument("--index", type=Path, default=ROOT / "build/pinyin.kbd")
    parser.add_argument("--model", type=Path, default=ROOT / "build/contexts.kbl")
    parser.add_argument("--output", type=Path, help="保存逐项候选和汇总 TSV 的目录")
    parser.add_argument("--details", action="store_true", help="列出正常输入首选、前五回退")
    args = parser.parse_args()
    near = neighbors()
    assert len(WORDS) == 160 and len(set(WORDS[::2])) == 80
    errors = [Case(group, "-", code, word) for clean, word in zip(WORDS[::2], WORDS[1::2])
              for group, code in dict.fromkeys(mutations(clean, near))]
    assert len({(c.code, c.expected) for c in errors}) == len(errors)
    kinds, collisions = classify({c.code for c in errors})
    cases = errors + controls() + collisions
    digest = hashlib.sha256(json.dumps(cases, ensure_ascii=False).encode()).hexdigest()
    print(f"80 个原词，{len(errors)} 个单次误触，{len(cases)-len(errors)} 个对照。样例 SHA-256 {digest}")
    if args.baseline_tool:
        print("与旧版对比候选文字，包含部分上屏的候选")
        old = associate(cases, args.baseline_tool, args.index, args.model)
        new = associate(cases, args.tool, args.index, args.model)
    else:
        old, new = paired([(c.context, c.code) for c in cases], args.tool, args.index, args.model, args.baseline_dir)
    groups = defaultdict(list)
    rows = [[*Case._fields, "collision", "rank", "baseline_rank", "candidates", "baseline_candidates"]]
    for c, before, after in zip(cases, old, new):
        clean = c.group.startswith("clean.")
        kind = "" if clean else kinds[c.code]
        previous, current = c.rank(before), c.rank(after)
        labels = [c.group] if clean else ["all-edits", c.group, "input." + kind]
        for label in labels:
            groups[label].append((previous, current, before[:1] != after[:1]))
        if c.code == "diama" and c.expected == "代码":
            print("diama → 代码", kind, "当前前五", after[:5], "基线前五", before[:5])
        if args.details and clean and previous and (not current or current > previous):
            if previous == 1 or (previous <= 5 and (not current or current > 5)):
                print("回退", c.group, c.context, c.code, c.expected, previous, "→", current or "×")
        if args.output:
            rows.append([*c, kind, current, previous, json.dumps(after, ensure_ascii=False),
                         json.dumps(before, ensure_ascii=False)])

    summary = [["group", "version", "total", "top1", "top5", "lost1", "lost5", "changed1"]]
    for label, data in groups.items():
        n = len(data)
        for index, version in enumerate(("baseline", "current")):
            hits = [sum(0 < pair[index] <= k for pair in data) for k in (1, 5)]
            rates = "  ".join(f"{h}/{n} ({h/n:.2%})" for h in hits)
            shifts, extra = ["", "", ""], ""
            if index:
                losses = [sum(0 < a <= k and not 0 < b <= k for a, b, _ in data) for k in (1, 5)]
                shifts = [*losses, sum(changed for _, _, changed in data)]
                extra = f"  首选/前五回退 {losses[0]}/{losses[1]}  首项变化 {shifts[-1]}"
            summary.append([label, version, n, *hits, *shifts])
            print(f"{label:16} {version:8} Top1/5  {rates}{extra}")
    if args.output:
        args.output.mkdir(exist_ok=True, parents=True)
        for name, table in (("ranks", rows), ("summary", summary)):
            with (args.output / (name + ".tsv")).open("w", newline="", encoding="utf-8") as out:
                csv.writer(out, delimiter="\t", lineterminator="\n").writerows(table)


if __name__ == "__main__":
    main()
