"""Decode the distributed Int8 artifact with PyTorch for independent parity fixtures."""
import sys
from pathlib import Path
import numpy as np
import torch
from train import Model, C, D, T, G, W

@torch.no_grad()
def check(path):
    torch.set_num_threads(2)
    net = Model().eval()
    with Path(path).open('rb') as f:
        assert f.read(4)==b'KMM1'
        f.read(24)
        def read(n,dtype='<f4'):
            return np.fromfile(f,dtype,n)
        chars={chr(v):i for i,v in enumerate(read(C,'<u2'))}
        vocab=read(W,'<u8')
        def quant(n):
            scales=read(n)
            return torch.from_numpy(scales[:,None]*read(n*D,'i1').reshape(n,D))
        net.bank.weight.copy_(quant(C*3).reshape(C,3*D))
        net.local.weight.copy_(quant(G))
        net.gate.fill_(100)
        for p in net.layers.parameters():
            p.copy_(torch.from_numpy(read(p.numel())).reshape(p.shape))
        net.head.bias.copy_(torch.from_numpy(read(C+W)))
        net.head.weight.copy_(quant(C+W))
        assert not f.read()
    for text in ['我今天想吃','明天去上海','现在去学校','我要准备去图书馆看书','一二三龘四五六七八九十','今天天气很好我们准备一起去公园散步然后去超市买点东西'*2]:
        ids = ([chars.get(c,0) for c in reversed(text)]+[0]*T)[:T]
        g=(ids[0]*313+ids[1])%G
        grams=[g,(g*313+ids[2])%G]
        scores=net(torch.tensor([ids]),torch.tensor([grams]))[0]
        v,i=scores[:W].topk(1)
        term=int(vocab[i.item()]).to_bytes(8,'big').decode('utf-16-be').strip('\0')
        print(text,term,round(v.item(),6),round(scores[W+chars[term[0]]].item(),6),sep='\t')

if __name__=='__main__':
    check(sys.argv[1])
