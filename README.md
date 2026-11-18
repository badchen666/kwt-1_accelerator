# KWT-1 Encoder：2 MXE × 2 lane、32-bit SysBus 与搬运／计算重叠调度

## 当前设计

- 阵列配置：2 MXE × 2 lane，MXFP8 权重与激活，Q8.8 中间数据通路。
- 算子：Attention、Softmax、LayerNorm、FFN1、GELU、FFN2 和残差均由 RTL 完成。
- 控制：真实 E203、133 条／层任务描述符、128 KiB DTCM、细粒度时钟门控。
- 共享 SRAM：512 KiB；E203 与 DMA 均只能通过 32-bit SysBus 访问。DMA 的 32 B 逻辑事务由适配器拆成 8 个 32-bit 总线事务，不存在 DMA 直连 SRAM 旁路。
- 调度：`e203_cpu_copy_pipeline.hex` 为 388-word 提前门铃固件。启动前缀仅为首条描述符、`0x8000–0x13fff` 的 X／Wq 数据；Wk、Wv、Wc、LN 参数和 FFN 权重按首次使用顺序在计算期间搬运。每批源数据写完后才发布对应描述符，序列器的 133 位发布位图阻止未就绪阶段取指或执行。
- FFN1 后段：FFN 描述符 `ctrl[29]=1` 时启用 ACC-direct，数据沿 `ACC65 → Q8.8 → 现有 ACC FIFO → bias/GELU/本地 MXFP8 量化` 直接流动，不再经过 spill SRAM 写回与读回解包；量化后的 G Entry 仍写回共享 SRAM，供 FFN2 AB 读取。`ctrl[29]=0` 保留原 spill 通路，便于回退与 A/B 对拍。

## 当前实测结果

| 指标 | 结果 |
|---|---:|
| 完整十二层任务周期 | 2,944,548 cycles |
| 单任务时间（150 MHz） | 19.630320 ms |
| 十二层任务吞吐 | 50.941605 task/s |
| 单层完整周期 | 245,379 cycles |
| 门铃周期 | 16,538 cycles |
| 单层搬运／计算重叠 | 214,618 cycles |
| 每层有效拷贝数据 | 88,425 bytes |
| 每层 32-bit 共享 SRAM 写 | 23,409 次 |
| LN1／LN2 数值与 Entry 对拍 | 十二层全部零失配 |

计时覆盖 host→DTCM、E203 固件 DTCM→共享 SRAM、SysBus 等待、描述符发布与解析、计算和完成握手。十二层结果来自 12 次独立层启动，下一层输入使用上一层真实 RTL 输出；Patch Projection、分类头和复位前准备不在该窗口内。

ACC-direct 十二层功能与计时结果保存在 `sim/results/sysbus32_acc_direct_release/`。关闭 `ctrl[29]` 的回退回归保存在 `sim/results/sysbus32_acc_direct_fallback/`，精确复现原 spill 通路的 323,044 cycles／层，且全部数值比较零失配。

## 同口径 DC 与功耗结果

工艺口径为 SMIC40 HVT TT／1.10 V／25 ℃、150 MHz、pre-CTS DC。两种通路使用同一份 RTL 和同一份映射网表，分别标注 12 tasks × 12 layers＝144 个真实 RTL 窗口的 SAIF；十二次任务重复同一套已验证十二层代表工作负载，并非十二条不同语音。

| 指标 | spill／fallback | ACC-direct | direct 相对变化 |
|---|---:|---:|---:|
| 单任务周期 | 3,876,528 cycles | 2,944,548 cycles | −24.04% |
| 单任务时间 | 25.843520 ms | 19.630320 ms | −24.04% |
| 十二层任务吞吐 | 38.694419 task/s | 50.941605 task/s | +31.65% |
| 赛题面积 | 1.011203 mm² | 1.011203 mm² | 同一网表 |
| 平均功耗（含共享 SRAM） | 19.7755 mW | 21.0043 mW | +6.21% |
| 单任务能耗（含共享 SRAM） | 511.0685 µJ | 412.3211 µJ | −19.32% |
| 平均功耗（不含共享 SRAM） | 9.8694 mW | 10.9775 mW | +11.23% |
| 单任务能耗（不含共享 SRAM） | 255.0600 µJ | 215.4918 µJ | −15.51% |

赛题面积包括 Engine、内部 SRAM、任务序列器与控制互连；复用 E203、TCM 和 512 KiB 共享 SRAM 不计面积。Engine＋内部 SRAM 为 0.970066 mm²，control 为 0.041137 mm²，合计 1.011203 mm²，距 2.25 mm² 上限余量为 1.238797 mm²。两种描述符模式复用同一网表，因此该表不用于分离 direct 逻辑的独立面积增量。

direct 删除了每层 64,000 次 spill 相关的 32-bit SysBus 共享 SRAM 访问，并将计算活动压缩到更短窗口；两种通路的平均功耗与单任务能耗均以最终网表和各自 144 窗口 SAIF 的实测结果为准。时钟功耗包含映射后的时钟引脚与门控负载，不包含物理 CTS 缓冲器和提取后的时钟线 RC。

最终时序与设计规则验收全部通过：Engine setup 最差 slack 为 0.00 ns、hold 为 +0.03 ns；control setup 为 +1.50 ns、hold 为 +0.16 ns；E203 setup／hold 均为 0.00 ns、MET；共享 SRAM setup 为 +0.59 ns、hold 为 0.00 ns、MET。四个分区均无非泄漏约束违例，Engine 的 transition／capacitance 违例已清零。当前结果不是 post-CTS／post-layout 签收。

结果凭证：

- `results/acc_direct_ppa/final_ppa.json`：direct 四分区功耗、面积与活动率标注。
- `results/acc_direct_fallback_ppa/final_ppa.json`：fallback 同网表对照结果。
- `results/acc_direct_ppa/comparison.json`：统一差值与百分比。
- `results/acc_direct_ppa/final_timing_drc_audit.json`：四分区最终时序与设计规则验收。
- `build/dc_final_reports/`：最终面积、max／min timing、约束和存储宏映射报告。

## 工程入口

- `attention_top/rtl/`：Attention、MXE、DMA、量化与 Softmax。
- `attention_top/rtl/shared_sram/shared_sram_sysbus_bridge.sv`：DMA／host 32-bit SysBus 仲裁与共享 SRAM 唯一实例。
- `attention_top/rtl/dma/datapath/dma_sram_adapter.sv`：256-bit 逻辑事务到 32-bit SysBus 的拆分。
- `rtl/ffn/encoder_ffn1_gelu_stream.sv`：可选 ACC-direct 与原 spill 数据通路。
- `rtl/`：LayerNorm、GELU、残差、任务序列器、E203 集成和公共门控。
- `filelists/encoder_e203_cpu_copy.f`：真实 E203 搬运仿真清单。
- `sim/firmware/e203_cpu_copy_pipeline.hex`：提前门铃与后台拷贝固件。
- `tools/run_sysbus32_contest.py`：十二层功能、计时和 SAIF 采集入口。
- `tools/analysis/sysbus32_pipeline_ppa.py`：SMIC40 DC 面积、时序与活动率功耗入口；通过 `--single-task-cycles` 显式绑定实测任务周期，并校验 144 窗口 SAIF manifest。

## 复验

在 Linux／WSL 的 `sim/` 目录构建 Verilator 模型后，从工程根目录执行：

```console
python tools/run_sysbus32_contest.py --simulator sim/build/e203_cpu_copy_acc_direct/Vencoder_e203_top --source sim/results/sysbus32_acc_direct_source --output sim/results/sysbus32_acc_direct_release --pipeline --task-start 0 --task-stop 1 --jobs 4 --force
```

预期状态为 `SYSBUS32_CONTEST_PASS`，十二层合计 2,944,548 cycles。官方冻结测试样本的完整 Top-1 准确率、形式等价以及 post-CTS／post-layout 签收不在当前已完成结果内。
