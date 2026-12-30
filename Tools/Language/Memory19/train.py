"""Last-position causal cross-attention with a shared character memory.
Only the next token is ever requested, so no intermediate position needs
its own FFN or query. Both heads learn from the same word boundaries.
"""
from pathlib import Path
import sys, time, math, struct
import torch
from torch import nn
import numpy as np

D, T, C, W, G, L = 128, 48, 8192, 32768, 65536, 4

class Layer(nn.Module):
    def __init__(self):
        super().__init__()
        self.q=nn.Linear(D,D,bias=False)
        self.proj=nn.Linear(D,D,bias=False)
        self.ff=nn.Sequential(nn.Linear(D,2*D),nn.ReLU(),nn.Linear(2*D,D))

    def forward(self,x,k,v,mask):
        q=self.q(nn.functional.layer_norm(x,(D,))).view(-1,4,1,32)
        a=((q @ k.transpose(2,3))*(32**-.5)+mask).softmax(-1)
        x=x+self.proj((a @ v).reshape(-1,D))
        return x+self.ff(nn.functional.layer_norm(x,(D,)))

class Model(nn.Module):
    def __init__(self):
        super().__init__()
        self.bank=nn.Embedding(C,3*D,padding_idx=0)
        self.local=nn.Embedding(G,D,padding_idx=0)
        nn.init.normal_(self.local.weight,std=.12)
        self.gate=nn.Parameter(torch.zeros(D))
        self.layers=nn.ModuleList([Layer() for _ in range(L)])
        self.head=nn.Linear(D,W+C)
        self.register_buffer('bias',-torch.tensor([.025,.12,.35,.8]).view(1,4,1,1)*torch.arange(T))

    def forward(self,ids,grams):
        bank=self.bank(ids)
        k,v=(r.view(-1,T,4,32).transpose(1,2) for r in bank[:,:,D:].chunk(2,dim=2))
        x=bank[:,0,:D]+self.local(grams).sum(1)*self.gate.sigmoid()
        mask=self.bias.masked_fill((ids==0)[:,None,None,:],-1e4)
        for layer in self.layers: x=layer(x,k,v,mask)
        return self.head(nn.functional.layer_norm(x,(D,)))

def export(net,folder):
    def vec(t):
        return t.detach().cpu().numpy().astype('<f4')
    with (folder/'memory.tmp').open('wb') as f:
        f.write(struct.pack('<4s6I',b'KMM1',D,T,C,W,G,L))
        for name in ('chars','terms'):f.write((folder/name).read_bytes())
        def quant(t):
            w=vec(t)
            s=np.maximum(np.abs(w).max(axis=1)/127,1e-10)
            s.tofile(f)
            np.rint(w/s[:,None]).clip(-127,127).astype('i1').tofile(f)
        quant(net.bank.weight.reshape(-1,D))
        quant(net.local.weight*net.gate.sigmoid())
        for layer in net.layers:
            for p in layer.parameters(): vec(p).tofile(f)
        vec(net.head.bias).tofile(f)
        quant(net.head.weight)
    (folder/'memory.tmp').replace(folder/'memory.kbm')

def main(folder,steps,batch):
    torch.manual_seed(19041)
    torch.set_num_threads(3)
    device='mps' if torch.backends.mps.is_available() else 'cpu'
    d=np.memmap(folder/'data','<u2','r').reshape(-1,T+2)
    net=Model().to(device)
    print(device,'positions',len(d),'params',sum(p.numel() for p in net.parameters()),flush=True)
    opt=torch.optim.AdamW(net.parameters(),lr=.002)
    lr=torch.optim.lr_scheduler.OneCycleLR(opt,.003,steps,pct_start=.08)
    rng=np.random.default_rng(1911)
    timer=time.time()
    for i in range(1,steps+1):
        b=d[rng.integers(4096,len(d),batch)].astype('i4')
        ids=b[:,2:].copy()
        g=(ids[:,0]*313+ids[:,1])%G
        grams=np.stack([g,(g*313+ids[:,2])%G],axis=1)
        grams[rng.random(grams.shape)<.18]=0
        logits=net(torch.as_tensor(ids,device=device),torch.as_tensor(grams,device=device))
        label=torch.as_tensor(b[:,:2].astype('i8'),device=device)
        word=nn.functional.cross_entropy(logits[:,:W],label[:,0])
        char=nn.functional.cross_entropy(logits[:,W:],label[:,1],ignore_index=0)
        loss=word+.35*char
        opt.zero_grad(set_to_none=True)
        loss.backward()
        nn.utils.clip_grad_norm_(net.parameters(),1.)
        opt.step()
        lr.step()
        if i<=3 or i%100==0:
            print(i,round(float(word.detach().cpu()),4),round(float(char.detach().cpu()),4),round(time.time()-timer,2),flush=True)
        if i%1000==0 or i==steps: export(net,folder)
    torch.save(net.cpu().state_dict(),folder/'checkpoint.pt')

if __name__=='__main__':
    main(Path(sys.argv[1]),int(sys.argv[2]),int(sys.argv[3]))
