# coding=utf-8
"""Margin analysis: why does MXFP8 barely move Top-1?

Compares E0 (float) vs E2s (full MXFP8, spec-aligned) logits on eval12:
  - decision margin = top1 logit - top2 logit (float model)
  - logit perturbation introduced by quantization
  - how many samples are even at risk (margin < perturbation)
  - chain cross-check: E0 argmax vs TF baseline_preds.npy
"""
import os

import numpy as np

RES = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                   "golden", "phase2_results")
EVAL = os.path.join(os.path.dirname(os.path.abspath(__file__)), "golden", "eval12")

labels = np.load(os.path.join(EVAL, "labels.npy"))
l0 = np.load(os.path.join(RES, "E0_logits.npy")).astype(np.float64)
l2 = np.load(os.path.join(RES, "E2s_logits.npy")).astype(np.float64)

# chain cross-check vs TF baseline
tf_preds = np.load(os.path.join(EVAL, "baseline_preds.npy"))
e0_preds = np.argmax(l0, axis=1)
print(f"[chain] E0 argmax vs TF baseline_preds: agree "
      f"{(e0_preds == tf_preds).sum()}/{len(labels)}")

s = np.sort(l0, axis=1)
margin = s[:, -1] - s[:, -2]
pert = np.abs(l2 - l0).max(axis=1)
flips = e0_preds != np.argmax(l2, axis=1)

print(f"[margin] float-model decision margin (top1-top2 logit gap):")
for p in (1, 5, 25, 50, 75):
    print(f"  p{p:<2d} = {np.percentile(margin, p):8.3f}")
print(f"  mean = {margin.mean():.3f}")
print(f"[perturbation] MXFP8 logit perturbation (E2s vs E0):")
print(f"  rms = {np.sqrt(((l2-l0)**2).mean()):.4f}  "
      f"max|dlogit| p50 = {np.percentile(pert,50):.4f}  "
      f"p99 = {np.percentile(pert,99):.4f}  max = {pert.max():.4f}")
at_risk = int((margin < pert).sum())
print(f"[verdict] samples at risk (margin < perturbation): {at_risk}/{len(labels)}"
      f"  -> actual flips: {int(flips.sum())} "
      f"({flips.sum()/len(labels)*100:.3f}% = {flips.sum()*100.0/len(labels)*100:.2f}pp)"
      .replace("% = ", "% of set = "))
print(f"[detail] margin percentiles among the {int(flips.sum())} flipped samples: "
      f"{np.percentile(margin[flips], [0, 50, 100]).round(3) if flips.any() else 'n/a'}")
print(f"[detail] margin p50 of correct samples: {np.percentile(margin[~flips], 50):.3f}")
