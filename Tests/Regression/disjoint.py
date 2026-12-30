"""Build isolated comparison models after excluding all frozen test spans.

    python3 -B Tests/Regression/disjoint.py

Only local, verified files are used. The filtered training stream is transient.
Both versions receive exactly the same, filtered training data. No production data or models are modified.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from contextlib import redirect_stdout
import gzip
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

import dialogue
import overlap


ROOT = overlap.ROOT
BUILD = dialogue.BUILD / 'disjoint'


def filter_training(source, target, wanted):
    # The counters ignore ASCII spaces for character matching, but the word
    # model uses those spaces to infer token boundaries. Retain them verbatim.
    spans = re.compile('[一-鿿 ]+')
    removed = 0

    def mask(match):
        nonlocal removed
        raw = match[0]
        if raw.replace(' ', '') in wanted:
            removed += 1
            return '|'
        return raw

    with target.open('w', encoding='utf-8') as dest:
        for name in overlap.SOURCES:
            opener = gzip.open if name.endswith('.gz') else open
            with opener(source / name, 'rt', encoding='utf-8') as stream:
                for line in stream:
                    dest.write(spans.sub(mask, line))
                dest.write('\n')
    print('Removed copies:', removed, flush=True)
    if not removed:
        raise ValueError('No matches, check training inputs')


def count(stage, training, program, inputs, output):
    with tempfile.TemporaryDirectory(dir=stage) as work:
        exe = Path(work) / 'count'
        subprocess.run(['clang++', '-std=c++17', '-O3', stage / 'Tools/Language' / program,
                        '-o', exe], check=True)
        with training.open('rb') as src, output.open('wb') as dst:
            subprocess.run([exe, *inputs], stdin=src, stdout=dst, cwd=work, check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--with-links', action='store_true', help='Also build disjoint whole-word links')
    parser.add_argument('--source', type=Path, default=dialogue.BUILD / 'source')
    parser.add_argument('--dictionary', type=Path, default=dialogue.BUILD / 'baseline/pinyin.tsv')
    parser.add_argument('--tool', type=Path, default=ROOT / '.build/release/keyboard-tool')
    args = parser.parse_args()
    overlap.verify_training(args.source)
    with redirect_stdout(None):
        batches = overlap.frozen_cases(args.source, args.dictionary)
    wanted = {text for cases in batches.values() for _, text in cases}
    if len(wanted) != 7000:
        raise ValueError('Unexpected test set')
    BUILD.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=BUILD) as temp:
        stage = Path(temp)
        scripts = stage / 'Tools/Language'
        shutil.copytree(ROOT / 'Tools/Language', scripts)
        lexicon = stage / 'Tools/Lexicon'
        lexicon.mkdir()
        shutil.copy2(ROOT / 'Tools/Lexicon/collocations.py', lexicon)
        products = stage / 'Data/Language'
        products.mkdir(parents=True)
        vocab = stage / 'Data/pinyin.tsv'
        shutil.copy2(ROOT / 'Data/pinyin.tsv', vocab)
        work = stage / 'build/association'
        work.mkdir(parents=True)
        training = stage / 'filtered'
        filter_training(args.source, training, wanted)
        count(stage, training, 'count.cpp', [], work / 'counts.bin')

        def run(program, *extra):
            subprocess.run([sys.executable, '-B', scripts / program, *extra], check=True)

        run('conversation.py')
        terms = products / 'conversation.tsv'
        dictionary = work / 'dictionary.tsv'
        dictionary.write_bytes(vocab.read_bytes() + terms.read_bytes())
        with ThreadPoolExecutor(max_workers=2) as pool:
            job = pool.submit(count, stage, training, 'follow.cpp', [vocab, terms], work / 'follow.bin')
            if args.with_links:
                links = pool.submit(count, stage, training, 'links.cpp', [vocab, terms], work / 'links.bin')
            subprocess.run([args.tool, 'build', dictionary, BUILD / 'pinyin.kbd'], check=True)
            run('build.py')
            (products / 'contexts.kbl').replace(BUILD / 'contexts.kbl')
            # Reproduce the previous continuation table. The current engine
            # falls back to its original ranking when the overlay is absent.
            previous = BUILD / 'previous'
            previous.mkdir(exist_ok=True)
            if (previous / 'next.kbw').exists():
                raise ValueError('The baseline model directory must not contain next.kbw')
            subprocess.run([sys.executable, '-B', '-c', 'import build; build.build(complete_stems=False)'],
                           cwd=scripts, check=True)
            (products / 'contexts.kbl').replace(previous / 'contexts.kbl')
            job.result()
            if args.with_links:
                links.result()
                run('continuations.py', '--reuse', '--links')
                (products / 'links.kbt').replace(BUILD / 'links.kbt')
            else:
                (BUILD / 'links.kbt').unlink(missing_ok=True)
        run('continuations.py', '--reuse')
        (products / 'next.kbw').replace(BUILD / 'next.kbw')
    print('Filtered comparison only:', BUILD)


if __name__ == '__main__':
    main()
