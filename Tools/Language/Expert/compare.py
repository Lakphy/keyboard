"""Offline comparison on public TSV tasks: domain, target, left context, initials."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import subprocess
from time import perf_counter_ns

import numpy as np

from project import cache, open_teacher, prepare


def score(session, ids, context, words):
    # Prefixes form a tree. Only ancestors and the node itself are visible,
    # so one forward pass scores the entire candidate pool.
    nodes = [2, *(ids.get(c, 1) for c in context[-64:])]
    parent = list(range(-1, len(nodes)-1))
    positions = list(range(len(nodes)))
    trie = {'': len(nodes)-1}
    steps, candidates = [], []
    for word in words:
        steps.append([])
        candidates.append([ids[c] for c in word])
        for j in range(len(word)):
            prefix = word[:j]
            if prefix not in trie:
                trie[prefix] = len(nodes)
                previous = trie[prefix[:-1]]
                parent.append(previous)
                positions.append(positions[previous]+1)
                nodes.append(ids[prefix[-1]])
            steps[-1].append(trie[prefix])
    visible = np.eye(len(nodes), dtype=bool)
    for i in range(1, len(nodes)):
        visible[i] |= visible[parent[i]]
    feed = dict(**cache(), nodes=np.array(nodes), positions=np.array(positions), visible=visible,
                candidates=np.array(candidates), steps=np.array(steps),
                lengths=np.array(list(map(len, words))))
    return session.run(['scores'], feed)[0]


def evaluate(args):
    if args.fetch:
        prepare(args.work/'teacher')
    session, ids = open_teacher(args.work/'teacher',args.threads)
    tasks = [line.split('\t') for line in args.tasks.read_text(encoding='utf8').splitlines()]
    if not tasks or any(len(row) != 4 for row in tasks):
        raise ValueError('Expected TSV columns: domain, target, left context, initials')
    if args.limit:
        # Subsample by the input only. The correct answer is not in the seed.
        tasks.sort(key=lambda task: sha256('\t'.join(task[2:]).encode()).digest())
        tasks = tasks[:args.limit]
    text = ''.join(f'{context}\t{letters}\n' for _,_,context,letters in tasks)
    base = args.baseline_dir
    engine = subprocess.run([args.tool, 'check-correction', base/'pinyin.kbd', base/'contexts.kbl'],
                            text=True, input=text, stdout=subprocess.PIPE, check=True)
    times = []
    hits = np.zeros(3, dtype=np.int64)
    covered, scored = 0, 0
    for (_,target,context,letters), line in zip(tasks,engine.stdout.splitlines(),strict=True):
        words = json.loads(line)[1]
        covered += target in words
        first = words[0] if words else ''
        raw = blended = first
        group = [(i,w) for i,w in enumerate(words) if len(w)==len(letters) and all(c in ids for c in w)]
        if 2 <= len(letters) <= 4 and len(group) >= 2 and group[0][0] == 0:
            start = perf_counter_ns()
            scores = score(session,ids,context,[w for _,w in group])
            times.append((perf_counter_ns()-start)/1e6)
            raw = group[np.argmax(scores)][1]
            blended = group[np.argmax(scores-0.2*np.array([i for i,_ in group]))][1]
            scored += 1
        hits += np.array([first,raw,blended]) == target
    print(json.dumps({
        'tasks': len(tasks), 'eligible': scored, 'oracle_top9': covered,
        'baseline_top1': int(hits[0]), 'msime_top1': int(hits[1]), 'msime_rank_penalty_top1': int(hits[2]),
        'threads': args.threads,
        'msime_ms_p50_p95_p99': np.percentile(times,[50,95,99]).round(3).tolist() if times else None,
    },indent=2))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('work', type=Path)
    parser.add_argument('--tasks', type=Path, required=True)
    parser.add_argument('--baseline-dir', type=Path, required=True)
    parser.add_argument('--tool', type=Path, default=Path('.build/release/keyboard-tool'))
    parser.add_argument('--limit', type=int, default=0)
    parser.add_argument('--threads', type=int, default=1)
    parser.add_argument('--fetch',action='store_true',help='Download pinned teacher files if missing')
    evaluate(parser.parse_args())
