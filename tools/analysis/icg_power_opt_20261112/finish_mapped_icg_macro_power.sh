#!/usr/bin/env bash
set -euo pipefail
ROOT=/home/user005/work/encoder_icg_power_opt_20261112_v1
AUDIT="$ROOT/power_reconciliation_20261112"
BASE="$AUDIT/gatelevel/vcs_segmented/final/icg_macro_layers"
OUTDIR="$AUDIT/corrected_12layer_icg_macro"
MERGE="$AUDIT/merge_mapped_icg_activity.py"
TCL="$AUDIT/mapped_icg_power.tcl"
SLOT=/home/user005/work/mxfp8_mxe/parameterized_kn/scripts/eda/with_eda_slot.sh
mkdir -p "$OUTDIR"
while read -r pid; do
    while kill -0 "$pid" 2>/dev/null; do sleep 20; done
done < "$BASE/workers.pid"
full_inputs=()
compute_inputs=()
for layer in $(seq 0 11); do
    tag=$(printf 'layer%02d' "$layer")
    grep -q 'MAPPED_REPLAY_PASS.*errors=0' "$BASE/$tag/run.log"
    test -s "$BASE/$tag/complete.saif"
    full_inputs+=("$BASE/$tag/complete.saif")
    compute_inputs+=("$BASE/$tag/compute.saif")
done
python3 "$MERGE" "$OUTDIR/full_12layer.saif" "${full_inputs[@]}" > "$OUTDIR/full_merge.log"
python3 "$MERGE" "$OUTDIR/compute_12layer.saif" "${compute_inputs[@]}" > "$OUTDIR/compute_merge.log"
run_case() {
    local name=$1 rtl=$2 icg=$3
    local out="$OUTDIR/$name"
    mkdir -p "$out"
    cd "$out"
    OUT="$out" \
    DDC="$ROOT/final/synthesis_timing_fixed/netlist/dma_parallel_top.ddc" \
    SDC="$ROOT/final/synthesis_timing_fixed/netlist/dma_parallel_top.sdc" \
    RTL_SAIF="$rtl" ICG_SAIF="$icg" \
        "$SLOT" -- dc_shell -no_home_init -no_local_init -f "$TCL" > dc.log 2>&1
    grep -q MAPPED_ICG_POWER_PASS dc.log
}
run_case full "$ROOT/final/activity_12layer.saif" "$OUTDIR/full_12layer.saif"
run_case compute "$AUDIT/active/final/activity_12layer.saif" "$OUTDIR/compute_12layer.saif"
cp "$AUDIT/corrected_12layer/reference_22.9476mw.json" "$OUTDIR/reference_22.9476mw.json"
printf '{"stage":"CORRECTED_12LAYER_ICG_MACRO_DC_COMPLETE"}\n' > "$OUTDIR/status.json"
echo CORRECTED_12LAYER_ICG_MACRO_DC_COMPLETE
