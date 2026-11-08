# coding=utf-8
"""Generate exhaustive signed Q8.8 GELU RTL vectors from the frozen integer Golden."""
import hashlib
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "vxe_design" / "model"))
from ffn_q88_gelu import GELU_TABLE_PATH, gelu_q88_ref  # noqa: E402

OUT = ROOT / "vxe_design" / "sim" / "vectors" / "gelu_q88"


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    path = OUT / "gelu_q88_vectors.mem"
    with path.open("w", encoding="ascii", newline="\n") as stream:
        for value in range(-32768, 32768):
            expected = gelu_q88_ref(value)
            stream.write(f"{value & 0xFFFF:04x}{expected & 0xFFFF:04x}\n")
    metadata = {
        "status": "PASS",
        "contract": "GELU-Q88-LUT512-Q20-RNE-RTL4-v1",
        "input_codes": 65536,
        "input_range": [-32768, 32767],
        "layout": "{input_u16, expected_u16}",
        "vector_sha256": sha256(path),
        "table_sha256": sha256(GELU_TABLE_PATH),
    }
    (OUT / "metadata.json").write_text(json.dumps(metadata, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(metadata, indent=2))


if __name__ == "__main__":
    main()
