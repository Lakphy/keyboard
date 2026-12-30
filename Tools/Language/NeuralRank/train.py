"""Build a KBN1 model from verified, local training resources only."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

import samples

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def call(*args, **options):
    subprocess.run(args, cwd=ROOT, check=True, **options)


def compile_tools(stage):
    modules = """Lexicon ContinuationLexicon SpellingPrefixes ContinuationMemory ContinuationIndex
        InitialsRanking InitialsDomains InitialsContinuation TopicIndex AssociationModel WordLinkIndex
        ContinuationRanking InitialsIndex InitialsRanker NeuralRanker InitialsGrammar""".split()
    files = [ROOT / 'Sources/KeyboardPinyin' / (m + '.swift') for m in modules]
    call('swiftc', '-O', '-whole-module-optimization', *files, HERE / 'main.swift', '-o', stage / 'collect')
    call('clang++', '-O3', '-std=c++17', '-ffast-math', '-Wno-psabi', HERE / 'train.cpp', '-o', stage / 'fit')


def train(stage, output):
    compile_tools(stage)
    samples.emit(stage)

    def collect(i):
        path = stage / f'rows-{i}.bin'
        with (stage / f'positions-{i}.tsv').open('rb') as data, path.open('wb') as rows:
            call(stage / 'collect', stdin=data, stdout=rows)
        return path

    with ThreadPoolExecutor(max_workers=2) as pool:
        rows = list(pool.map(collect, range(2)))
    model = stage / 'neural.kbn'
    call(stage / 'fit', *rows, model)
    # Obtain a single paired metric across the two independent collectors.
    with (stage / 'validation.tsv').open('w+b') as data:
        for i in range(2):
            with (stage / f'positions-{i}.tsv').open('rb') as source:
                for row in source:
                    if row.startswith((b'0\t1\t', b'1\t1\t', b'2\t1\t')):
                        data.write(row)
        data.seek(0)
        call(stage / 'collect', model, stdin=data)
    model.replace(output)
    print(output)


if __name__ == '__main__':
    output = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else ROOT / 'build/neural.kbn'
    with TemporaryDirectory(dir=output.parent) as temp:
        train(Path(temp), output)
