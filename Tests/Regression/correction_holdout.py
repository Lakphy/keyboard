"""Freeze before evaluating. No analyzer results are used to choose the cases."""
import argparse
from collections import Counter, defaultdict
import csv
import hashlib
import json
from pathlib import Path
from random import Random
import subprocess

from correction import paired

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
DATA = ROOT / 'Data/pinyin.tsv'
CASES = ROOT / 'build/correction-holdout.tsv'
SEED = 27182818
TIERS = [(500, 1000), (1000, 2000), (2000, 5000), (5000, 10000), (10000, 10**10)]
KINDS = ['swap', 'missing', 'repeat', 'neighbor', 'extra']
OMIT = set("""
代码 源代码 编程 编译 开发 数据 数据库 算法 调试 键盘 输入法 拼音 词库 联想 智能
纠错 记事本 用户 设置 系统 电脑 软件 网络 文件 消息 接收 发送 邮件 工作 会议
项目 学习 任务 问题 解决 明天 今天 后天 晚上 周末 早上 朋友 谢谢 你好 再见
对不起 没关系 怎么样 为什么 等一下 高兴 开心 喜欢 知道 觉得 时间 地方 北京 上海 中国
重庆 广州 深圳 地铁 火车站 高铁 机场 出发 旅游 天气 手机 微信 苹果 电话 耳机
吃饭 睡觉 咖啡 奶茶 水果
""".split())
assert len(OMIT) == 80
COLUMNS = ['group', 'tier', 'code', 'target', 'clean', 'weight', 'boundary', 'first_weight', 'second_weight']
COORDS = {key: (x + shift, y)
          for y, (row, shift) in enumerate([("qwertyuiop", 0), ("asdfghjkl", .25), ("zxcvbnm", .75)])
          for x, key in enumerate(row)}
NEIGHBORS = {key: [k for k, (a, b) in COORDS.items() if k != key and (a-x)**2 + (b-y)**2 <= 1.25**2]
             for key, (x, y) in COORDS.items()}


def variants(code, kind):
    for i, key in enumerate(code):
        left, right = code[:i], code[i+1:]
        if kind == 'swap':
            if right and right[0] != key:
                yield left + right[0] + key + right[1:]
        elif kind == 'missing':
            yield left + right
        elif kind == 'repeat':
            yield left + key + key + right
        else:
            for k in NEIGHBORS[key]:
                if kind == 'neighbor':
                    yield left + k + right
                elif kind == 'extra':
                    if not left.endswith(k):
                        yield left + k + key + right
                    if not right.startswith(k):
                        yield left + key + k + right


def data():
    readings = set()
    raw = {}
    omit_codes = set()
    with DATA.open(encoding='utf-8') as f:
        for line in f:
            if not line.strip() or line.startswith('#'):
                continue
            code, word, weight = line.rstrip().split('\t')
            parts = tuple(code.split())
            if word in OMIT:
                omit_codes.add(''.join(parts))
            if len(word) != len(parts) or not all('\u4e00' <= c <= '\u9fff' for c in word):
                continue
            if not all(p.isascii() and p.isalpha() and p.islower() for p in parts):
                continue
            if len(word) == 1:
                readings.add((word, parts[0]))
            elif len(word) <= 8 and int(weight) >= 200:
                raw[word, parts] = max(int(weight), raw.get((word, parts), 0))
    rows = {(word, parts): weight for (word, parts), weight in raw.items()
            if word not in OMIT and ''.join(parts) not in omit_codes and
            all(r in readings for r in zip(word, parts))}
    return rows


def prepare():
    rng = Random(SEED)
    rows = data()
    eligible = {(word, p): w for (word,p), w in rows.items() if len(word) <= 4 and w >= 500}
    selected, words, clean_codes = [], set(), set()
    for lo, hi in TIERS:
        pool = sorted(key for key, w in eligible.items() if lo <= w < hi)
        rng.shuffle(pool)
        ops = KINDS * 40
        rng.shuffle(ops)
        for text, p in pool:
            code = ''.join(p)
            if text in words or code in clean_codes:
                continue
            selected.append((ops.pop(), lo, text, code, eligible[text,p]))
            words.add(text)
            clean_codes.add(code)
            if not ops:
                break
        assert not ops
    noisy, clean, used_edits = [], [], set()
    for kind, lo, text, code, w in selected:
        choices = sorted(set(variants(code, kind)) - used_edits)
        assert choices
        typo = rng.choice(choices)
        assert typo != code
        used_edits.add(typo)
        noisy.append([kind, lo, typo, text, code, w, '', '', ''])
        clean.append(['word', lo, code, text, code, w, '', '', ''])
    assert Counter(r[0] for r in noisy) == Counter({k: 200 for k in KINDS})
    assert len(words) == len(clean_codes) == len(used_edits) == 1000

    # Real combinations only. Require both chunks to have exactly matching
    # dictionary readings. Exclude the 1,000 test targets and spellings at
    # the full phrase level and at either constituent boundary.
    def separate(text, p):
        return text not in words and ''.join(p) not in clean_codes

    combinations = []
    for (text, p), w in sorted(rows.items()):
        if len(text) < 4 or not separate(text, p):
            continue
        splits = []
        for i in range(2, len(text)-1):
            a = (text[:i], p[:i])
            b = (text[i:], p[i:])
            if a not in eligible or b not in eligible or not (separate(*a) and separate(*b)):
                continue
            splits.append((min(eligible[a],eligible[b]), i, eligible[a], eligible[b]))
        if splits:
            _, i, wa, wb = max(splits)
            code = ''.join(p)
            combinations.append(['pair', '', code, text, code, w, i, wa, wb])
    # Give longer examples a dedicated quota rather than allowing four-
    # character expressions to overwhelm them. Prefer common combinations.
    rng.shuffle(combinations)
    combinations.sort(key=lambda r: -r[5])
    pairs, pair_codes, pair_texts = [], set(), set()
    for long, count in [(True,300), (False,700)]:
        for row in combinations:
            code, text = row[2:4]
            if (len(text) > 4) != long or code in pair_codes or text in pair_texts:
                continue
            pairs.append(row)
            pair_codes.add(code)
            pair_texts.add(text)
            count -= 1
            if not count:
                break
        assert count == 0
    assert len(pairs) == 1000
    CASES.parent.mkdir(exist_ok=True)
    with CASES.open('w', newline='', encoding='utf-8') as out:
        writer = csv.writer(out, delimiter='\t', lineterminator='\n')
        writer.writerow(COLUMNS)
        writer.writerows([*noisy, *clean, *pairs])
    print('seed', SEED, 'word length', sorted(Counter(len(w) for w in words).items()),
          'pair length', sorted(Counter(len(t) for t in pair_texts).items()),
          'lowest pair weight', min(r[5] for r in pairs))
    print('source SHA-256', hashlib.sha256(DATA.read_bytes()).hexdigest())


def query(tool, index, model, cases):
    data = ''.join('-\t' + c['code'] + '\n' for c in cases)
    raw = subprocess.check_output([tool, 'associate', index, model], input=data, encoding='utf-8')
    rows = [json.loads(line) for line in raw.splitlines()]
    if len(rows) != len(cases) or any(not isinstance(r,list) or any(not isinstance(s,str) for s in r) for r in rows):
        raise ValueError('Candidate output did not match the request protocol')
    return rows


def rank(row, target):
    return row.index(target) + 1 if target in row else 0


def evaluate(args):
    with CASES.open(encoding='utf-8') as src:
        cases = list(csv.DictReader(src, delimiter='\t'))
    assert len(cases) == 3000
    if args.old:
        print("与旧版对比候选文字，包含部分上屏的候选")
        baseline = query(args.old, args.index, args.model, cases)
        candidate = query(args.new, args.index, args.model, cases)
    else:
        baseline, candidate = paired([("-", c["code"]) for c in cases], args.new, args.index, args.model,
                                     args.baseline_dir)
    metrics = defaultdict(list)
    individual = []
    for c, old, new in zip(cases, baseline, candidate):
        a = rank(old, c['target'])
        b = rank(new, c['target'])
        changed = old[:1] != new[:1]
        subset = c['group']
        groups = [subset]
        if subset in KINDS:
            groups += ['errors', 'frequency_' + c['tier']]
        else:
            groups += ['clean']
        for label in groups:
            metrics[label].append((a, b, changed))
        individual.append([*c.values(), a, b, int(changed), json.dumps(old,ensure_ascii=False), json.dumps(new,ensure_ascii=False)])
    print('group               Top1 old -> new                 Top5 old -> new                   first changed       lost1/gained1  lost5/gained5')
    for label in ['errors', *KINDS, *('frequency_'+str(lo) for lo,_ in TIERS), 'clean', 'word', 'pair']:
        rows = metrics[label]
        n = len(rows)
        changes = sum(changed for _,_,changed in rows)
        def cell(k):
            a = sum(0 < x <= k for x,y,_ in rows)
            b = sum(0 < y <= k for x,y,_ in rows)
            return f'{a}/{n} ({a/n:.1%}) → {b}/{n} ({b/n:.1%})'
        def losses(k):
            lost = sum(0 < x <= k and not 0 < y <= k for x,y,_ in rows)
            gained = sum(0 < y <= k and not 0 < x <= k for x,y,_ in rows)
            return f'{lost}/{gained}'
        print(f'{label:18}  {cell(1):34}  {cell(5):34}  {changes}/{n} ({changes/n:.2%})      {losses(1):12}   {losses(5)}')
    if args.output:
        with args.output.open('w', newline='', encoding='utf-8') as out:
            writer = csv.writer(out, delimiter='\t', lineterminator='\n')
            writer.writerow([*COLUMNS, 'old_rank','new_rank','changed1','old_candidates','new_candidates'])
            writer.writerows(individual)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--prepare', action='store_true')
    baseline = parser.add_mutually_exclusive_group()
    baseline.add_argument('--old', type=Path)
    baseline.add_argument('--baseline-dir', type=Path, help="旧版程序、词典索引和模型所在目录")
    parser.add_argument('--new', type=Path, default=ROOT / '.build/release/keyboard-tool')
    parser.add_argument('--index', type=Path, default=ROOT / 'build/pinyin.kbd')
    parser.add_argument('--model', type=Path, default=ROOT / 'build/contexts.kbl')
    parser.add_argument('--output', type=Path)
    args = parser.parse_args()
    if args.prepare:
        prepare()
    digest = hashlib.sha256(CASES.read_bytes()).hexdigest()
    print('cases SHA-256', digest)
    if not args.prepare:
        if digest != '1a50a00f4c316f94cb4d4a10a33cd76c81b73b20a537829dd16d140f1de88065':
            parser.error('Frozen input set changed')
        evaluate(args)


if __name__ == '__main__':
    main()
