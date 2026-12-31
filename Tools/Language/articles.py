"""Optional offline training input. See THIRD_PARTY_NOTICES.md for attribution."""
import argparse
import hashlib
import os
from pathlib import Path
import re
from corpus import ROOT

WORK = ROOT / 'build/v4/input'
SOURCES = {
    'zh.parquet': ('https://huggingface.co/datasets/wikimedia/wikipedia/resolve/'
                   'b04c8d1ceb2f5cd4588862100d08de323dccfbaa/20231101.zh/train-00000-of-00006.parquet',
                   '853ddf4a138c792ad7386d6de831788f96326c03e1e3349f7a315498392e8b56'),
    'ts.txt': ('https://raw.githubusercontent.com/BYVoid/OpenCC/ver.1.1.9/data/dictionary/TSCharacters.txt',
               '6b5a0a799bea2bb22c001f635eaa3fc2904310f0c08addbff275477a80ecf09a')
}


def verify(path, digest):
    sha = hashlib.sha256()
    with path.open('rb') as f:
        for block in iter(lambda: f.read(1 << 20), b''):
            sha.update(block)
    if sha.hexdigest() != digest:
        raise ValueError(f'Unexpected checksum: {path}')


def articles(root):
    from pyarrow.parquet import ParquetFile
    table = {}
    for line in (root / 'ts.txt').read_text(encoding='utf-8').splitlines():
        if line and not line.startswith('#'):
            trad, simplified = line.split('\t')
            table[ord(trad)] = simplified.split()[0]
    han = re.compile('[一-鿿]{2,}')
    file = ParquetFile(root / 'zh.parquet')
    # Bound preprocessing time and keep the benchmark overlap audit tractable.
    count = 0
    for batch in file.iter_batches(batch_size=256, columns=['text'], use_threads=False):
        for text in batch.to_pydict()['text']:
            if count >= 100000:
                return
            count += 1
            for span in han.findall(text.translate(table)):
                yield span + '\n'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--fetch', action='store_true')
    args = parser.parse_args()
    if args.fetch and os.environ.get("KEYBOARD_OFFLINE") == "1":
        parser.error("--fetch is disabled in offline mode")
    WORK.mkdir(parents=True, exist_ok=True)
    for name, (url, digest) in SOURCES.items():
        path = WORK / name
        if not path.exists() and args.fetch:
            import urllib.request
            urllib.request.urlretrieve(url, path)
        verify(path, digest)
    temp = WORK / 'zh.tmp'
    with temp.open('w', encoding='utf-8') as out:
        out.writelines(articles(WORK))
    temp.replace(WORK / 'zh.txt')


if __name__ == '__main__':
    main()
