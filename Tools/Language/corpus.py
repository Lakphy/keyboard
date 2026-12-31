"""Rebuild the pruned training counts. No tokenizer or third-party runtime."""
import argparse
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import urllib.request

ROOT = Path(__file__).resolve().parents[2]
WORK = ROOT / 'build/association'
VOICE = 'https://raw.githubusercontent.com/common-voice/common-voice/12b7bd6df9ee52b594464b0d6664742619d91df1/server/data/zh-CN/'
LCCC = 'https://huggingface.co/datasets/silver/lccc/resolve/5bd582fa28cd7143f2f9c852e08e23089d677c44/'
SOURCES = {
    'lccc_base_train.jsonl.gz': (LCCC, '2162e0ed923fba62329cabf7e1493fbe59248afc94a62508e4abdea61e624627'),
    'cn.txt': (VOICE, 'f2ff2dd62368539d1de60bc6f92c1bd2a55814817afee3772bd7264ffe253f00'),
    'sentence-collector.txt': (VOICE, 'c3431534ec4dc0a087546c6e9f254295babec6a42f70bce738da629d41c76ca8'),
    'wiki.zh-cn.txt': (VOICE, 'a4ca1650995b070d72cb200123d3bd592c69668cd270870cc994c08c39135050')
}


def fetch(root, name):
    base, digest = SOURCES[name]
    file = root / name
    if not file.is_file():
        if os.environ.get("KEYBOARD_OFFLINE") == "1":
            raise FileNotFoundError(f"Missing {file}. Run make offline-stage to restore training files.")
        with urllib.request.urlopen(base + name, timeout=180) as response, tempfile.NamedTemporaryFile(dir=root, delete=False) as local:
            shutil.copyfileobj(response, local)
        Path(local.name).replace(file)
    sha = hashlib.sha256()
    with file.open('rb') as stream:
        for part in iter(lambda: stream.read(1024 * 1024), b''):
            sha.update(part)
    if sha.hexdigest() != digest:
        raise ValueError(f'Unexpected SHA256 for {name}, remove the file and retry')
    return file


def collect(source, program, inputs, output_file):
    """Feed the same verified training streams, never validation or test."""
    train, *other = [fetch(source.resolve(), name) for name in SOURCES]
    with tempfile.TemporaryDirectory(dir=WORK) as tmp:
        path = Path(tmp)
        subprocess.run(['clang++', '-O3', '-std=c++17', Path(__file__).with_name(program),
                        '-o', path / 'count'], check=True)
        with (path / 'data').open('wb') as output, subprocess.Popen(
            [path / 'count', *inputs], cwd=path, stdin=subprocess.PIPE, stdout=output
        ) as counter:
            subprocess.run(['gzip', '-dc', train], check=True, stdout=counter.stdin)
            for file in other:
                counter.stdin.write(b'\n' + file.read_bytes() + b'\n')
            counter.stdin.close()
            if counter.wait():
                raise RuntimeError('Counting failed')
        (path / 'data').replace(output_file)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source', type=Path, default=WORK / 'source')
    args = parser.parse_args()
    assert sys.byteorder == 'little'
    WORK.mkdir(parents=True, exist_ok=True)
    args.source.mkdir(parents=True, exist_ok=True)
    collect(args.source, 'count.cpp', [], WORK / 'counts.bin')


if __name__ == '__main__':
    main()
