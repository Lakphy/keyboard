"""Summarize the exploratory, paired Qwen run. No text in published output."""
from collections import defaultdict
from hashlib import sha256
from pathlib import Path
import sys
import numpy as np

def main(dir):
    groups = (dir/'groups.tsv').read_bytes()
    assert sha256(groups).hexdigest() == '317dcf0cef059b4cef895f773c0f7433eeb5bf6ba7abd418ed8c6e2e9742d49e'
    events = np.loadtxt(dir/'optional-events',dtype=np.int64)
    assert events.shape == (1666,4) and np.isin(events,[0,1]).all()
    assert events[:,0].sum()==237 and events[:,2].sum()==295
    clusters = defaultdict(lambda: defaultdict(list))
    for row,record in zip(groups.decode().splitlines(),events,strict=True):
        domain,group = row.split()
        clusters[domain][group].append(record)
    assert sum(map(len,clusters.values()))==1292
    rng = np.random.default_rng(19019)
    print('source','n','k','old','new','gain','loss','delta_pp','low_pp','high_pp',sep='\t')
    for domain in ['all',*sorted(clusters)]:
        children = sorted(clusters) if domain=='all' else [domain]
        data = np.array([e for d in children for cluster in clusters[d].values() for e in cluster])
        trials = np.zeros((5000,5),dtype=np.int64)
        for d in children:
            counts = np.array([[len(c),*np.sum(c,axis=0)] for c in clusters[d].values()])
            for start in range(0,len(trials),100):
                ix = rng.integers(len(counts),size=(100,len(counts)))
                trials[start:start+100] += counts[ix].sum(axis=1)
        for i,k in ((0,5),(2,9)):
            old,new = data[:,i],data[:,i+1]
            delta = (trials[:,i+2]-trials[:,i+1])*100/trials[:,0]
            print(domain,len(data),k,old.sum(),new.sum(),(new>old).sum(),(new<old).sum(),
                  *(f'{x:.3f}' for x in [np.mean(new-old)*100,*np.percentile(delta,[2.5,97.5])]),sep='\t')

if __name__=='__main__':
    main(Path(sys.argv[1]))
