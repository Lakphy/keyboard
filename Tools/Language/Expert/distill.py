"""Fit a short memory approximation of the expert's full-prefix hidden state."""
import argparse
import gzip
from itertools import islice
import json
from pathlib import Path
import re
import time
import numpy as np
from project import WORK, verify, SOURCES, cache, open_teacher


def examples(ids):
    def sentences():
        dialogue = WORK/'source/lccc_base_train.jsonl.gz'
        written = WORK/'source/cn.txt'
        for path in [dialogue,written]:
            verify(path,SOURCES[path.name][1])
        with gzip.open(dialogue,'rt',encoding='utf8') as stream:
            for line in islice(stream,120000,180000):
                yield '|'.join(json.loads(line)).replace(' ','')
        yield None
        with written.open(encoding='utf8') as stream:
            yield from stream
    pending = []
    count, limit = 0, 10500
    for line in sentences():
        if line is None:
            count, limit = 0, 8000
        elif count < limit:
            for seq in re.findall('[一-鿿]{8,24}',line):
                if all(c in ids for c in seq):
                    count += 1
                    pending.append(seq)
                    if len(pending) == 10:
                        yield pending
                        pending=[]
                    if count == limit: break
        elif limit==8000:
            break


def fit(path, threads):
    teacher, ids = open_teacher(path/'teacher',threads)
    contexts = np.load(path/'contexts.npy')
    lookup = {c:i for i,c in enumerate(contexts)}
    block, stream, mean = [], [], []
    t = time.monotonic()

    def run(batch):
        sizes = np.array([len(s)+1 for s in batch])
        tokens = np.array([token for s in batch for token in [2, *(ids[c] for c in s)]])
        count = len(tokens)
        group = np.repeat(np.arange(len(batch)),sizes)
        matrix = (group[:,None] == group[None,:]) & np.tri(count,dtype=bool)
        feed = dict(**cache(), nodes=tokens, positions=np.arange(count)-np.repeat(sizes.cumsum()-sizes,sizes),
                    visible=matrix, candidates=np.array([[2]]), steps=np.array([[0]]), lengths=np.array([1]))
        return teacher.run(['next_h'],feed)[0]

    for it, batch in enumerate(examples(ids)):
        pos = 0
        hidden = run(batch)
        for text in batch:
            rows=[]
            for j in range(1,len(text)+1):
                left=text[:j]
                at=next(lookup[left[-k:]] for k in (3,2,1) if left[-k:] in lookup)
                rows.append(at)
                if j>=4:
                    block.append((at,rows[-2],rows[-3]))
                    mean.append((rows[max(0,j-14):j-2]+[0]*12)[:12])
                    stream.append(hidden[pos+j])
            pos+=len(text)+1
        if it%250==0: print('examples',it,len(stream),round(time.monotonic()-t,2),flush=True)
    np.save(path/'teacher-states.npy',np.asarray(stream,dtype='f2'))
    np.save(path/'recent.npy',np.asarray(block,dtype='u4'))
    np.save(path/'older.npy',np.asarray(mean,dtype='u4'))


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('work',type=Path)
    parser.add_argument('--threads',type=int,default=3)
    args=parser.parse_args()
    fit(args.work,args.threads)
