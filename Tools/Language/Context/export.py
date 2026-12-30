"""Fold the embedding normalization and QKV projection into per-token int8 rows."""
import hashlib
import struct

import coremltools as ct
import numpy as np
import torch

from words import W
from train import Block, D, H, N, T, ROOT, WORK


def quantize(matrix):
    scale = np.maximum(np.abs(matrix).max(axis=1, keepdims=True), 1e-10) / 127
    return scale, np.rint(matrix / scale).astype('i1')


def export():
    net = Block()
    state, chars, steps = torch.load(WORK / 'checkpoint.pt', map_location='cpu', weights_only=True)
    assert steps == 16000 and len(chars) == N
    net.load_state_dict(state)
    net.eval()
    with torch.no_grad():
        x = net.e.weight
        q, k, v = net.attn(x).chunk(3, dim=1)
        scale, codes = quantize(torch.stack([x, q / (D // 4) ** 0.5, k, v], dim=1).reshape(-1, D).numpy())
    data = bytearray(np.asarray([ord(c) for c in chars], dtype='<u2').tobytes())
    data += scale.astype('<f4').tobytes() + codes.tobytes()
    for layer in [net.ff[0], net.ff[2]]:
        for param in [layer.weight, layer.bias]:
            data += param.detach().numpy().astype('<f4').tobytes()

    head, words = torch.load(WORK / 'words.pt', map_location='cpu', weights_only=True)
    assert len(words) == W and all(2 <= len(w) <= 4 for w in words)
    w = np.vstack([net.out.weight.detach().numpy(), head['weight'].numpy()])
    b = np.concatenate([net.out.bias.detach().numpy(), head['bias'].numpy()])
    scales, codes = quantize(w)
    data += scales.astype('<f4').tobytes() + b.astype('<f4').tobytes() + codes.tobytes()
    data += np.asarray([int.from_bytes(word.encode('utf-16-be'), 'big') for word in words], dtype='<u8').tobytes()
    identity = hashlib.sha256(data).digest()[:16]
    directory = ROOT / 'Data/Language'
    (directory / 'context.kbc').write_bytes(struct.pack('<4sHHHH', b'KBC2', D, H, N, T) + identity + data)

    # The typed path needs only a few logits. Continuations can request the
    # whole distribution in one call with the same dequantized weights.
    builder = ct.models.neural_network.NeuralNetworkBuilder(
        [('hidden', ct.models.datatypes.Array(D))], [('logits', ct.models.datatypes.Array(N + W))])
    builder.add_inner_product('projection', codes.astype('f4') * scales, b, D, N + W, True, 'hidden', 'logits')
    spec = builder.spec
    for value in [spec.description.input[0], spec.description.output[0]]:
        value.type.multiArrayType.dataType = ct.proto.FeatureTypes_pb2.ArrayFeatureType.FLOAT32
    spec.description.metadata.userDefined['keyboard.context'] = identity.hex()
    ct.utils.save_spec(spec, str(directory / 'Context.mlmodel'))
    print('exported', steps, sum(p.numel() for p in net.parameters()) + (D + 1) * W, identity.hex())


if __name__ == '__main__':
    export()
