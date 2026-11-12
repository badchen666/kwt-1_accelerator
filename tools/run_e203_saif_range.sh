#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SIM="$ROOT/sim"
OUT="${KWT1_E203_SAIF_ROOT:-$SIM/results/kwt1_e203_idle_gate_saif}"
BUILD="${E203_SAIF_BUILD:-$SIM/build/e203_saif}"
START="${1:-0}"
STOP="${2:-11}"
mkdir -p "$OUT"
cd "$SIM"
for ((i=START; i<=STOP; ++i)); do
    L="$(printf '%02d' "$i")"
    D="$OUT/layer$L"
    mkdir -p "$D"
    ENCODER_SAIF_FILE="$D/rtl.saif" E203_MAX_CYCLES=2000000 \
        "$BUILD/Vencoder_e203_top" \
        "results/kwt1_12layer/layer$L/image" \
        "results/kwt1_12layer/layer$L/direct" "$D" > "$D/run.log" 2>&1
    cmp "$D/ln2_y_q88.hex" "results/kwt1_12layer/layer$L/direct/ln2_y_q88.hex"
    cmp "$D/ln2_entry_data.hex" "results/kwt1_12layer/layer$L/direct/ln2_entry_data.hex"
    cmp "$D/ln2_entry_scale.hex" "results/kwt1_12layer/layer$L/direct/ln2_entry_scale.hex"
    python3 - "$D/summary.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
assert s["status"] == "E203_RTL_ENCODER_2X2_PASS"
assert s["boot_to_complete_cycles"] == 201292, s
assert s["cpu_sram_writes"] == 23409, s
print(f"E203_SAIF_LAYER_PASS cycles={s['boot_to_complete_cycles']} writes={s['cpu_sram_writes']}")
PY
done
