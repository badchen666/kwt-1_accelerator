# coding=utf-8
"""Precompute MFCC features for the eval12 set and cache to feats.npy.

Usage: venv_kwt/Scripts/python precompute_feats.py
"""
import os

import numpy as np

ROOT = os.path.dirname(os.path.abspath(__file__))
EVAL = os.path.join(ROOT, "golden", "eval12")


def main():
    from run_kwt1 import build_flags, kws_transformer, KWT1  # env + shims + TF
    import tensorflow as tf

    audio = np.load(os.path.join(EVAL, "audio.npy"))
    n = audio.shape[0]
    flags = build_flags()
    flags.batch_size = 32
    model = kws_transformer.model(flags)
    model.load_weights(os.path.join(KWT1, "best_weights")).expect_partial()
    feat_model = tf.keras.Model(model.input, model.get_layer("speech_features").output)

    feats = np.zeros((n, 98, 40), dtype=np.float32)
    for i in range(0, n, 32):
        chunk = audio[i : i + 32]
        if chunk.shape[0] < 32:
            chunk = np.concatenate([chunk, np.repeat(chunk[-1:], 32 - chunk.shape[0], axis=0)])
        f = feat_model(chunk, training=False).numpy()
        feats[i : i + 32] = f[: audio[i : i + 32].shape[0]]
    np.save(os.path.join(EVAL, "feats.npy"), feats)
    print(f"[info] feats saved: {feats.shape} -> {os.path.join(EVAL, 'feats.npy')}")


if __name__ == "__main__":
    main()
