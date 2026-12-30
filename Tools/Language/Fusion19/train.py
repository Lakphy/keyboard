"""Listwise supervision with optional distillation restricted to retrieved words."""
import struct
import sys
from pathlib import Path
import numpy as np
import torch
from torch import nn

width = 80
record = np.dtype([('features', '<f2', (32,)), ('key', '<u8')])

def teachers(directory, scores):
    groups = []
    for row, response in zip((directory / 'teacher.tsv').open(), Path(scores).open(), strict=True):
        left, *terms = row.strip().split('\t')
        prefix, *values = response.strip().split('\t')
        if left != prefix or len(terms) != len(values):
            raise ValueError('Teacher cache mismatch')
        # A mild length penalty correction for tokenized multi-character spans.
        groups.append({int.from_bytes(w.encode('utf-16-be'),'big'): float(v)/(len(w)**0.55)
                       for w,v in zip(terms,values) if np.isfinite(float(v))})
    return groups

def load(path, groups):
    data = np.memmap(path, mode='r', dtype='u1')
    rows, pos = [], 0
    while pos < len(data):
        domain, y, n, t = struct.unpack_from('<iiii', data, pos)
        if not 0 <= y < n <= width or not 0 <= domain <= 3:
            raise ValueError('Invalid group')
        pos += 16
        rows.append((domain,y,n,t,pos))
        pos += n * record.itemsize
    if pos != len(data):
        raise ValueError('Partial data')
    x = np.zeros((len(rows),width,32), np.float16)
    soft = np.full((len(rows),width), -10000., np.float32)
    for i,(domain,y,n,t,offset) in enumerate(rows):
        items = np.frombuffer(data, dtype=record, count=n, offset=offset)
        x[i,:n] = items['features']
        if t >= 0 and domain < 2:
            for j,key in enumerate(items['key']):
                val = groups[t].get(int(key))
                if val is not None:
                    soft[i,j] = val
    d,y,n,_,_ = np.array(rows).T
    return d,y,x,n,soft

def train(directory,scores,steps=3000,distill=.32):
    torch.manual_seed(1907)
    torch.set_num_threads(4)
    rng = np.random.default_rng(1907)
    d,y,x,n,soft = load(directory/'features', teachers(directory,scores))
    train_ids = np.flatnonzero(d < 2)
    test = np.flatnonzero(d >= 2)
    covered = (soft > -10000).sum(1) >= 2
    print('train',len(train_ids),'dev',len(test),'distilled',covered.sum(),flush=True)
    device = 'mps' if torch.backends.mps.is_available() else 'cpu'
    model = nn.Sequential(nn.Linear(32,16),nn.ReLU(),nn.Linear(16,1)).to(device)
    opt = torch.optim.AdamW(model.parameters(),lr=.009)
    scheduler = torch.optim.lr_scheduler.CosineAnnealingLR(opt, steps, eta_min=.0006)
    for it in range(steps):
        ids = rng.choice(train_ids,256)
        def tensor(a):
            return torch.as_tensor(a,device=device)
        inp = tensor(x[ids].astype('f'))
        logits = model(inp).squeeze(-1)
        mask = tensor(np.arange(width)[None,:] < n[ids,None])
        supervised = nn.functional.cross_entropy(logits.masked_fill(~mask,-10000.),tensor(y[ids]))
        teacher = tensor(soft[ids])
        overlap = logits.masked_fill(teacher == -10000,-10000.)
        target = (teacher/1.35).softmax(-1)
        valid = tensor(covered[ids].astype('f'))
        auxiliary = -((target * overlap.log_softmax(-1)).sum(-1)*valid).sum()/valid.sum().clamp(min=1)
        loss = supervised + distill * auxiliary
        opt.zero_grad(set_to_none=True)
        loss.backward()
        opt.step()
        scheduler.step()
        if it%500 == 0 or it == steps-1:
            print(it,float(supervised.detach().cpu()),float(auxiliary.detach().cpu()),flush=True)
    model.cpu()
    with torch.no_grad():
        if len(test):
            scores = model(torch.from_numpy(x[test].astype('f'))).squeeze(-1).numpy()
            scores[np.arange(width)[None,:] >= n[test,None]] = -np.inf
            print('dev conditional top1', (scores.argmax(-1)==y[test]).mean())
        parts = [model[0].weight.T, model[0].bias,model[2].weight,model[2].bias]
        if not all(t.isfinite().all() for t in parts):
            raise ValueError('Invalid output')
        (directory/'mix.kbj').write_bytes(b'KBJ1'+b''.join(t.numpy().astype('<f4').tobytes() for t in parts))

if __name__ == '__main__':
    train(Path(sys.argv[1]),sys.argv[2],int(sys.argv[3]) if len(sys.argv)>3 else 3000,
          float(sys.argv[4]) if len(sys.argv)>4 else .32)
