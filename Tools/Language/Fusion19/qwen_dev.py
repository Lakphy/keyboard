"""Deterministic subsample of earlier development replays for optional *live* inference."""
from hashlib import sha256
from itertools import zip_longest
import sys
samples=[]
with open(sys.argv[1]) as data,open(sys.argv[2]) as results:
    for fields,line in zip_longest((row.rstrip().split('\t') for row in data if len(row.split('\t')[1])>1),results):
        context,y,source,dataset,flag=fields
        d,target,raw,new,options=line.rstrip('\n').split('\t')
        assert y==target and d==flag
        if 4<=len(context)<=48 and new:
            samples.append((context,target,new))
for record in sorted(samples,key=lambda item: sha256(item[0].encode()).digest())[:1536]:
    print(*record,sep='\t')
