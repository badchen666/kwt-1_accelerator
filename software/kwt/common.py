from pathlib import Path
import hashlib
import json
import numpy as np

ROOT = Path(__file__).resolve().parents[2]
REPO = ROOT / 'third_party/keyword-transformer'
ASSETS = REPO / 'models_data_v2_12_labels/kwt1'
OUT = ROOT / 'software/artifacts'
DATA = ROOT / 'data/speech_commands_v0.02'
SHA = '237e4097afd4f6851e0b82f0a8d65c2dfe8eae30'

def sha256(path):
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        for chunk in iter(lambda: f.read(1024*1024), b''):
            h.update(chunk)
    return h.hexdigest()

def array_hash(x):
    return hashlib.sha256(np.asarray(x).astype(np.asarray(x).dtype.newbyteorder('<')).tobytes(order='C')).hexdigest()

def save_json(path, obj):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(obj, ensure_ascii=False, indent=2, allow_nan=False)+'\n', encoding='utf-8')

def read_manifest(name):
    return [json.loads(x) for x in (OUT/'manifests'/name).read_text(encoding='utf-8').splitlines()]
