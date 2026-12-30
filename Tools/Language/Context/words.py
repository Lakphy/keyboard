"""Train an independent whole-word projection from the frozen character encoder."""
import hashlib

from train import Block, ROOT, WORK, D, torch, nn, np, Counter, time

W = 8192


def records():
    for n in (0, 1):
        with (ROOT / f'build/neural/positions-{n}.tsv').open(encoding='utf-8') as stream:
            for line in stream:
                _, held, text, _, word = line.rstrip().split('\t')
                if held == '0':
                    yield text, word


def main():
    torch.manual_seed(2701)
    state, chars, _ = torch.load(WORK / 'checkpoint.pt', weights_only=True)
    encoder = Block()
    encoder.load_state_dict(state)
    for n, digest in enumerate(['4805982b57f20be119575cc051a27c1bc45a8fe268639e376d0d9f08dc4ec2d0',
                                '732c2eadba206f16cacf1b3a0598655f1ef22718169d572abbd4995e6a5202a0']):
        with (ROOT / f'build/neural/positions-{n}.tsv').open('rb') as stream:
            if hashlib.file_digest(stream, 'sha256').hexdigest() != digest:
                raise ValueError('Unverified training split')
    vocab = Counter(word for _, word in records())
    words = [w for w, _ in vocab.most_common(W)]
    index = {c: i for i, c in enumerate(chars)}
    classes = {w: i for i, w in enumerate(words)}
    n = sum(vocab[w] for w in words)
    data = np.zeros((n, 12), dtype=np.int32)
    target = np.empty(n, dtype=np.int64)
    i = 0
    for text, word in records():
        if word in classes:
            x = [index.get(c, 0) for c in text[-12:]]
            data[i, -len(x):] = x
            target[i] = classes[word]
            i += 1
    print(n, 'word samples', flush=True)
    device = 'mps' if torch.backends.mps.is_available() else 'cpu'
    torch.set_num_threads(4)
    encoder.to(device)
    features = []
    with torch.no_grad():
        for start in range(0, n, 4096):
            ids = torch.tensor(data[start:start+4096], device=device)
            x = encoder.e(ids)
            b = len(ids)
            q, k, v = encoder.attn(x).reshape(b, 12, 3, 4, D // 4).permute(2, 0, 3, 1, 4).unbind()
            s = (q[:, :, -1:] @ k.transpose(2, 3)) * ((D // 4) ** -0.5) + encoder.mask[:, -1:, -12:]
            s = s.masked_fill((ids == 0)[:, None, None, :], -1e5)
            h = x[:, -1] + (s.softmax(-1) @ v).reshape(b, D)
            features.append((h + encoder.ff(h)).cpu().numpy())
    features = np.concatenate(features)
    head = nn.Linear(D, W).to(device)
    steps = 8200
    optim = torch.optim.AdamW(head.parameters(), lr=.003)
    lr = torch.optim.lr_scheduler.OneCycleLR(optim, .004, steps, pct_start=.08)
    rng = np.random.default_rng(2701)
    start = time.time()
    for i in range(steps):
        choices = rng.integers(n, size=384)
        logits = head(torch.tensor(features[choices], device=device))
        loss = nn.functional.cross_entropy(logits, torch.tensor(target[choices], device=device))
        optim.zero_grad(set_to_none=True)
        loss.backward()
        optim.step()
        lr.step()
        if (i + 1) % 500 == 0:
            print(i + 1, float(loss.detach().cpu()), round(time.time() - start, 2), flush=True)
    torch.save((head.cpu().state_dict(), words), WORK / 'words.pt')


if __name__ == '__main__':
    main()
