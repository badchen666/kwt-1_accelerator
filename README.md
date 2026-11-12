# KWT-1 Encoder：2 MXE × 2 lane + ICG 审查快照

当前分支基于 `3148be4` 的 ICG 工程，加入细粒度时钟门控、SRAM bank 门控与输入隔离，以及真实 E203 搬运、双槽流水馈送和 WFI 等待。部分 RTL 文件沿用历史名称 `mxfp8_4mxe_top.v`，当前实例配置为 **2 MXE × 2 lane**。

**功耗复核状态：已撤回此前 6.5326 mW、含现有时钟负载 6.9109 mW 及下降 77.6% 的结论。** 复核发现采样窗口变化，以及综合后自动门控时钟活动率传播偏低。面积、RTL 功能和吞吐结果继续保留。请首先阅读 [PPA 审查说明](docs/REVIEW_PPA_20261112.md) 与 [机器可读状态](release/ppa_review_status_20261112.json)。历史 `release/lowpower_driver_20261112.json` 中的功耗仅保留为待复核的原始记录，当前状态以新的审查索引为准。

| 指标 | 原 ICG 版本 | 当前候选 |
|---|---:|---:|
| 加速器综合面积 | 1.038089 mm² | 0.955540 mm²（下降 7.95%） |
| 已通过时序的目标频率 | 150 MHz | 150 MHz |
| setup / hold 违例数 | 0 / 0 | 0 / 0 |
| 每层：E203 搬运、启动至完成 | 177,892 周期 / 1.185947 ms | 177,901 周期 / 1.186007 ms |
| 12 层逐层任务合计 | 14.23136 ms | 14.23208 ms |
| 12 层等效吞吐 | 70.26735 次/s | 70.26380 次/s |
| 每层计算段（门铃至 done） | 58,005 周期 | 58,005 周期 |
| 候选最终功耗与能耗 | 原始约 60 mW 计算窗口结果已复现 | 待修正活动映射后核定 |

面积与功耗的计价对象为 `dma_parallel_top`，含 132 个 RAMSP128X16 和 8 个 RAMTP128X16 宏；E203、ITCM/DTCM、外部 512 KiB 共享 SRAM、IO 和布局后 CTS 另行计价。库角为 SMIC40 HVT TT、1.10 V、25℃，约束周期 6.667 ns。150 MHz 为已检查目标频率，尚未扫描最高可运行频率。

上述 12 层指标来自 12 次独立启动的完整层任务之和，覆盖真实 E203 数据搬运；层间输入输出已逐位核查。Patch Projection、分类头和离线输入准备另行统计。每层交付 88,425 有效字节、23,409 次 SRAM 写。候选已完成 48 次完整层验证，复核时又完成基准及候选共 24 次完整层验证；另有 2,304 个随机 MXE tile 的差分验证。

## 工程入口

- `attention_top/rtl/`：Attention、MXE、DMA、量化与 Softmax。
- `rtl/`：LayerNorm、GELU、残差、任务序列器、E203 集成和公共门控。
- `filelists/encoder_e203_cpu_copy.f`：真实 E203 搬运仿真清单。
- `sim/encoder_e203_cpu_copy_platform.sv`、`sim/src/encoder_e203_cpu_copy_power_main.cpp`：仿真平台和活动采样入口。
- `sim/firmware/e203_cpu_copy_wfi.hex`：双槽馈送和 WFI 固件。
- `syn/dc/scripts/synth_full_encoder_smic40.tcl`：综合和自动门控入口。
- `tools/analysis/icg_power_opt_20261112/`：本轮实验与复核维护脚本。

编译、仿真、SAIF、完整日志、网表和报告均保存在现用服务器。GitHub 只保存维护源码、说明及少量状态/哈希索引。远端实验根目录为 `/home/user005/work/encoder_icg_power_opt_20261112_v1`，历史结果保持原样。

审查分支：`codex/icg-ppa-review-20261112`。建议先核查时钟门控极性、串联门控的活动相关性、SRAM 条件活动、综合后等价性，以及统计窗口和计价范围，再接受候选功耗结论。
