"""Anonymous developer replay. The blind test has separate, fixed selection rules."""
import sys
from collections import Counter
from itertools import zip_longest

metrics = {}
def add(subset, target, before, after, scores):
    dst=metrics.setdefault(subset,Counter())
    dst['n']+=1
    dst['pool']+=int(target in scores or target in before)
    for k in (1,5,9):
        a = target in before[:k]
        b = target in after[:k]
        dst[f'old{k}']+=a
        dst[f'new{k}']+=b
        dst[f'gain{k}']+=b and not a
        dst[f'loss{k}']+=a and not b

with open(sys.argv[1]) as data,open(sys.argv[2]) as results:
    for fields,line in zip_longest((row.rstrip().split('\t') for row in data if len(row.split('\t')[1])>1),results):
        context,y,source,dataset,flag=fields
        d,target,raw,new,options=line.rstrip('\n').split('\t')
        assert y==target and d==flag
        scores={w:float(s) for w,s in (t.split('=') for t in options.split())}
        for group in ['all','novel' if flag=='1' else 'seen',source]:
            add(group,target,raw.split(),new.split(),scores)

print('group',*metrics['all'].keys(),sep='\t')
for group,data in metrics.items(): print(group,*data.values(),sep='\t')
