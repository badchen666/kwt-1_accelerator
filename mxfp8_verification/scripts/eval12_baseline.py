# coding=utf-8
"""Run the TF float32 KWT-1 baseline on the 12-label validation set.

Usage: venv_kwt/Scripts/python eval12_baseline.py [--batch 32]
"""
import json
import os
import sys
import time

import numpy as np

ROOT = os.path.dirname(os.path.abspath(__file__))
EVAL = os.path.join(ROOT, "golden", "eval12")


def main():
    batch = int(sys.argv[sys.argv.index("--batch") + 1]) if "--batch" in sys.argv else 32

    from run_kwt1 import build_flags, kws_transformer, KWT1  # env + shims + TF
    import tensorflow as tf

    audio = np.load(os.path.join(EVAL, "audio.npy"))
    labels = np.load(os.path.join(EVAL, "labels.npy"))
    with open(os.path.join(EVAL, "meta.json"), encoding="utf-8") as f:
        meta = json.load(f)
    word_list = meta["word_list"]
    n = labels.shape[0]
    print(f"[info] eval12: {n} clips, batch={batch}")

    flags = build_flags()
    flags.batch_size = batch
    model = kws_transformer.model(flags)
    model.load_weights(os.path.join(KWT1, "best_weights")).expect_partial()

    preds = np.zeros(n, dtype=np.int32)
    t0 = time.time()
    for i in range(0, n, batch):
        chunk = audio[i : i + batch]
        if chunk.shape[0] < batch:
            chunk = np.concatenate([chunk, np.repeat(chunk[-1:], batch - chunk.shape[0], axis=0)])
        out = model(chunk, training=False)
        logits = out[0] if isinstance(out, (list, tuple)) else out
        preds[i : i + batch] = np.argmax(tf.nn.softmax(logits).numpy(), axis=1)[: audio[i : i + batch].shape[0]]
    dt = time.time() - t0

    np.save(os.path.join(EVAL, "baseline_preds.npy"), preds)
    acc = float((preds == labels).mean()) * 100.0
    print(f"[result] float32 baseline Top-1: {int((preds == labels).sum())}/{n} = {acc:.2f}%")
    print("per-class:")
    for i, w in enumerate(word_list):
        m = labels == i
        if m.sum():
            print(f"  {w:<10s} {int((preds[m] == labels[m]).sum())}/{int(m.sum())} = {100.0 * (preds[m] == labels[m]).mean():.1f}%")
    print(f"[timing] {n} clips in {dt:.1f}s -> {1000.0 * dt / n:.1f} ms/clip")

    with open(os.path.join(EVAL, "baseline_result.json"), "w", encoding="utf-8") as f:
        json.dump({"top1_percent": acc, "count": n,
                   "ms_per_clip": 1000.0 * dt / n}, f, indent=2)


if __name__ == "__main__":
    main()
