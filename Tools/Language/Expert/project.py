"""Offline MSIME re-ranking teacher. No training text, input events or state from a user."""
from collections import Counter
from pathlib import Path
import argparse
import gzip
from itertools import islice
import json
import os
import re
import sys
import tempfile
import time
from urllib.request import urlopen

import numpy as np
import onnxruntime as ort

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from articles import verify
from corpus import WORK, SOURCES, fetch

MODEL = '827d9ecae4fdfb8ac06d15fbcef827705a55f72ea5e39c96f805f2f1350ee58f'
TOKENS = 'd7fb2e70de9f0c2c65b822a8fbf604655bfef6d0dcd8f1975d73f1cd5ea7f038'
CONFIG = 'fdeb4f150fd6a9f937b130ccef4f3248436a9b783202e125fd0a2d1fe3661283'
PINYIN = '816c7020b7d2f759bad7977a78408b3c0e18dd6cc303f748a8fb1204330ed63d'
URL = ('https://huggingface.co/msime/pinyin-ime-keystroke-reranker-25M/resolve/'
       '9ce963999bd40ebede9f73f7e39a200e8d50f25e/')


def prepare(folder, training=False):
    """Explicit offline setup only. Never replace existing files."""
    folder.mkdir(parents=True,exist_ok=True)
    for local, remote, digest in [('teacher.ort','lm_step.ort',MODEL), ('vocab.json','vocab.json',TOKENS),
                                  ('model.json','model.json',CONFIG)]:
        dest = folder / local
        if not dest.exists():
            if os.environ.get("KEYBOARD_OFFLINE") == "1":
                raise FileNotFoundError(f"Missing {dest}. Restore the archived teacher first.")
            with tempfile.TemporaryDirectory(dir=folder) as tmp:
                candidate = Path(tmp)/local
                with urlopen(URL+remote+'?download=true', timeout=180) as response:
                    candidate.write_bytes(response.read())
                verify(candidate,digest)
                candidate.replace(dest)
        verify(dest,digest)
    if training:
        root = WORK / 'source'
        root.mkdir(parents=True,exist_ok=True)
        for name in ('cn.txt','lccc_base_train.jsonl.gz'):
            fetch(root,name)


def suffixes(known):
    # Select contexts independently of the evaluation domains. Frequency in
    # training and pronunciation coverage both matter for domain transfer.
    source = WORK / 'source/lccc_base_train.jsonl.gz'
    verify(source, SOURCES[source.name][1])
    verify(Path('Data/pinyin.tsv'), PINYIN)
    grams = [Counter(), Counter()]
    with gzip.open(source, 'rt', encoding='utf8') as f:
        for line in islice(f, 120000):
            for span in re.findall('[一-鿿]{2,}', '|'.join(json.loads(line)).replace(' ','')):
                for i in (2,3):
                    grams[i-2].update(span[j:j+i] for j in range(len(span)-i+1))
    with open('Data/pinyin.tsv', encoding='utf8') as f:
        for line in f:
            parts = line.rstrip().split('\t')
            if len(parts)==3 and 2<=len(parts[1])<=3:
                grams[len(parts[1])-2][parts[1]] += int(int(parts[2]) ** 0.5 * 0.75)
    yield ''
    yield from known
    for counter, limit in zip(grams, (58000,22000)):
        seen = 0
        for gram, count in counter.most_common():
            if all(c in known for c in gram):
                yield gram
                seen += 1
                if seen >= limit: break


def open_teacher(folder, threads):
    for name, h in [('teacher.ort', MODEL), ('vocab.json', TOKENS), ('model.json', CONFIG)]:
        verify(folder / name, h)
    options = ort.SessionOptions()
    options.intra_op_num_threads = threads
    options.add_session_config_entry('session.intra_op.allow_spinning','0')
    session = ort.InferenceSession(str(folder/'teacher.ort'), options, providers=['CPUExecutionProvider'])
    vocab = json.loads((folder/'vocab.json').read_text())['tokens']
    ids = {c:i for i,c in enumerate(vocab) if len(c)==1 and '一' <= c <= '鿿'}
    return session, ids


def cache(n=0):
    return dict(cache_k=np.zeros((8,8,n,56),'f'),cache_v=np.zeros((8,8,n,56),'f'),
                cache_h=np.zeros((n,448),'f'),cache_z=np.zeros(n,'f'))


def histories(session, ids, contexts):
    # One BOS per independent branch. Work on small blocks so
    # the dense attention matrix stays modest and has bounded allocation.
    out = np.empty((len(contexts),449),dtype='f')
    t = time.monotonic()
    for i in range(0,len(contexts),60):
        batch = contexts[i:i+60]
        lengths = np.array([len(s)+1 for s in batch])
        tokens = np.array([token for s in batch for token in [2, *(ids[c] for c in s)]])
        count = len(tokens)
        group = np.repeat(np.arange(len(batch)), lengths)
        mask = (group[:,None]==group[None,:]) & np.tri(count,dtype=bool)
        feed = dict(**cache(), nodes=tokens, positions=np.arange(count)-np.repeat(lengths.cumsum()-lengths,lengths),
                    visible=mask, candidates=np.array([[2]]), steps=np.array([[0]]), lengths=np.array([1]))
        h,z = session.run(['next_h','next_z'],feed)
        out[i:i+len(batch),:448] = h[lengths.cumsum()-1]
        out[i:i+len(batch),448] = z[lengths.cumsum()-1]
        if i%6000==0: print('suffixes',i, round(time.monotonic()-t,2),flush=True)
    return out


def projection(session, ids):
    # Read the licensed linear output projection through the graph's
    # single-character scoring API. Each basis vector is a cached hidden state.
    tokens = np.array(list(ids.values()))
    m = 4
    out = []
    feed = dict(**cache(m), nodes=np.array([2]), positions=np.array([0]),
                visible=np.ones((1,m+1),bool), candidates=tokens.repeat(m).reshape(-1,1),
                steps=np.tile(np.arange(m),len(ids)).reshape(-1,1), lengths=np.ones(m*len(ids),dtype='int64'))
    eye = np.eye(448,dtype='f')
    for i in range(0,448,m):
        feed['cache_h'] = eye[i:i+m]
        scores = session.run(['scores'],feed)[0]
        out.append(scores.reshape(-1,m))
    return np.concatenate(out,axis=1)


if __name__=='__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('work', type=Path)
    parser.add_argument('--threads',type=int,default=3)
    parser.add_argument('--fetch',action='store_true',help='Download pinned teacher and training files if missing')
    args=parser.parse_args()
    if args.fetch:
        prepare(args.work/'teacher',training=True)
    session, ids = open_teacher(args.work/'teacher',args.threads)
    contexts = list(suffixes(ids))
    print('contexts',len(contexts),'characters',len(ids),flush=True)
    np.save(args.work/'contexts.npy', contexts)
    np.save(args.work/'chars.npy',list(ids))
    states = histories(session,ids,contexts)
    np.save(args.work/'states.npy',states)
    weights = projection(session,ids)
    np.save(args.work/'weights.npy',weights)
