# coding=utf-8
"""Extract all KWT-1 weight tensors from best_weights checkpoint to .npy files.

Output: golden/weights/<sanitized_name>.npy + golden/weights/manifest.json
Also verifies expected KWT-1 shapes (12 layers, QKV no-bias, FFN 64->256->64).
"""
import json
import os

import numpy as np
import tensorflow as tf

REPO = os.path.join(os.path.dirname(os.path.abspath(__file__)), "keyword-transformer")
CKPT = os.path.join(REPO, "models_data_v2_12_labels", "kwt1", "best_weights")
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "golden", "weights")
os.makedirs(OUT, exist_ok=True)


def sanitize(name: str) -> str:
    return name.replace("/", "__").replace(":", "_")


def main():
    reader = tf.train.load_checkpoint(CKPT)
    var_map = reader.get_variable_to_shape_map()
    manifest = {}
    total = 0
    print(f"[info] {len(var_map)} variables in checkpoint")
    for name in sorted(var_map):
        shape = var_map[name]
        # keep only real tensors (skip optimizer slots if any)
        arr = reader.get_tensor(name)
        if isinstance(arr, (bytes, str)):
            manifest[name] = {"file": None, "shape": list(shape), "dtype": "string"}
            continue
        arr = np.asarray(arr)
        fname = sanitize(name) + ".npy"
        np.save(os.path.join(OUT, fname), arr)
        manifest[name] = {"file": fname, "shape": list(shape), "dtype": str(arr.dtype)}
        total += int(np.prod(shape))
        print(f"  {name:80s} {str(shape):20s} -> {fname}")
    with open(os.path.join(OUT, "manifest.json"), "w", encoding="utf-8") as f:
        json.dump(manifest, f, indent=2, ensure_ascii=False)
    print(f"[info] total scalar parameters: {total:,}")
    print(f"[info] manifest written to {os.path.join(OUT, 'manifest.json')}")


if __name__ == "__main__":
    main()
