# KWT-1 W4A8 Accelerator — `w4a8-icg` (`flow96_pair` + Full ICG)

Integer W4A8 (INT4 weight + INT8 activation) KWT-1 12-layer encoder accelerator (`8xK64` dot engines, 6 SRAM macros / 96-bit flow, 2 LN + 2 Softmax + 8 Post) mounted on the standard E203 NICE + 32-bit SystemBus SoC platform (`k64_nice_bridge`).

## ICG Power Optimizations Applied
1. **Explicit Module-Level `k64_icg` (54 -> 57 verified gates)**: Added dedicated `k64_icg` gates for `u_ln` (16.2% duty), `u_sm` (20.2% duty), and `u_ldr`, wired into `tb_k64_native.sv` edge counters (`K64_ICG_CLOCK`) and exact SAIF pin binding (`k64_icg.tsv`).
2. **DC Integrated Auto Clock Gating**: Enabled `set_clock_gating_style -sequential_cell latch -positive_edge_logic {integrated:CLKLANAQV4_12TR40} -control_point after -minimum_bitwidth 4 -max_fanout 64` and `compile_ultra -gate_clock -no_autoungroup` in `driver/map_ai.tcl` (total engine ICG cells: `54` -> **`594`**).

## Global 12-Task Verification & Measured PPA (SMIC40 RVT SS 0.99V 125C @ 150 MHz, Full SoC)

| Metric | Baseline `pair_host` | **`w4a8-icg` (12-Task Verified)** | Delta |
|---|---:|---:|---:|
| 12 Independent Cold Tasks (`task00`–`task11`) | 713,859 cyc / 210.13 task/s | **713,859 cyc / 210.13 task/s** (12/12 PASS) | **0 cycle** (bit-exact) |
| Reopened STA (`e203_soc_top.ddc`, 4 clocks) | +0.00122 / +0.00013 ns | **+0.00008 / +0.00131 ns** | **MET (0 violations)** |
| AI Budget Area / Engine Area | 0.9843 / 0.9751 mm2 | **0.9424 / 0.9334 mm2** | **-4.3%** |
| Full SoC Area | 3.6843 mm2 | **3.6424 mm2** | -1.1% |
| AI Power (`u_k64_bridge`, 12-window mean) | 38.659 mW *(task00)* | **19.993 mW** *(range 19.751–20.053 mW)* | **-48.3%** |
| Full SoC Power (12-window mean) | 52.201 mW *(12-win mean)* | **30.885 mW** *(range 30.644–30.946 mW)* | **-40.8%** |
| Full SoC Energy / Task (12-window mean) | 248.43 uJ | **146.99 uJ** | **-40.8%** |
| AI Budget Energy / Task (12-window mean) | 183.98 uJ *(task00)* | **95.15 uJ** | **-48.3%** |
| Official Test Accuracy (4,890 samples) | 97.14% (-0.470 pp vs FP32) | **97.14% (-0.470 pp vs FP32)** | Identical |
| Validation Accuracy (4,445 samples) | 97.08% (-0.832 pp vs FP32) | **97.08% (-0.832 pp vs FP32)** | Identical |

Complete qualification record is in `global_qualification_w4a8_icg.json`. Full synthesis DDC, 12-window SAIF traces, and DC logs are hosted on the EDA server under `/home/user005/work/w4a8_icg_opt_20261206/pair_host`.
