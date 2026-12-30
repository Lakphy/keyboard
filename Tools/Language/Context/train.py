"""Train the on-device single-block causal model. Only verified public training streams."""
from collections import Counter
from itertools import islice
from pathlib import Path
import gzip
import json
import re
import sys
import time

import numpy as np
import torch
from torch import nn

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from articles import verify
from corpus import ROOT, SOURCES, WORK as CHAT
from topics import WORK as ARTICLES, ZH

D, H, N, T = 96, 192, 4096, 48
SLOPES = [0.025, 0.12, 0.35, 0.8]
WORK = ROOT / 'build' / 'context'


def chat(path):
    with gzip.open(path, 'rt', encoding='utf-8') as stream:
        for line in stream:
            for text in json.loads(line):
                yield from re.findall('[一-鿿]{5,}', text.replace(' ', ''))


def articles(path):
    with path.open(encoding='utf-8') as stream:
        for text in stream:
            if len(text.strip()) >= 5:
                yield text.strip()


def corpus():
    path = CHAT / 'source/lccc_base_train.jsonl.gz'
    verify(path, SOURCES[path.name][1])
    verify(ARTICLES / 'zh.txt', ZH)
    rows = list(dict.fromkeys(row[:T+1] for src in (chat(path), articles(ARTICLES / 'zh.txt'))
                              for row in islice(src, 320000)))
    counter = Counter(''.join(rows))
    tokens = ['\0'] + [c for c, _ in counter.most_common(N - 1)]
    index = {ch: k for k, ch in enumerate(tokens)}
    rng = np.random.default_rng(1701)
    rng.shuffle(rows)
    data = np.zeros((len(rows), T + 1), dtype=np.int32)
    lengths = np.empty(len(rows), dtype=np.int64)
    for i, row in enumerate(rows):
        data[i, :len(row)] = [index.get(c, 0) for c in row]
        lengths[i] = len(row) - 1
    print('rows / positions / vocab', len(rows), lengths.sum(), len(tokens), flush=True)
    return tokens, data, lengths


class Block(nn.Module):
    def __init__(self):
        super().__init__()
        self.e = nn.Embedding(N, D)
        self.attn = nn.Sequential(nn.LayerNorm(D), nn.Linear(D, 3 * D))
        self.ff = nn.Sequential(nn.Linear(D, H), nn.ReLU(), nn.Linear(H, D))
        self.out = nn.Linear(D, N)
        age = torch.arange(T)[:, None] - torch.arange(T)[None, :]
        self.register_buffer('mask', (-age * torch.tensor(SLOPES)[:, None, None])
                             .masked_fill(age < 0, -1e5))

    def forward(self, ids, positions):
        x = self.e(ids)
        b = x.size(0)
        q, k, v = self.attn(x).reshape(b, T, 3, 4, D // 4).permute(2, 0, 3, 1, 4).unbind()
        weights = (q @ k.transpose(2, 3)) * ((D // 4) ** -0.5) + self.mask
        x = x + (weights.softmax(-1) @ v).transpose(1, 2).reshape(b, T, D)
        x = x.reshape(-1, D).index_select(0, positions)
        return self.out(x + self.ff(x))


def main():
    WORK.mkdir(parents=True, exist_ok=True)
    torch.manual_seed(1701)
    tokens, data, lengths = corpus()
    device = 'mps' if torch.backends.mps.is_available() else 'cpu'
    torch.set_num_threads(4)
    net = Block().to(device)
    steps, batch, picks = 16000, 128, 8
    optimizer = torch.optim.AdamW(net.parameters(), lr=0.003)
    lr = torch.optim.lr_scheduler.OneCycleLR(optimizer, 0.004, steps, pct_start=.06)
    rng = np.random.default_rng(1831)
    since = time.time()
    for i in range(1, steps + 1):
        idx = rng.integers(4096, len(data), batch)
        pos = (rng.random((batch, picks)) * lengths[idx, None]).astype(np.int64)
        target = data[idx[:, None], pos + 1].ravel().astype(np.int64)
        locations = (pos + np.arange(batch)[:, None] * T).ravel()
        logits = net(torch.tensor(data[idx, :-1], device=device), torch.tensor(locations, device=device))
        loss = nn.functional.cross_entropy(logits, torch.tensor(target, device=device), ignore_index=0)
        optimizer.zero_grad(set_to_none=True)
        loss.backward()
        nn.utils.clip_grad_norm_(net.parameters(), 1.)
        optimizer.step()
        lr.step()
        if i in (1, 20) or i % 100 == 0:
            print(i, float(loss.detach().cpu()), round(time.time() - since, 2), flush=True)
        if i % 400 == 0:
            with torch.no_grad():
                ids = np.arange(512)
                last = lengths[ids] - 1
                valid = net(torch.tensor(data[ids, :-1], device=device),
                            torch.tensor(last + ids * T, device=device)).cpu()
                print('validation top1', float((valid.argmax(-1) ==
                      torch.tensor(data[ids, last + 1])).float().mean()), flush=True)
                torch.save(({k: v.detach().cpu() for k, v in net.state_dict().items()}, tokens, i), WORK / 'checkpoint.pt')


if __name__ == '__main__':
    main()
