#!/usr/bin/env bash
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
BASE_RUN="${BASE_RUN:-$PROJECT_ROOT/results/dc_full_encoder_smic40_150MHz/run_clkgate_20261110_150800}"
BASE_DDC="${BASE_DDC:-$BASE_RUN/netlist/dma_parallel_top.ddc}"
BASE_SDC="${BASE_SDC:-$BASE_RUN/netlist/dma_parallel_top.sdc}"
MXE_ROOT="${MXE_ROOT:-$HOME/work/mxfp8_mxe/parameterized_kn}"
SOFTMAX_ROOT="${SOFTMAX_ROOT:-$HOME/work/softmax_desgin}"
EDA_SLOT="${EDA_SLOT:-$MXE_ROOT/scripts/eda/with_eda_slot.sh}"
SHARED_SRAM_LIB="$PROJECT_ROOT/syn/dc/lib/shared_sram_512kbyte_boundary_tt_1p10v_25c.lib"
SHARED_SRAM_DB="${SHARED_SRAM_DB:-${SHARED_SRAM_LIB%.lib}.db}"
TIMESTAMP="$(date +%Y%m%d_%H%M%S)"
OUT_DIR="${OUT_DIR:-$PROJECT_ROOT/results/dc_full_encoder_smic40_150MHz/run_clkgate_drc_$TIMESTAMP}"
export PROJECT_ROOT BASE_DDC BASE_SDC MXE_ROOT SOFTMAX_ROOT SHARED_SRAM_DB OUT_DIR

for input in "$BASE_DDC" "$BASE_SDC" "$SHARED_SRAM_LIB"; do
    if [ ! -f "$input" ]; then
        printf 'Missing required baseline input: %s\n' "$input" >&2
        exit 2
    fi
done
if [ ! -f "$SHARED_SRAM_DB" ]; then
    export LIB_FILE="$SHARED_SRAM_LIB" DB_FILE="$SHARED_SRAM_DB"
    lc_shell -f "$PROJECT_ROOT/syn/dc/scripts/compile_shared_sram_boundary_lib.tcl" \
        > "$PROJECT_ROOT/syn/dc/lib/compile_shared_sram_boundary.log" 2>&1
fi
mkdir -p "$OUT_DIR"
cat > "$OUT_DIR/manifest.env" <<EOF
TOP=dma_parallel_top
TIMESTAMP=$TIMESTAMP
PROJECT_ROOT=$PROJECT_ROOT
BASE_DDC=$BASE_DDC
BASE_SDC=$BASE_SDC
MXE_ROOT=$MXE_ROOT
SOFTMAX_ROOT=$SOFTMAX_ROOT
OUT_DIR=$OUT_DIR
METHOD=compile_ultra_incremental_no_autoungroup
PROCESS=SMIC40
PVT=TT_1.10V_25C
CLOCK_PERIOD_NS=6.667
LAYOUT_STAGE=prelayout
SHARED_SRAM=black_box_excluded_boundary_load_only
SHARED_SRAM_ADDRESS_LOAD_PF=0.001818
SHARED_SRAM_ENABLE_LOAD_PF=0.002070
SHARED_SRAM_LOAD_MODEL=RAMSP4096X16_TT_1.10V_25C
E203=not_instantiated_excluded
REUSE_BUFFER_SRAM=132_RAMSP128X16_included
SOFTMAX_SRAM=8_RAMTP128X16_included
EOF

cd "$PROJECT_ROOT"
set +e
"$EDA_SLOT" -- \
    dc_shell -f "$PROJECT_ROOT/syn/dc/scripts/repair_full_encoder_drc.tcl" \
    > "$OUT_DIR/dc.log" 2>&1
status=$?
set -e

printf '%s\n' "$status" > "$OUT_DIR/status.txt"
if [ "$status" -eq 0 ]; then
    printf 'passed\n' > "$OUT_DIR/result.txt"
else
    printf 'failed\n' > "$OUT_DIR/result.txt"
fi
printf '%s\n' "$OUT_DIR" > "$PROJECT_ROOT/results/dc_full_encoder_smic40_150MHz/latest_drc_run.txt"
exit "$status"
