#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SIM="$ROOT/sim"
OUT="$SIM/results/kwt1_saif_150mhz"
START="${1:-0}"
STOP="${2:-11}"
mkdir -p "$OUT"
if [[ "$START" -eq 0 && ! -d "$OUT/layer00" ]]; then
    cp -a "$SIM/results/kwt1_saif/layer00_150mhz" "$OUT/layer00"
fi
cd "$SIM"
for ((i=START; i<=STOP; ++i)); do
    L="$(printf '%02d' "$i")"
    D="$OUT/layer$L"
    mkdir -p "$D"
    FULL_OUT_DIR="$D" ENCODER_SAIF_FILE="$D/rtl.saif" \
        build/verilator_saif/Vdma_parallel_top \
        "data/kwt1_12layer/layer$L.bin" "$D/summary.json" > "$D/run.log" 2>&1
    python3 -c 'import json,sys; a=json.load(open(sys.argv[1])); b=json.load(open(sys.argv[2])); assert a == b, "summary differs from proven regression"' \
        "$D/summary.json" "results/kwt1_12layer/layer$L/direct/summary.json"
    cmp "$D/ln2_y_q88.hex" "results/kwt1_12layer/layer$L/direct/ln2_y_q88.hex"
    cmp "$D/ln2_entry_data.hex" "results/kwt1_12layer/layer$L/direct/ln2_entry_data.hex"
    cmp "$D/ln2_entry_scale.hex" "results/kwt1_12layer/layer$L/direct/ln2_entry_scale.hex"
    printf 'SAIF_LAYER_PASS layer=%s\n' "$L"
done
