# coding=utf-8
"""Generate deterministic bit-exact vectors for ln_fx16_three_pass.

No arithmetic is duplicated here: every expected field comes from ln_row_ref.
Real vectors are captured by wrapping KWTFX16LayerNorm._ln without modifying
its parent model. One validation and one training sample each contribute the
first four-row group and final three-row group of all 24 LN stages.
"""
import json
import sys
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
WORKSPACE = ROOT.parent
sys.path.insert(0, str(ROOT / "model"))
sys.path.insert(0, str(WORKSPACE / "mxfp8_verification_archive"))
from ln_fx16 import ERROR_NAMES, OK, ln_row_ref, quantize_codes  # noqa: E402
from kwt_bitexact import EVAL  # noqa: E402
from kwt_ln_fx16 import KWTFX16LayerNorm  # noqa: E402

OUT = ROOT / "vectors"
OUT.mkdir(parents=True, exist_ok=True)


def pack_pair(values):
    """Four rows x two columns; row zero/lane zero occupies the LSBs."""
    result = 0
    for row in range(4):
        for lane in range(2):
            result |= (int(values[row, lane]) & 0xFFFF) << (row * 32 + lane * 16)
    return result


def pack_rows(rows):
    return [pack_pair(rows[:, pair * 2:pair * 2 + 2]) for pair in range(32)]


def block_max(y):
    result = []
    for row in range(4):
        for block in range(2):
            values = y[row, block * 32:(block + 1) * 32].astype(np.int64)
            result.append(int(np.max(np.abs(values))))
    return result


class VectorSet:
    def __init__(self):
        self.groups = []

    def add(self, name, x, gamma, beta, valid=0xF, ln_id=0, row_group=0):
        x = np.asarray(x, dtype=np.int16).reshape(4, 64).copy()
        gamma = np.asarray(gamma, dtype=np.int16).reshape(64)
        beta = np.asarray(beta, dtype=np.int16).reshape(64)
        traces = [ln_row_ref(x[row], gamma, beta) for row in range(4)]
        y = np.stack([trace["y"] for trace in traces])
        maxima = block_max(y)
        for row in range(4):
            if not (valid & (1 << row)):
                # Invalid rows are not arithmetic results; the core emits zero.
                y[row, :] = 0
                maxima[row * 2] = 0
                maxima[row * 2 + 1] = 0
        self.groups.append({
            "name": name, "x": x, "y": y, "gamma": gamma, "beta": beta,
            "valid": valid, "ln_id": ln_id, "row_group": row_group,
            "mean": [trace["mean"] for trace in traces],
            "variance": [trace["variance"] for trace in traces],
            "rsqrt": [trace["reciprocal"] for trace in traces],
            "constant": [int(trace["constant"]) for trace in traces],
            "error": [trace["error"] for trace in traces],
            "max": maxima,
        })


def directed_vectors(vectors):
    gamma = np.full(64, 8192, dtype=np.int16)
    beta = np.arange(-32, 32, dtype=np.int16) * 64
    vectors.add("constant_zero", np.zeros((4, 64), dtype=np.int16), gamma, beta)
    vectors.add("constant_extremes", np.stack([
        np.full(64, -32768), np.full(64, 32767),
        np.full(64, -2048), np.full(64, 2048)]), gamma, beta)
    # Exact positive mean ties: 32/64 -> 0 (even), 96/64 -> 2 (odd up).
    mean_ties = np.zeros((4, 64), dtype=np.int16)
    mean_ties[0, 0] = 32
    mean_ties[1, 0] = 96
    mean_ties[2, 0] = -32
    mean_ties[3, 0] = -96
    vectors.add("mean_rne_ties", mean_ties, gamma, np.zeros(64, dtype=np.int16))
    # Constant rows isolate affine RNE: beta=2 -> 0, beta=6 -> 2.
    beta_ties = np.zeros(64, dtype=np.int16)
    beta_ties[0:4] = [2, 6, -2, -6]
    vectors.add("constant_affine_rne_ties", np.zeros((4, 64), dtype=np.int16),
                gamma, beta_ties)
    near = np.zeros((4, 64), dtype=np.int16)
    for row, delta in enumerate((1, 2, 16, 255)):
        near[row, 0] = delta
    vectors.add("near_constant_rsqrt_domain", near, gamma, beta)
    extreme = np.zeros((4, 64), dtype=np.int16)
    extreme[0, ::2] = -32768
    extreme[0, 1::2] = 32767
    extreme[1] = np.arange(-32, 32, dtype=np.int16) * 1024
    extreme[2] = np.rint(np.linspace(-32768, 32767, 64)).astype(np.int16)
    extreme[3, 0] = 1
    vectors.add("extreme_and_low_variance", extreme, gamma, beta)
    # A single invalid lane must not affect statistics or either block maximum.
    vectors.add("last_group_three_rows", np.arange(4 * 64, dtype=np.int16).reshape(4, 64) - 4096,
                gamma, beta, valid=0x7, row_group=24)


def random_vectors(vectors, count=48):
    rng = np.random.default_rng(20261106)
    for group in range(count):
        gamma = rng.integers(6000, 12001, 64, dtype=np.int16)
        beta = rng.integers(-2500, 2501, 64, dtype=np.int16)
        x = rng.integers(-28000, 28001, (4, 64), dtype=np.int16)
        vectors.add(f"random_{group:02d}", x, gamma, beta,
                    valid=0x7 if group % 11 == 10 else 0xF,
                    ln_id=group % 24, row_group=24 if group % 11 == 10 else group % 24)


def capture_real(vectors, feats, dataset):
    captured = []

    class CaptureModel(KWTFX16LayerNorm):
        def _ln(self, x, ln_id):
            x_codes = quantize_codes(x, 11).reshape(99, 64)
            gamma, beta = self.parameters[ln_id]
            captured.append((ln_id, x_codes.copy(), gamma.copy(), beta.copy()))
            return super()._ln(x, ln_id)

    model = CaptureModel(backend="numba", collect_stats=False)
    model.forward(np.asarray(feats[:1], dtype=np.float64))
    if len(captured) != 24:
        raise AssertionError(f"expected 24 LN captures, got {len(captured)}")
    for ln_id, x, gamma, beta in captured:
        vectors.add(f"{dataset}_ln{ln_id:02d}_first4", x[:4], gamma, beta,
                    ln_id=ln_id, row_group=0)
        tail = np.zeros((4, 64), dtype=np.int16)
        tail[:3] = x[96:99]
        vectors.add(f"{dataset}_ln{ln_id:02d}_last3", tail, gamma, beta,
                    valid=0x7, ln_id=ln_id, row_group=24)


def write_vectors(vectors):
    files = {name: (OUT / f"ln_{name}.mem").open("w", encoding="ascii")
             for name in ("x", "y", "params", "meta", "mean", "variance",
                          "rsqrt", "constant", "error", "max")}
    manifest = []
    try:
        for index, group in enumerate(vectors.groups):
            for value in pack_rows(group["x"]):
                files["x"].write(f"{value:032x}\n")
            for value in pack_rows(group["y"]):
                files["y"].write(f"{value:032x}\n")
            for col in range(64):
                param = ((int(group["gamma"][col]) & 0xFFFF) << 16) | (int(group["beta"][col]) & 0xFFFF)
                files["params"].write(f"{param:08x}\n")
            files["meta"].write(f"{group['ln_id']:02x}_{group['row_group']:02x}_{group['valid']:01x}\n")
            files["mean"].write("".join(f"{value & 0xFFFF:04x}" for value in reversed(group["mean"])) + "\n")
            files["variance"].write("".join(f"{value & ((1 << 36) - 1):09x}" for value in reversed(group["variance"])) + "\n")
            files["rsqrt"].write("".join(f"{value & 0xFFFF:04x}" for value in reversed(group["rsqrt"])) + "\n")
            files["constant"].write(f"{sum(value << row for row, value in enumerate(group['constant'])):01x}\n")
            files["error"].write("".join(f"{value:01x}" for value in reversed(group["error"])) + "\n")
            files["max"].write("".join(f"{value:05x}" for value in reversed(group["max"])) + "\n")
            manifest.append({
                "index": index, "name": group["name"], "ln_id": group["ln_id"],
                "row_group": group["row_group"], "row_valid": group["valid"],
                "errors": [ERROR_NAMES[code] for code in group["error"]],
                "error_codes": group["error"],
                "all_valid_rows_ok": all(group["error"][row] == OK
                                          for row in range(4) if group["valid"] & (1 << row)),
            })
    finally:
        for file in files.values():
            file.close()
    summary = {
        "status": "GENERATED", "groups": len(vectors.groups),
        "rows_including_invalid": len(vectors.groups) * 4,
        "valid_rows": sum(int(group["valid"]).bit_count() for group in vectors.groups),
        "directed_groups": 7, "random_groups": 48, "real_groups": len(vectors.groups) - 55,
        "groups_with_errors": sum(not item["all_valid_rows_ok"] for item in manifest),
        "manifest": manifest,
    }
    (OUT / "manifest.json").write_text(json.dumps(summary, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({key: value for key, value in summary.items() if key != "manifest"}, indent=2))


def main():
    vectors = VectorSet()
    directed_vectors(vectors)
    random_vectors(vectors)
    validation = np.load(Path(EVAL) / "feats.npy")[:1]
    training = np.load(ROOT / "results" / "network" / "training1024" / "feats.npy")[:1]
    capture_real(vectors, validation, "validation")
    capture_real(vectors, training, "training")
    write_vectors(vectors)


if __name__ == "__main__":
    main()
