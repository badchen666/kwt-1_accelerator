#!/usr/bin/env bash
set -euo pipefail
ROOT=/home/user005/work/encoder_icg_power_opt_20261112_v1
BASE="$ROOT/power_reconciliation_20261112/gatelevel/vcs_segmented/final"
SIM="$BASE/build_icg_macros_init0_v2/simv"
SLOT=/home/user005/work/mxfp8_mxe/parameterized_kn/scripts/eda/with_eda_slot.sh
MERGE="$ROOT/power_reconciliation_20261112/merge_mapped_icg_activity.py"
for layer in "$@"; do
    tag=$(printf 'layer%02d' "$layer")
    out="$BASE/icg_macro_layers/$tag"
    if [[ -f "$out/complete.saif" ]] && grep -q 'MAPPED_REPLAY_PASS.*errors=0' "$out/run.log"; then
        echo "SKIP $tag"
        continue
    fi
    mkdir -p "$out"
    cd "$out"
    echo "START $tag $(date -Iseconds)"
    "$SLOT" -- "$SIM" +vcs+initreg+0 \
        "+VECTOR=$ROOT/power_reconciliation_20261112/gatelevel/final/capture/$tag/transactions.bin" \
        +SAIF=unused +START=10 +STOP=177911 +DOORBELL=119888 +DONE=177893 \
        > run.log 2>&1
    grep 'MAPPED_REPLAY_PASS.*errors=0' run.log
    python3 "$MERGE" complete.saif copy.saif compute.saif full.saif > merge.log
    python3 "$MERGE" compute_mapped.saif compute.saif > compute_merge.log
    echo "DONE $tag $(date -Iseconds)"
done
