# coding=utf-8
"""Run ARM keyword-transformer KWT-1 (commit 237e4097) inference locally.

- Builds the model with the repo's own code (kws_streaming), untouched.
- Shims tensorflow_addons (discontinued) with an exact-erf GELU so the
  original repo files need no modification.
- Loads best_weights from models_data_v2_12_labels/kwt1 and runs inference
  on 16 kHz mono wav files.

Usage:
  venv_kwt/Scripts/python run_kwt1.py <wav_dir_or_wav_file> [--limit N]
"""
import os
import sys

os.environ.setdefault("TF_USE_LEGACY_KERAS", "1")  # must precede TF import
os.environ.setdefault("TF_CPP_MIN_LOG_LEVEL", "2")

import json
import types
import wave
from types import SimpleNamespace

import numpy as np
import tensorflow as tf

REPO = os.path.join(os.path.dirname(os.path.abspath(__file__)), "keyword-transformer")
KWT1 = os.path.join(REPO, "models_data_v2_12_labels", "kwt1")
sys.path.insert(0, REPO)

# ---------------------------------------------------------------- shims
# tensorflow_addons is discontinued; the repo only uses tfa.layers.GELU.
tfa = types.ModuleType("tensorflow_addons")
tfa_layers = types.ModuleType("tensorflow_addons.layers")


class GELU(tf.keras.layers.Layer):
    """Drop-in replacement for tfa.layers.GELU (exact erf by default)."""

    def __init__(self, approximate=False, **kwargs):
        super().__init__(**kwargs)
        self.approximate = approximate

    def call(self, x):
        return tf.nn.gelu(x, approximate=bool(self.approximate))


tfa_layers.GELU = GELU
tfa.layers = tfa_layers
sys.modules["tensorflow_addons"] = tfa
sys.modules["tensorflow_addons.layers"] = tfa_layers

# tf.keras.layers.experimental.preprocessing was removed in newer stacks.
try:
    import tensorflow.keras.layers.experimental.preprocessing  # noqa: F401
except Exception:
    exp_pre = types.ModuleType("tensorflow.keras.layers.experimental.preprocessing")
    exp_pre.Rescaling = tf.keras.layers.Rescaling
    sys.modules["tensorflow.keras.layers.experimental.preprocessing"] = exp_pre

# ------------------------------------------------------------ repo model
# the repo's data module calls tf.disable_eager_execution() at import time
# (TF1-era leftover) — neutralize it so we stay in eager mode
for _ns in (tf, tf.compat.v1):
    if hasattr(_ns, "disable_eager_execution"):
        setattr(_ns, "disable_eager_execution", lambda *a, **k: None)

# import via the model registry first to avoid the utils<->kws_transformer
# circular import that bites when kws_transformer is imported directly
import kws_streaming.models.models as _kws_models  # noqa: E402,F401
from kws_streaming.models import kws_transformer  # noqa: E402


def build_flags():
    with open(os.path.join(KWT1, "flags.json"), "r", encoding="utf-8") as f:
        cfg = json.load(f)
    flags = SimpleNamespace(**cfg)
    # inference-only overrides
    flags.batch_size = 1
    flags.training = False
    flags.preprocess = "raw"          # model takes raw 16 kHz audio
    flags.return_softmax = 0          # raw logits output
    flags.distill_teacher_json = ""   # no distillation token
    flags.prenorm = 0                 # post-norm (as trained)
    flags.approximate_gelu = 0        # exact erf GELU
    return flags


def read_wav_16k(path):
    with wave.open(path, "rb") as w:
        ch, sw, sr, n = w.getnchannels(), w.getsampwidth(), w.getframerate(), w.getnframes()
        raw = w.readframes(n)
    if sw != 2 or sr != 16000:
        raise ValueError(f"{path}: need 16-bit 16 kHz wav, got sampwidth={sw}, rate={sr}")
    x = np.frombuffer(raw, dtype="<i2").astype(np.float32)
    if ch > 1:
        x = x.reshape(-1, ch).mean(axis=1)
    x /= 32768.0
    if x.shape[0] < 16000:
        x = np.pad(x, (0, 16000 - x.shape[0]))
    return x[:16000]


def main():
    import argparse

    ap = argparse.ArgumentParser()
    ap.add_argument("input", help="wav file or directory of <label>/<file>.wav")
    ap.add_argument("--limit", type=int, default=0, help="max wavs per label dir")
    ap.add_argument("--batch", type=int, default=32, help="inference batch size")
    ap.add_argument("--quiet", action="store_true", help="only print summary")
    args = ap.parse_args()

    labels = open(os.path.join(KWT1, "labels.txt"), encoding="utf-8").read().split()
    print(f"[info] labels: {labels}")

    flags = build_flags()
    flags.batch_size = args.batch
    model = kws_transformer.model(flags)
    ckpt = os.path.join(KWT1, "best_weights")
    model.load_weights(ckpt).expect_partial()
    print(f"[info] weights loaded from {ckpt}")
    model.summary(print_fn=lambda s: print("[model]", s))

    # collect (path, true_label_or_None)
    jobs = []
    if os.path.isdir(args.input):
        for lab in sorted(os.listdir(args.input)):
            d = os.path.join(args.input, lab)
            if not os.path.isdir(d):
                continue
            wavs = sorted(f for f in os.listdir(d) if f.lower().endswith(".wav"))
            if args.limit:
                wavs = wavs[: args.limit]
            jobs += [(os.path.join(d, w), lab) for w in wavs]
    else:
        jobs = [(args.input, None)]

    import time

    n_ok = n_tot = 0
    per_label = {}
    t0 = time.time()
    for i in range(0, len(jobs), args.batch):
        chunk = jobs[i : i + args.batch]
        if len(chunk) < args.batch:  # fixed-batch Input: pad with a repeated clip
            chunk = chunk + [chunk[-1]] * (args.batch - len(chunk))
        xs = np.stack([read_wav_16k(p) for p, _ in chunk])
        out = model(xs, training=False)
        logits = out[0] if isinstance(out, (list, tuple)) else out
        probs = tf.nn.softmax(logits).numpy()
        for (path, true_lab), pr in zip(jobs[i : i + args.batch], probs):
            pred = int(np.argmax(pr))
            line = f"{os.path.basename(path):>24s} -> {labels[pred]:<10s} (p={pr[pred]:.3f})"
            if true_lab is not None:
                ok = labels[pred] == true_lab
                n_ok += ok
                n_tot += 1
                a, b = per_label.get(true_lab, (0, 0))
                per_label[true_lab] = (a + ok, b + 1)
                line += f"  true={true_lab}  {'OK' if ok else 'X'}"
            if not args.quiet:
                print(line)
    dt = time.time() - t0
    if n_tot:
        print(f"[result] accuracy on {n_tot} clips: {n_ok}/{n_tot} = {100.0*n_ok/n_tot:.2f}%")
        for lab in sorted(per_label):
            a, b = per_label[lab]
            print(f"  {lab:<8s} {a}/{b} = {100.0*a/b:.1f}%")
        print(f"[timing] {n_tot} inferences in {dt:.1f}s -> {1000.0*dt/max(n_tot,1):.1f} ms/clip (batch={args.batch})")


if __name__ == "__main__":
    main()
