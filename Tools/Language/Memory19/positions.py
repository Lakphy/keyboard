"""Build causal word/first-character pairs from verified public training text only."""
from collections import Counter
from itertools import islice
from pathlib import Path
import sys, re
import numpy as np
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from NextRank.samples import CHAT, ARTICLES, SOURCES, ZH, articles, chat, verify, lexicon
base=Path(sys.argv[1])
vocab=lexicon()
source=CHAT/'source/lccc_base_train.jsonl.gz'
verify(source,SOURCES[source.name][1])
verify(ARTICLES/'zh.txt',ZH)
chars,words=Counter(),Counter()
def emit(f, stream, limit):
    n=0
    for row in stream:
        left=''
        for word in row:
            if len(left)>=4 and 2<=len(word)<=4 and word in vocab:
                words[word]+=1
                chars.update(word)
                f.write(left[-48:]+'\t'+word+'\n')
                n+=1
            left+=word
        if n>=limit: break
    print(n,flush=True)
with (base/'pairs.tsv').open('w') as out:
    emit(out,chat(source),2600000)
    emit(out,articles(ARTICLES/'zh.txt'),2300000)
def serial(v):
    value=0
    for ch in v: value=(value<<16)+ord(ch)
    return value
charlist=['\0']+[c for c,n in chars.most_common(8191)]
while len(charlist)<8192:
    keep=set(charlist)
    charlist.extend(chr(i) for i in range(0x4e00,0xa000) if chr(i) not in keep)
    charlist=charlist[:8192]
wordlist=[w for w,n in words.most_common(32768)]
assert len(wordlist)==32768 and all(re.fullmatch('[一-鿿]{2,4}',w) for w in wordlist)
np.array([ord(x) for x in charlist],'<u2').tofile(base/'chars')
np.array([serial(x) for x in wordlist],'<u8').tofile(base/'terms')
tokens={c:i for i,c in enumerate(charlist)}
idx={w:i for i,w in enumerate(wordlist)}
with (base/'pairs.tsv').open() as stream, (base/'data').open('wb') as out:
    buf=[]
    for line in stream:
        l,w=line.rstrip().split('\t')
        if w not in idx:continue
        buf.append([idx[w],tokens.get(w[0],0)] + [tokens.get(c,0) for c in reversed(l)] + [0]*(48-len(l)))
        if len(buf)==8192:
            np.array(buf,'<u2').tofile(out);buf=[]
    if buf:np.array(buf,'<u2').tofile(out)
print('encoded',(base/'data').stat().st_size//100,flush=True)
