# KWT-1 MXFP8 (MX33) Accelerator — `4b4c-icg`

4-Core / 4-Bank MXFP8 (MX33) KWT-1 accelerator with LLMT operand isolation, 3-stage split single-level ICG (`u_dot_gate` / `u_accum_gate` / `u_finalizer_gate`), and LayerNorm 32x32 multiplier operand isolation.

## Measured Results (SMIC40 RVT SS 0.99V 125C @ 150 MHz, Full SoC `task00`)

| Metric | Baseline `4b4c` | `4b4c-icg` | Delta |
|---|---:|---:|---:|
| 12-Layer Cycles / Throughput | 2,244,326 / 66.84 task/s | **2,244,326 / 66.84 task/s** | 0 cycle (bit-exact) |
| Engine Power | 12.349 mW | **10.857 mW** | **-12.1%** |
| AI Budget Power (Engine + Interface) | 13.006 mW | **11.525 mW** | **-11.4%** |
| Full SoC Power | 24.769 mW | **23.239 mW** | **-6.2%** |
| Full SoC Energy / Task | 370.60 uJ | **347.71 uJ** | **-6.2%** |
| AI Budget Area | 1.0900 mm2 | **1.0824 mm2** | **-0.7%** |
| Full SoC Area | 3.7900 mm2 | **3.7824 mm2** | -0.2% |
| Timing (Setup / Hold) | +0.000019 / +0.00134 ns | **+0.000342 / +0.00146 ns** | MET |

Full synthesis DDC, SAIF, and logs are hosted on the EDA server under `/home/user005/work/mx33_icg_opt_20261205/4b4c/ABCD`.
