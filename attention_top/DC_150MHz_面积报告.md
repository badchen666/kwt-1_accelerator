# dma_parallel_top：SMIC40、150 MHz DC 面积报告

> **当前集成顶层结果请见 `DC_AI_Engine_当前顶层面积报告.md`。** 2026-11-08 的统一 N6 DC 已覆盖完整 Softmax、`AWc→bias＋X→LN1→signed MXFP8` 和全部复用 Buffer 宏，Total cell area 为 **1.926260534407 mm²**。本文件其余内容是 **2026-11-03 旧 Attention 顶层的历史基线**，不代表当前集成面积。

## 历史结果：五层平衡 absmax 比较树

运行批次：`run_20261103_224142`  
顶层：`dma_parallel_top`  
DC 版本：O-2018.06-SP1  
优化内容：仅将 `quant_absmax32` 的串行最大值链改为五层平衡比较树，不增加流水级，不修改接口、数值语义或综合约束。

| 指标 | 串行 absmax 基线 | 五层平衡比较树 | 变化 |
| --- | ---: | ---: | ---: |
| 关键路径长度 | 15.91 ns | **6.54 ns** | −58.89% |
| 逻辑级数 | 340 | **71** | −79.12% |
| Setup WNS | −9.34 ns | **0.00 ns（MET）** | 收敛 |
| Setup TNS | −3658.38 ns | **0.00 ns** | 收敛 |
| Setup 违例路径 | 1920 | **0** | 全部消除 |
| 总单元面积 | 1.378112 mm² | **1.358119 mm²** | −1.45% |
| 量化器面积 | 0.068873 mm² | **0.048713 mm²** | −29.27% |
| `absmax` 子模块面积 | 0.018256 mm² | **0.009344 mm²** | −48.82% |
| 顶层层次功耗估计 | 165.852 mW | **165.392 mW** | −0.28% |

最新最差路径已转移至 MXE：`g_mxe[2]` 的 `acc_carry0_reg[1]` 到 `overflow_out_reg`，不再位于量化器。功能验证方面，独立量化器 83 个数值块、4 项主测试和 6 项协议测试全部通过；完整单层 Attention 回归通过，修改前后的数值、周期和带宽 JSON 逐项一致，核心周期保持 8032。

本轮 setup 已收敛，但仍有 **10 条 max-transition、1 条 max-capacitance 和 32 条微小 hold 违例**，因此不能视为完整时序／设计规则签核通过。功耗仍为 DC 默认 vectorless、无 SAIF 的同流程参考值。512 KiB 共享 SRAM 和 E203 仍排除在外，264 个复用 Buffer SRAM 宏仍全部计入。

---

## 基线报告：串行 absmax

基线批次：`run_20261103_211419`  
顶层：`dma_parallel_top`  
DC 版本：O-2018.06-SP1

## 1. 基线结论

**排除 512 KiB 共享 SRAM 和 E203 后，串行 absmax 基线加速器子系统的 DC 总单元面积为 1.378112 mm²。**

该面积包含 DMA、NICE 适配器、FP32→MXFP8 量化器、4 个 4-lane MXE，以及权重／Activation 复用 Buffer 的 264 个工艺 SRAM 宏。当前顶层没有例化 E203，因此 E203 面积为零且不包含在总计中。

## 2. 综合口径

| 项目 | 设置 |
| --- | --- |
| 工艺 | SMIC40 |
| 标准单元 | SCC40NLL_VHSC40_HVT，TT／1.10 V／25 ℃ |
| 复用 Buffer SRAM | `RAMSP128X16`，TT／1.10 V／25 ℃ |
| 时钟 | 6.667 ns，约 150 MHz |
| 编译命令 | `compile_ultra -no_autoungroup` |
| 编译宏 | `USE_ACC`、`MXFP8_USE_SMIC40_SRAM` |
| 共享 SRAM | `u_r2/u_shared_sram` 保留为零面积黑盒，行为数组不参与综合 |
| E203 | 未例化，不计入面积 |
| 阶段 | Pre-layout、理想时钟，无布局布线寄生参数 |

## 3. 总面积分解

DC 报告原始单位为 µm²，下表换算为 mm²：

| 组成 | 面积（mm²） | 占总单元面积 |
| --- | ---: | ---: |
| 组合逻辑 | 0.414731 | 30.09% |
| 非组合逻辑 | 0.256639 | 18.62% |
| 复用 Buffer SRAM 宏 | 0.706741 | 51.28% |
| **总单元面积** | **1.378112** | **100%** |

其中：

- **标准单元面积**：0.414731＋0.256639＝**0.671370 mm²**；
- **SRAM 宏面积**：**0.706741 mm²**；
- 两者之和：0.671370＋0.706741＝**1.378112 mm²**。

## 4. 主要层次面积

| 层次 | 面积（mm²） | 占总面积 | 说明 |
| --- | ---: | ---: | --- |
| `u_mxe` | 1.208881 | 87.7% | 4-MXE、权重和 Activation 复用 Buffer |
| ├─ `u_mxfp8_4mxe` | 0.496867 | 36.1% | 4 个 4-lane MXE 运算阵列 |
| ├─ `u_activation_reuse_buffer` | 0.355927 | 25.8% | Activation 双 Bank 复用 Buffer |
| └─ `u_weight_cache` | 0.355927 | 25.8% | 权重双 Bank 复用 Buffer |
| `u_quantizer` | 0.068873 | 5.0% | FP32→MXFP8 块量化器 |
| `u_r2` | 0.027127 | 2.0% | DMA 核心、读写仲裁和共享 SRAM 适配逻辑 |
| `u_weight_adapter` | 0.023745 | 1.7% | 权重 Buffer 适配器 |
| `u_activation_adapter` | 0.023710 | 1.7% | Activation Buffer 适配器 |
| `u_packer` | 0.019252 | 1.4% | 量化结果到复用 Bank 的打包逻辑 |
| `u_nice_adapter` | 0.000975 | 0.1% | NICE 适配器 |
| `u_quant_read_adapter` | 0.000755 | 0.1% | 量化读适配器 |

4-MXE 及其复用 Buffer 合计为 1.208881 mm²，其余 DMA、量化器和适配逻辑合计约 0.169231 mm²。

## 5. SRAM 核查

| 检查项 | 结果 |
| --- | ---: |
| `RAMSP128X16` 数量 | **264** |
| 预期数量 | **264** |
| 组织 | 2 类 Buffer × 2 Bank × 66 宏 |
| 共享 SRAM 实例 | 1 个零面积黑盒 |
| 共享 SRAM 是否计入上述总面积 | **否** |
| E203 实例 | **0** |

面积报告中的 `Macro/Black Box area = 706741.470703 µm²` 与 264 个复用 Buffer SRAM 宏对应；共享 SRAM 没有增加该项面积。

## 6. 时序与功耗辅助结果

### 6.1 时序

本轮 **150 MHz setup 未收敛**，不能与“DC 流程完成”混为一谈：

| 指标 | 结果 |
| --- | ---: |
| 关键路径长度 | 15.91 ns |
| Setup WNS | −9.34 ns |
| Setup TNS | −3658.38 ns |
| Setup 违例路径 | 1920 |
| Hold WNS／TNS | 约 0.00／−0.03 ns |
| Hold 违例路径 | 32 |
| Max-transition／max-capacitance 违例 | 0／0 |

最差路径位于量化器，从 `u_quantizer/buf_seq_reg[0]` 到 `u_quantizer/wr_codes_reg[248]`，穿过 absmax 等组合逻辑。后续若需要 150 MHz 时序签核，应优先处理量化器组合路径，而不是根据本轮功能仿真中的 150 MHz 周期计数推断硬件时序已经通过。

共享 SRAM 为黑盒，本轮也不包含其内部时序弧和 E203 系统时序，因此不是完整 SoC signoff。

### 6.2 功耗

DC 默认 vectorless、无 SAIF 的顶层功耗估计为 **165.852 mW**，不包含共享 SRAM 和 E203。由于黑盒输出活动率未标注且没有真实工作负载波形，该数值仅保留为同流程参考，不用于实际能效或单次推理能耗结论。

## 7. 证据与产物

本地报告：

```text
attention_top/results/dc_smic40_150MHz/run_20261103_211419/
├── dc.log
├── manifest.env
├── result.txt
└── reports/
    ├── area.rpt
    ├── area_hier.rpt
    ├── memory_accounting.rpt
    ├── qor.rpt
    ├── timing_max.rpt
    ├── timing_min.rpt
    ├── final_constraints.rpt
    └── power_hier.rpt
```

服务器完整目录（另含网表、DDC、SDC 和 SVF）：

```text
/home/user005/work/attention_top/results/dc_smic40_150MHz/run_20261103_211419
```

## 8. 注意事项

- `Total cell area` 是 DC 单元和宏面积之和，不包括宏间距、布线通道、填充单元、电源网络及核心利用率，不是最终版图面积。
- 报告中的 `Total area` 因未指定 wire-load net interconnect area 而为 `undefined`，本报告统一使用有明确数值的 `Total cell area`。
- 日志中的共享 SRAM unresolved-reference 信息对应有意保留的黑盒，不是漏传共享 SRAM RTL。
- 本次旧版 DC 对 `hdlin_unresolved_modules` 给出了非致命 `CMD-104`，并回退为 Tcl 全局变量；黑盒实例和面积排除已核查。后续复现脚本已改为直接设置该 Tcl 全局变量。
