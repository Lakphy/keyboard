"""Extract conservative word associations from Google Books Chinese bigrams.

Offline experiment only. The pinned shard is a lexicographic slice, not a
representative sample. It is excluded from the shipping model by default.
Google Books Ngram Viewer Exports, Chinese (simplified), v3 (20200217).
Source https://storage.googleapis.com/books/ngrams/books/20200217/chi_sim/chi_sim-2-ngrams_exports.html
Licensed under CC BY 3.0 https://creativecommons.org/licenses/by/3.0/
Changes include filtering, combining 2000+ volume counts, scoring and pruning.
All downloads, byte ranges, intermediate files and output stay in the build tree.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import os
from pathlib import Path
import subprocess
import time
import urllib.request


ROOT = Path(__file__).resolve().parents[2]
WORK = ROOT / 'build/iteration/books'
SOURCE = 'https://storage.googleapis.com/books/ngrams/books/20200217/chi_sim/'
SHARDS = {
    0: (380995836, '1a87340267b3e9eaea45efb6c19bb5c25033980e013742f213a8773da837e849'),
}
BLOCK = 4 * 1024 * 1024

# Keep stop words in the denominator. Exclude them from output to avoid
# generic connectors, truncated dates, numbered headings and OCR fragments.
SKIP = set('''
的 了 和 与 在 及 或 为 是 对 以 中 把 但 而 因 于 所 其 这 那 着 就 到 有
由 将 可 又 等 我 你 他 她 它 上 下 第 各 之 个 并 不 都 地 得 被 使 从 如
年 月 日 页 本 卷 章 节 图 表 均 这种 一个 一种 这些 那些 一些 的是 的人
我们 他们 无论 由于 而且 而是 以及 和他 进行 通过 可以 就是 因为 其中 然后
对于 或者 但是 所以 这是 如果 也就 这个 这样 还是 只有 也是 指出 认为
'''.split())
NUMBERS = set('一二三四五六七八九十百千万亿零两')


def digest(path):
    sha = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            sha.update(block)
    return sha.hexdigest()


def fetch(index, jobs, offline):
    path = WORK / f'2-{index:05d}-of-00006.gz'
    size, expected = SHARDS[index]
    partial = path.with_suffix('.gz.part')
    if path.is_file():
        if path.stat().st_size != size or digest(path) != expected:
            raise ValueError(f'Checksum mismatch for {path}')
        return path
    if offline or os.environ.get("KEYBOARD_OFFLINE") == "1":
        raise FileNotFoundError(f'Offline mode requires {path}')
    url = SOURCE + path.name

    def read_chunk(start):
        end = min(start + BLOCK, size) - 1
        request = urllib.request.Request(url, headers={'Range': f'bytes={start}-{end}'})
        for attempt in range(4):
            try:
                with urllib.request.urlopen(request, timeout=60) as response:
                    if (response.status != 206 or
                            response.headers['Content-Range'] != f'bytes {start}-{end}/{size}'):
                        raise ValueError(f'Unexpected byte range in {url}')
                    data = response.read()
                    if len(data) != end - start + 1:
                        raise OSError('Incomplete response')
                    return data
            except OSError:
                if attempt == 3:
                    raise
                time.sleep(attempt + 1)

    # Resume interrupted downloads and bound both traffic and read-ahead.
    offset = partial.stat().st_size if partial.exists() else 0
    with partial.open('ab') as stream, ThreadPoolExecutor(max_workers=jobs) as pool:
        for batch in range(offset, size, BLOCK * 12):
            chunks = range(batch, min(batch + BLOCK * 12, size), BLOCK)
            for data in pool.map(read_chunk, chunks):
                stream.write(data)
    if digest(partial) != expected:
        raise ValueError(f'Checksum mismatch for {partial}, remove it and retry')
    partial.replace(path)
    return path


def vocabulary(path):
    words = {}
    for source in ('Data/pinyin.tsv', 'Data/Language/conversation.tsv'):
        with (ROOT / source).open(encoding='utf-8') as stream:
            for line in stream:
                if line.startswith('#') or not line.strip():
                    continue
                _, word, frequency = line.split('\t')
                if 1 <= len(word) <= 4 and all('一' <= c <= '鿿' for c in word):
                    words[word] = max(int(frequency), words.get(word, 0))
    with path.open('w', encoding='utf-8') as output:
        for word, frequency in words.items():
            eligible = (frequency >= (500 if len(word) == 1 else 8)
                        and word not in SKIP and not set(word) <= NUMBERS
                        and not (len(word) > 1 and word.startswith('第') and word[1] in NUMBERS))
            output.write(f'{word}\t{int(eligible)}\n')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--shards', type=int, choices=sorted(SHARDS), nargs='+', default=sorted(SHARDS))
    parser.add_argument('--jobs', type=int, choices=(1, 2, 3), default=3)
    parser.add_argument('--offline', action='store_true', help='Require already downloaded inputs')
    args = parser.parse_args()
    WORK.mkdir(parents=True, exist_ok=True)
    inputs = [fetch(i, args.jobs, args.offline) for i in sorted(set(args.shards))]
    vocab = WORK / 'vocabulary.tsv'
    vocabulary(vocab)
    program = WORK / 'reduce'
    subprocess.run(['clang++', '-std=c++17', '-O3', Path(__file__).with_suffix('.cpp'),
                    '-o', program], check=True)
    temporary = WORK / 'pairs.tsv.part'
    with temporary.open('wb') as out, subprocess.Popen(
            [program, vocab], stdin=subprocess.PIPE, stdout=out) as counter:
        subprocess.run(['gzip', '-dc', *inputs], check=True, stdout=counter.stdin)
        counter.stdin.close()
        if counter.wait():
            raise RuntimeError('Google Books reduction failed')
    result = WORK / 'pairs.tsv'
    temporary.replace(result)
    with (WORK / 'SHA256SUMS').open('w', encoding='utf-8') as manifest:
        for source in inputs + [vocab, result]:
            print(f'{digest(source)}  {source.name}', file=manifest)
    print(result, digest(result))


if __name__ == '__main__':
    main()
