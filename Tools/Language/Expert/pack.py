"""Produce KBE2, a bounded lookup of contextual logits derived from the 25M expert."""
import argparse
from pathlib import Path
import struct
import numpy as np

CHAR_MIN, CHAR_END = 0x4e00, 0xa000
MASK = (1 << 64) - 1
FACTOR = 0x9e3779b97f4a7c15


def encode(word):
    return int.from_bytes(word.encode('utf-16-be'), 'big')


def pack_rows(file, rows, order, width=448):
    for start in range(0,len(order),1024):
        batch = rows[order[start:start+1024]]
        if width == 64:
            batch = batch.reshape(-1,64)
        peak = np.max(np.abs(batch[:,:width]),axis=1)
        scale = np.maximum(peak / 127, 1e-10)
        assert np.isfinite(batch).all()
        quant = np.rint(batch[:,:width] / scale[:,None]).clip(-127,127).astype('i1')
        fields = [('scale','<f4')]
        if width == 448:
            fields.append(('z','<f4'))
        record = np.empty(len(batch), dtype=fields + [('v','i1',width)])
        record['scale'] = scale
        if width == 448:
            record['z'] = batch[:,448] if batch.shape[1]==449 else 0
        record['v'] = quant
        file.write(record.tobytes())


def pack(base, output):
    tokens = np.load(base/'chars.npy')
    contexts = np.load(base/'contexts.npy')
    states = np.load(base/'states.npy',mmap_mode='r')
    weights = np.load(base/'weights.npy',mmap_mode='r')
    prefix = np.load(base/'prefix.npy',mmap_mode='r')
    readout = np.load(base/'readout.npy',mmap_mode='r')
    n = len(tokens)
    assert (contexts[1:1+n]==tokens).all()
    assert states.shape==(len(contexts),449) and weights.shape==(n,448)
    assert prefix.shape==(len(contexts),3,64) and readout.shape==(n,64)
    assert contexts[0]=='' and n<65535 and len(set(contexts))==len(contexts)
    direct = np.zeros(CHAR_END-CHAR_MIN,dtype='<u2')
    for i,token in enumerate(tokens):
        direct[ord(token)-CHAR_MIN] = i+1
    keys = np.array([encode(c) for c in contexts[n+1:]],dtype='<u8')
    buckets = (keys*np.uint64(FACTOR))>>48
    order = np.argsort(buckets,kind='stable')
    sizes = np.bincount(buckets.astype('i4'),minlength=65536)
    assert max(sizes)<=32
    directory = np.cumsum(np.r_[0,sizes],dtype='<u4')
    provenance = Path(__file__).with_name('model.json').read_bytes()
    with output.open('wb') as f:
        f.write(struct.pack('<4sIIII',b'KBE2',n,len(keys),448,len(provenance)))
        f.write(direct.tobytes())
        f.write(directory.tobytes())
        f.write(keys[order].tobytes())
        indices = np.r_[np.arange(n+1),order+n+1]
        pack_rows(f,states,indices)
        pack_rows(f,weights,np.arange(n))
        pack_rows(f,prefix,indices,64)
        pack_rows(f,readout,np.arange(n),64)
        f.write(provenance)


if __name__=='__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('work',type=Path)
    parser.add_argument('output',type=Path)
    args=parser.parse_args()
    pack(args.work,args.output)
