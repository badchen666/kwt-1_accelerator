# coding=utf-8
"""Build the 12-label validation set from full Speech Commands V2 using the
repo's own AudioProcessor (official 80:10:10 hash split, silence + unknown
handling identical to training-time evaluation).

NOTE: AudioProcessor is TF1-graph style (placeholders), so this script runs
with eager execution DISABLED and a tf.compat.v1.Session — standalone
bootstrap, does not import run_kwt1.

Output: golden/eval12/audio.npy (N,16000) float32, labels.npy (N,) int32,
        golden/eval12/meta.json

Usage: venv_kwt/Scripts/python build_eval12.py
"""
import json
import os
import sys
import time
import types
from types import SimpleNamespace

os.environ.setdefault("TF_USE_LEGACY_KERAS", "1")
os.environ.setdefault("TF_CPP_MIN_LOG_LEVEL", "2")

import numpy as np
import tensorflow as tf

tf.compat.v1.disable_eager_execution()

ROOT = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.join(ROOT, "keyword-transformer")
OUT = os.path.join(ROOT, "golden", "eval12")
os.makedirs(OUT, exist_ok=True)
sys.path.insert(0, REPO)

# tensorflow_addons shim (same as run_kwt1) in case the import chain needs it
tfa = types.ModuleType("tensorflow_addons")
tfa_layers = types.ModuleType("tensorflow_addons.layers")


class GELU(tf.keras.layers.Layer):
    def __init__(self, approximate=False, **kwargs):
        super().__init__(**kwargs)
        self.approximate = approximate

    def call(self, x):
        return tf.nn.gelu(x, approximate=bool(self.approximate))


tfa_layers.GELU = GELU
tfa.layers = tfa_layers
sys.modules["tensorflow_addons"] = tfa
sys.modules["tensorflow_addons.layers"] = tfa_layers

try:
    import tensorflow.keras.layers.experimental.preprocessing  # noqa: F401
except Exception:
    exp_pre = types.ModuleType("tensorflow.keras.layers.experimental.preprocessing")
    exp_pre.Rescaling = tf.keras.layers.Rescaling
    sys.modules["tensorflow.keras.layers.experimental.preprocessing"] = exp_pre

from kws_streaming.data import input_data  # noqa: E402


def main():
    with open(os.path.join(REPO, "models_data_v2_12_labels", "kwt1", "flags.json"),
              encoding="utf-8") as f:
        cfg = json.load(f)
    flags = SimpleNamespace(**cfg)
    flags.data_dir = os.path.join(ROOT, "data_speech_commands") + os.sep
    flags.training = False

    t0 = time.time()
    ap = input_data.AudioProcessor(flags)
    print(f"[info] AudioProcessor ready in {time.time()-t0:.1f}s")
    for mode in ("training", "validation", "testing"):
        print(f"[info] partition {mode}: {ap.set_size(mode)} clips")

    with tf.compat.v1.Session() as sess:
        t0 = time.time()
        data, labels = ap.get_data(
            -1, 0, flags,
            background_frequency=0.0,
            background_volume_range=0.0,
            time_shift=0,
            mode="validation",
            resample_offset=0,
            volume_augmentation_offset=0,
            sess=sess)
        print(f"[info] get_data(validation) in {time.time()-t0:.1f}s")

    data = np.asarray(data).reshape(len(labels), -1).astype(np.float32)
    labels = np.asarray(labels)
    print(f"[info] data shape={data.shape} dtype={data.dtype}")
    assert data.shape[1] == 16000, f"unexpected sample length: {data.shape}"

    np.save(os.path.join(OUT, "audio.npy"), data)
    np.save(os.path.join(OUT, "labels.npy"), labels.astype(np.int32))

    wanted = flags.wanted_words.split(",")
    word_list = ["_silence_", "_unknown_"] + wanted
    dist = {word_list[i]: int((labels == i).sum()) for i in range(len(word_list))}
    meta = {"word_list": word_list, "count": int(labels.shape[0]), "distribution": dist}
    with open(os.path.join(OUT, "meta.json"), "w", encoding="utf-8") as f:
        json.dump(meta, f, indent=2, ensure_ascii=False)
    print(f"[result] validation set: {labels.shape[0]} clips")
    for k, v in dist.items():
        print(f"  {k:<10s} {v}")


if __name__ == "__main__":
    main()
