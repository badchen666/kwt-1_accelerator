# 2026-11-12：2 MXE × 2 lane ICG 候选审查入口

## 版本与实验范围

- 原工程基准：`3148be4979ff8e32516f3f434147915e533b3f8d`。
- 当前候选：本分支的细粒度门控、输入隔离、E203 搬运和 WFI 改动。
- 工艺库：SMIC40 HVT TT，1.10 V、25℃；目标周期 6.667 ns。
- 远端实验根目录：`/home/user005/work/encoder_icg_power_opt_20261112_v1`（下文记为 ROOT）。
- 综合面积、功耗对象：`dma_parallel_top`，含内部 132 SP + 8 TP SRAM 宏。E203、64 KiB ITCM、64 KiB DTCM、外部 512 KiB 共享 SRAM、IO、布局后的时钟树待单独计价。
- 性能对象：真实 E203 从 DTCM 搬运数据、启动加速器并等待完成。12 层数值为 12 次独立层任务之和，层间输入输出已核查。

## 改动及已核查结果

团队在原有模块门控基础上拆分 MXE 计算和复用缓存时钟，增加 11 token 排空、valid 级乘积/对齐/加法树/收尾门控、SRAM bank 门控和无效地址/写数据隔离；补充 N6、前端量化与 packer 空闲门控。综合脚本开启 Power Compiler 寄存器门控，并执行增量时序修复。`encoder_module_clk_gate` 的综合路径实例化 `CLKLANAQV0_12TH40`，仿真路径使用低电平透明锁存器与 AND。

软件使用 U8 搬运、2 NOP、两个 3,328 B 逻辑槽和流水 DTCM 馈送，WFI 固件随工程保存。完成/异常中断为持久的 `seq_done || seq_error`，MEIE=1、全局 MIE=0，唤醒后读取状态。IFU 使能比例从 100% 下降到约 67.40%，ITCM 从约 55.34% 下降到约 35.78%；EXU 仍在大部分时间保持时钟活动，CPU 整体节电尚需单独评估。

| 指标 | 基准 | 候选 | 变化 |
|---|---:|---:|---:|
| 加速器综合面积 / μm² | 1,038,089.280126 | 955,539.692064 | −7.9521% |
| SP / TP 宏数量 | 132 / 8 | 132 / 8 | 持平 |
| 150 MHz setup / hold 违例数 | 0 / 0 | 0 / 0 | 持平 |
| 每层搬运至完成 / 周期 | 177,892 | 177,901 | +9 |
| 12 层合计 / 周期 | 2,134,704 | 2,134,812 | +108 |
| 12 层合计 / ms（150 MHz） | 14.23136 | 14.23208 | +0.00072 |
| 12 层等效吞吐 / 次·s⁻¹ | 70.267353 | 70.263798 | −0.0051% |
| 每层门铃至 done / 周期 | 58,005 | 58,005 | 持平 |
| 最终功耗、节电比例、能耗 | 参考窗口见下文 | 待核定 | 原结论已撤回 |

48 次完整层回归、44 条层间激活连接核查、2,304 个随机 MXE tile 差分验证通过。当前复核又完成基准与候选各 12 层活动窗口采样，输出与既有验收结果逐位一致。软件每层搬运 88,425 有效字节、产生 23,409 次共享 SRAM 写。最高可运行频率尚未扫描。

## 功耗结论为何撤回

首先，历史 59.6810 mW 来自约 4.85764 ms 的直接计算活动窗口；后来的 29.1705 mW 和 6.5326 mW 来自约 14.23 ms 的 E203 完整搬运加计算窗口。搬运和等待段拉长平均窗口，直接比较会把窗口变化算成硬件收益。

其次，RTL SAIF 无法直接标注综合新插入的自动门控时钟。约 31.35% 的引脚由 RTL 活动直接标注，约 68.51% 由工具传播。复核发现，手工门控与自动门控串联时，工具低估了相关时钟的活动。一个具体实例位于 `mxfp8_block_dot_core_3`：

| 探针 | 有效翻转率 / 次·ns⁻¹ | 高电平概率 |
|---|---:|---:|
| 自动门控输入 CLK（手工门控后的 product_clk） | 0.0839750931 | 0.1399864802 |
| 自动门控输出 ENCLK | 约 0.014556 | 约 0.024261 |

此处 EN 经缓冲和延迟单元连接 `valid_in`，手工 product 门控的唤醒也来自 `valid_in`。输入时钟出现边沿时 EN 已有效，两个时钟应保持相同边沿数，传播结果却相差约 5.77 倍。请重点审查锁存器极性、使能相关性和综合后映射，并用实际映射网表活动确认。

将采样统一为每层 doorbell→done 后，得到以下工具原始输出。**候选仍含上述活动传播偏差，表中功耗仅供定位问题，候选数值暂不用于最终 PPA。** `clock_network` 包含当前综合网表的已有时钟负载，布局后 CTS 待单独加入。

| 原始输出 / mW | 历史直接计算窗口 | E203 基准计算窗口 | 候选计算窗口（待核定） |
|---|---:|---:|---:|
| Memory | 19.4711 | 21.6076 | 13.1363 |
| Register | 32.5695 | 33.5104 | 7.7975 |
| Combinational | 7.6404 | 8.0286 | 7.8023 |
| 非时钟组小计 | 59.6810 | 63.1466 | 28.7361 |
| 现有 Clock network | 2.7526 | 2.8674 | 1.2770 |
| 含现有时钟负载合计 | 62.4336 | 66.0141 | 30.0131 |

另一个一致性检查也未通过：旧候选全任务输出为 `6.9109 mW × 14.232791604 ms ≈ 98.36 μJ`，而该任务的计算子窗口输出为 `30.0131 mW × 4.64063202 ms ≈ 139.28 μJ`。完整任务能量应覆盖其中的计算能量，因此这两组估算不能同时成立。后续须检查自动门控时钟及 SRAM CLK/CEN 联合活动，重新获取可信的平均功耗和能耗。

此前“6.5326 mW”“含时钟 6.9109 mW”“下降 77.6%”及相应约 93/98 μJ 结论均撤回。保留历史 JSON、网表、活动文件和报告原始字节，新增本说明和状态索引记录修正。

## 复核入口与证据

所有完整证据留在服务器。本仓库提供源码和少量定位索引：

- `ROOT/power_reconciliation_20261112/power_comparison.json`：历史与同计算窗口三组原始结果。
- `ROOT/power_reconciliation_20261112/active_sampling.json`：新增 24 次完整层验证与采样状态。
- `ROOT/power_reconciliation_20261112/active/{baseline,final}/summary.json`：各层周期、数据与活动索引。
- `ROOT/power_reconciliation_20261112/clock_probe_effective/reports/clock_probe.txt`：`switching_activity` 与 `static_probability` 有效值。
- `ROOT/power_reconciliation_20261112/clock_probe_effective/reports/net_power_calculation.rpt`：相关时钟网的功耗计算。
- `ROOT/final/synthesis_timing_fixed/`：本轮候选实际映射和时序报告。
- `ROOT/final/mapping_audit_timing_fixed.json`：最终空闲门控改接的映射核查。
- `release/ppa_review_status_20261112.json`：本审查快照的指标状态与 SHA-256 索引。
- `release/lowpower_source_manifest_20261112.json`：既有已测试维护文件哈希，保留原样。

`tools/analysis/icg_power_opt_20261112/` 保留本轮准备、仿真、综合、活动合并及复核脚本。`common.py` 中路径指向已托管的基准、数据和工具。脚本按实验目录的既有状态编排，部分入口要求新目录；请先阅读入口并使用新的 run 路径复验，保留历史证据。EDA 作业继续使用现有 `with_eda_slot.sh`。

在服务器查看已有结果可先执行：

```bash
cat /home/user005/work/encoder_icg_power_opt_20261112_v1/power_reconciliation_20261112/power_comparison.json
cat /home/user005/work/encoder_icg_power_opt_20261112_v1/power_reconciliation_20261112/clock_probe_effective/reports/clock_probe.txt
```

重建真实 E203 搬运模型使用 `filelists/encoder_e203_cpu_copy.f` 和 `sim/src/encoder_e203_cpu_copy_power_main.cpp`，开启 `--trace-saif`。库文件、宏模型、映射网表、SAIF/VCD、模型二进制和完整日志均保留在现用服务器。候选最终功耗需要映射后门控时钟的真实活动或经过验证的条件活动标注；并应同时检查全任务与计算窗口的能量可加性。
