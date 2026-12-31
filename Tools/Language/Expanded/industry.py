"""Fetch pinned, short prefixes only. No source documents are distributed."""
from argparse import ArgumentParser
from pathlib import Path
from hashlib import sha256
import json
import os
import re
import subprocess
import sys
import zlib

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from articles import SOURCES, WORK, verify

BASE = 'https://huggingface.co/datasets/BAAI/IndustryCorpus/resolve/55ffbb7efe6dc36b49e2a03874d2bdb1c7161051/'
HAN = re.compile('[一-鿿]+')
BLOCK = re.compile(r'添加微信|微信公众号|微信号|加群|扫码|转发抽奖|身份证|电话号码|手机号|联系方式|收货地址|点击查看|客服热线|免费领取|网址|二维码|登录密码|验证码|博彩|色情|赌博|本站|版权声明|本站声明|本文来源|本文作者|免责声明|关注公众号')
REPEAT = re.compile(r'(.)\1\1\1|(..+)\2\2')


def read(source, path, fetch):
    domain, relative, size, digest = source
    limit = int(size)
    part = path / (domain + '.prefix')
    if not part.is_file() or part.stat().st_size != limit:
        if not fetch or os.environ.get("KEYBOARD_OFFLINE") == "1":
            raise FileNotFoundError(part)
        subprocess.run(['curl', '-fsSL', '--retry', '3', '-r', f'0-{limit - 1}',
                        '--max-filesize', str(limit), BASE + relative, '-o', part], check=True)
    verify(part, digest)
    # A prefix is not a complete gzip stream. Only use complete JSONL rows.
    dec = zlib.decompressobj(31)
    data = dec.decompress(part.read_bytes(), 192 << 20)
    if dec.unconsumed_tail:
        raise ValueError('oversized compressed shard')
    for row in data.split(b'\n')[:-1]:
        item = json.loads(row)
        if (item.get('lang') != 'zh' or float(item['lang_score']) < 0.90
                or float(item['flagged_words_ratio']) > 0.002
                or float(item['char_rep_ratio']) > 0.15
                or float(item['word_rep_ratio']) > 0.15):
            continue
        yield item['text']


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument('--root', type=Path, default=Path('build/v19/expanded'))
    parser.add_argument('--fetch', action='store_true')
    args = parser.parse_args()
    args.root.mkdir(parents=True, exist_ok=True)
    verify(WORK / 'ts.txt', SOURCES['ts.txt'][1])
    mapping = {}
    for line in (WORK / 'ts.txt').read_text(encoding='utf-8').splitlines():
        if line and not line.startswith('#'):
            old, new = line.split('\t')
            mapping[ord(old)] = new.split()[0]
    sources = [line.split() for line in Path(__file__).with_name('industry.tsv').read_text().splitlines()]
    # Store only stable fingerprints for clause-level deduplication. Each source
    # is clipped to a similar number of characters to avoid a single-site skew.
    seen = set()
    destination = args.root / 'industry.txt'
    with destination.with_suffix('.partial').open('wb') as out:
        for source in sources:
            docs = n = chars = 0
            for doc in read(source, args.root, args.fetch):
                docs += 1
                for chunk in HAN.findall(doc.translate(mapping)):
                    if not 5 <= len(chunk) <= 64 or BLOCK.search(chunk) or REPEAT.search(chunk):
                        continue
                    data = chunk.encode()
                    key = sha256(data).digest()[:12]
                    if key in seen:
                        continue
                    seen.add(key)
                    out.write(data + b'\n')
                    chars += len(chunk)
                    n += 1
                if chars >= 9_000_000:
                    break
            print(source[0], docs, n, chars, flush=True)
            if chars < 5000:
                raise ValueError('empty language shard')
    destination.with_suffix('.partial').replace(destination)


if __name__ == '__main__':
    main()
