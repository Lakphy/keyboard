"""Fit a 32 -> 16 -> 1 listwise residual network from the two public streams."""
from pathlib import Path
import sys
import numpy as np
import torch
from torch import nn

SCALE = np.array([9,1,1,1, 3,1,1,14, 4,4,4,4, 5,17,1,3,
                  5,8,5,4, 6,6,1,4, 12,1,1,1, 1,3,3,9], dtype='f4')


def load(path, width=32, capacity=18):
    raw = np.memmap(path, dtype='<f4', mode='r')
    header = raw.view('<i4')
    n, offset = 0, 0
    while offset < len(raw):
        if len(raw) - offset < 4:
            raise ValueError('truncated feature header')
        domain, label, size, length = map(int, header[offset:offset+4])
        if not (0 <= domain < 4 and 2 <= size <= capacity and 0 <= label < size and 1 <= length <= 4):
            raise ValueError('invalid feature header')
        offset += 4 + size * width
        n += 1
    if offset != len(raw):
        raise ValueError('truncated feature row')
    x = np.zeros((n,capacity,width), dtype='f4')
    groups = np.empty((n, 4), dtype='i4')
    offset = 0
    for i in range(n):
        groups[i] = header[offset:offset+4]
        length = int(groups[i,2])
        offset += 4
        x[i,:length] = raw[offset:offset+length*width].reshape(length,width)
        offset += length*width
    return x, groups


def fit(folder, scale=SCALE, capacity=18, signature=b'KBF1'):
    width = len(scale)
    torch.set_num_threads(4)
    torch.manual_seed(273)
    rng = np.random.default_rng(273)
    x, g = load(folder / 'train.bin', width, capacity)
    x /= scale
    train = np.flatnonzero(g[:,0] < 2)
    check = np.flatnonzero(g[:,0] >= 2)
    print('fit / check', len(train),len(check), flush=True)
    device = 'mps' if torch.backends.mps.is_available() else 'cpu'
    model = nn.Sequential(nn.Linear(width,16), nn.ReLU(), nn.Linear(16,1)).to(device)
    opt = torch.optim.AdamW(model.parameters(), lr=.008)
    steps = 3800
    schedule = torch.optim.lr_scheduler.OneCycleLR(opt, .012, steps, pct_start=.1)
    def scores(idx):
        mask = torch.tensor(np.arange(capacity) >= g[idx,2:3], device=device)
        logits = model(torch.tensor(x[idx],device=device)).squeeze(-1)
        return logits.masked_fill(mask,-1e4)
    for i in range(1,steps+1):
        subset = rng.choice(train,512)
        target = torch.tensor(g[subset,1].astype('i8'),device=device)
        loss = nn.functional.cross_entropy(scores(subset),target)
        opt.zero_grad(set_to_none=True)
        loss.backward()
        opt.step()
        schedule.step()
        if i%500==0 or i==steps:
            with torch.no_grad():
                logits = scores(check).cpu().numpy()
                print(i, round(float(loss.detach().cpu()),4), 'check top1 hits', int((logits.argmax(1)==g[check,1]).sum()), flush=True)
    w,b,v,c = [z.detach().cpu().numpy().astype('<f4') for z in model.parameters()]
    output = folder/'fusion.kbf'
    output.write_bytes(signature+(w/scale).T.astype('<f4').tobytes()+b.tobytes()+v.tobytes()+c.tobytes())


if __name__ == '__main__':
    fit(Path(sys.argv[1]))
