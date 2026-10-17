# MXFP8 权重精度验证 — 归档说明

本目录归档 KWT-1 MXFP8 权重精度验证任务（2026-10-15 ~ 2026-10-16）的全部中间产物、证据链与文档。归档时任务进度：阶段 0–3 全部完成，阶段 4.1（全量端到端验收）完成，**最终判决 PASS**。

## 最终结论

1. **MXFP8 权重精度满足赛题研究生组要求**：位精确数值模型在 4445 条评测集上 Top-1 = **97.86%**，相对浮点基线 97.93% 仅降 **0.07pp**，距 2pp 门槛线裕量 **1.93pp**。
2. **mxfp8 LLMT 单元可实现该模型推理**：704 组覆盖全部 GEMM 类型的真实 tile 在 **mxfp_v5** RTL 上逐位通过（注意：v3_5_icg 有 shifter 缺陷，不可用）。性能（加速比）数字不在本归档验证范围内。

## 文档（阅读顺序）

1. `KWT加速器赛题文献调研报告.md` — 赛题与 KWT 模型调研
2. `MXFP8数值规格说明书.md` — MXFP8 数据通路 bit 级规格（v1.1，含量化规则 §7）
3. `MXFP8精度影响实验报告.md` — 阶段 2 精度筛选 + 附录 A 验证链路审计 + 附录 B 阶段 3 位精确验证记录
4. `MXFP8权重精度验证计划.md` — 全程计划与各阶段验收记录

## 目录结构

| 条目 | 内容 |
|---|---|
| `kwt_bitexact.py` | **位精确数值模型（最终交付物）**，numba JIT 内核 + numpy 参考路径 |
| `kwt_golden.py` | float64 numpy 浮点黄金前向（与 TF 模型 logits 偏差 1.8e-6） |
| `mxfp8_sim.py` | 阶段 2 功能级 MXFP8 仿真器 |
| `mxfp_v5_ref/` | mxfp_v5 Python golden（基座，单测 66/66） |
| `mxfp_ref/` | 旧 v3.5 golden（已弃用，仅存档） |
| `golden/` | 证据链：权重/激活转储、eval12 评测集、704 组 RTL tile 向量、phase2/phase3 结果 |
| `audit_*.py` | 验证链路审计脚本（量化器互验、margin 机理、分块轴） |
| `gen_kwt1_vectors.py` / `test_kwt1_tiles.py` | RTL 测试向量生成 / cocotb testbench |
| `build_eval12.py` / `eval12_baseline.py` / `extract_weights.py` / `precompute_feats.py` | 阶段 1 工具链 |
| `run_kwt1.py` / `run_spec.py` | 仓库模型跑通脚本（最早期的环境验证） |
| `block_acc_wave_test_top.v` / `wave_top_backup.v` | v3.5 缺陷定位用波形 testbench |
| `chunks/` `competition*.jpg` `fig*.png` | 赛题海报切图与调研插图 |

## 复现方式

在工作目录根（`venv_kwt` 所在处）运行，四道验证闸门：

```bash
venv_kwt/Scripts/python mxfp8_verification_archive/kwt_bitexact.py qcheck    # 量化器字节级等价
venv_kwt/Scripts/python mxfp8_verification_archive/kwt_bitexact.py validate  # vs StreamAccRef 400 组
venv_kwt/Scripts/python mxfp8_verification_archive/kwt_bitexact.py tiles     # vs 704 组 RTL 向量
venv_kwt/Scripts/python mxfp8_verification_archive/kwt_bitexact.py check     # 批量 vs 逐条前向
```

全量评测（约 2 分钟/千条）：`... run --n 4445 --start 0 --bs 32`

## 未归档（留在工作目录根）

- `keyword-transformer/` — KWT 源码仓库（赛题指定模型来源）
- `data_speech_commands/`、`mini_speech_commands*`、`speech_commands_v0.02.tar.gz` — 数据集
- `venv_kwt/` — Python 环境（含 numba）

---

## （GitHub 版说明）未上传内容

为控制仓库体积，以下大体量原始数据未上传，均可由 `scripts/` 内工具链重新生成：

- `golden/eval12/`（405MB：音频与 MFCC 缓存）→ `build_eval12.py` + Speech Commands V2 数据集
- `golden/activations/`（74MB：激活转储）→ `kwt_golden.py` trace 模式
- `golden/weights/`（8.7MB：权重 npy）→ `extract_weights.py`（输入为上游 keyword-transformer 仓库 checkpoint）
- `mxfp_ref/`（弃用的 v3.5 golden，仅历史存档价值）

上传内容已覆盖结论复现所需：全部文档、`kwt_bitexact.py` 位精确模型、704 组 RTL 实测向量（`golden/kwt1_tiles/`）、phase2/phase3 全部结果数据、mxfp_v5 golden 参考模型（`validate` 闸门依赖）。
