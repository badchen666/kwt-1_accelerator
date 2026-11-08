#!/usr/bin/env bash
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
MXE_ROOT="${MXE_ROOT:-$HOME/work/mxfp8_mxe/parameterized_kn}"
EDA_SLOT="${EDA_SLOT:-$MXE_ROOT/scripts/eda/with_eda_slot.sh}"
TIMESTAMP="$(date +%Y%m%d_%H%M%S)"
OUT_DIR="${OUT_DIR:-$PROJECT_ROOT/results/dc_smic40_150MHz/run_$TIMESTAMP}"
export PROJECT_ROOT MXE_ROOT OUT_DIR

mkdir -p "$OUT_DIR"
cat > "$OUT_DIR/manifest.env" <<EOF
TOP=dma_parallel_top
TIMESTAMP=$TIMESTAMP
PROJECT_ROOT=$PROJECT_ROOT
MXE_ROOT=$MXE_ROOT
OUT_DIR=$OUT_DIR
PROCESS=SMIC40
PVT=TT_1.10V_25C
CLOCK_PERIOD_NS=6.667
POWER_ACTIVITY=dc_default_vectorless
LAYOUT_STAGE=prelayout
SHARED_SRAM=black_box_excluded
E203=not_instantiated_excluded
REUSE_BUFFER_SRAM=264_RAMSP128X16_included
EOF

cd "$PROJECT_ROOT"
set +e
"$EDA_SLOT" -- \
    dc_shell -f "$PROJECT_ROOT/syn/dc/scripts/synth_attention_smic40.tcl" \
    > "$OUT_DIR/dc.log" 2>&1
status=$?
set -e

printf '%s\n' "$status" > "$OUT_DIR/status.txt"
if [ "$status" -eq 0 ]; then
    printf 'passed\n' > "$OUT_DIR/result.txt"
else
    printf 'failed\n' > "$OUT_DIR/result.txt"
fi
printf '%s\n' "$OUT_DIR" > "$PROJECT_ROOT/results/dc_smic40_150MHz/latest_run.txt"
exit "$status"
