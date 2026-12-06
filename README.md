# KWT-1 MXFP8 (MX33) Accelerator — `8b8c-icg`

8-Core / 8-Bank MXFP8 (MX33) KWT-1 accelerator with LLMT operand isolation, 3-stage split single-level ICG (`u_dot_gate` / `u_accum_gate` / `u_finalizer_gate`), and LayerNorm 32x32 multiplier operand isolation.

## Measured Results (SMIC40 RVT SS 0.99V 125C @ 150 MHz, Full SoC `task00`)

| Metric | Baseline `8b8c` | `8b8c-icg` | Delta |
|---|---:|---:|---:|
| 12-Layer Cycles / Throughput | 2,058,046 / 72.88 task/s | **2,058,046 / 72.88 task/s** | 0 cycle (bit-exact) |
| Engine Power | 13.199 mW | **11.468 mW** | **-13.1%** |
| AI Budget Power (Engine + Interface) | 13.857 mW | **12.121 mW** | **-12.5%** |
| Full SoC Power | 25.733 mW | **23.951 mW** | **-6.9%** |
| Full SoC Energy / Task | 353.06 uJ | **328.62 uJ** | **-6.9%** |
| AI Budget Area | 1.2681 mm2 | **1.2637 mm2** | **-0.3%** |
| Full SoC Area | 3.9680 mm2 | **3.9637 mm2** | -0.1% |
| Timing (Setup / Hold) | +0.000160 / +0.00134 ns | **+0.000058 / +0.00146 ns** | MET |

Full synthesis DDC, SAIF, and logs are hosted on the EDA server under `/home/user005/work/mx33_icg_opt_20261205/8b8c/ABCD`.
