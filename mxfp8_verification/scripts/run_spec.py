# coding=utf-8
"""Run an experiment config and save raw logits for margin analysis."""
import os
import sys

import numpy as np

from kwt_golden import load_kwt1
from mxfp8_sim import _CFGS, RESULTS, _load_eval, _top1, forward_batch

tag = sys.argv[1]
w = load_kwt1()
feats, labels = _load_eval()
outs = []
for i in range(0, len(labels), 512):          # chunk: avoid 3.5GB float64 scores
    lg, _ = forward_batch(w, feats[i:i + 512], **dict(_CFGS[tag]))
    outs.append(lg)
logits = np.concatenate(outs)
acc = _top1(logits, labels)
n_ok = int((np.argmax(logits, axis=1) == labels).sum())
np.save(os.path.join(RESULTS, f"{tag}_logits.npy"), logits)
print(f"[result] {tag}: Top-1 = {acc:.2f}% ({n_ok}/{len(labels)}), logits saved")
