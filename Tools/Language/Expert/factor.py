"""Reduced-rank ridge distillation of the full-prefix adjustment.

Fit one residual per text position, including interior characters. Corpus
selection and fitting never consult an evaluation label or candidate pool.
"""
import argparse
from pathlib import Path

import numpy as np

D = 448
K = 64


def features(window, states):
    # Last two suffix contexts and the mean of up to twelve preceding
    # contexts. Zero padding is excluded from the mean.
    recent, older = window
    past = np.zeros((len(older), D), 'f')
    for j in range(older.shape[1]):
        past += states[older[:, j]] * (older[:, j:j+1] > 0)
    return np.concatenate((states[recent[:, 0]], states[recent[:, 1]],
                           past / (older > 0).sum(1, keepdims=True)), axis=-1).astype('f')


def fit(work):
    states = np.load(work/'states.npy', mmap_mode='r')[:,:D]
    target = np.load(work/'teacher-states.npy', mmap_mode='r')
    labels = np.load(work/'weights.npy')
    recent = np.load(work/'recent.npy')
    older = np.load(work/'older.npy')
    # Small matrices retain the sufficient statistics. No full activation
    # matrix needs to be materialized in memory during this step.
    total = np.zeros((D*4+1, D*4+1), 'd')
    for i in range(0,len(target),2048):
        block = slice(i, i+2048)
        x = features((recent[block],older[block]), states)
        y = target[block].astype('f') - x[:,:D]
        data = np.column_stack((x, y, np.ones(len(x),dtype='f'))).astype('d')
        total += data.T @ data
    mean = total[:-1,-1] / len(target)
    cov = total[:-1,:-1]/len(target) - np.outer(mean,mean)
    a, b = cov[:3*D,:3*D], cov[:3*D,3*D:]
    reg = 0.10 * np.trace(a) / len(a)
    g = np.linalg.solve(a+reg*np.eye(len(a)), b)
    # Keep the highest-variance, jointly predicted channels. The compact
    # readout is shared between every candidate and all positions.
    vals, basis = np.linalg.eigh(g.T @ a @ g)
    v = basis[:,-K:]
    print('training positions',len(target),'predicted variance retained',vals[-K:].sum()/vals.sum())
    g = g @ v
    bias = mean[3*D:] @ v - mean[:3*D] @ g
    projected = [states @ g[i*D:(i+1)*D].astype('f') for i in range(3)]
    projected[0] += bias.astype('f')
    np.save(work/'prefix.npy',np.stack(projected,axis=1))
    np.save(work/'readout.npy',labels @ v.astype('f'))


if __name__=='__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('work',type=Path)
    args=parser.parse_args()
    fit(args.work)
