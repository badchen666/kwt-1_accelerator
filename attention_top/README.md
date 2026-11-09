# KWT-1 单层 Attention RTL 与仿真工程

本目录集中管理当前单层 Attention 数据流所需的 RTL、仿真源码、真实 KWT-1 第 0 层输入、回归脚本和结果。顶层模块为 `dma_parallel_top`。

当前配置为：**4-MXE＋真实 Softmax RTL＋单套 4 路倒数单元＋128 项 S Vector FIFO＋128 项 Exp FIFO**。Softmax 所需 RTL 已收归本目录，默认编译不再引用 `softmax_desgin/`。

## 1. 目录结构

```text
attention_top/
├── filelists/
│   └── attention.f                  # 62 个默认仿真 RTL 文件的有序清单
├── rtl/
│   ├── attention/
│   │   └── dma_parallel_top.sv       # 单层 Attention 集成顶层
│   ├── dma/
│   │   ├── core/                    # 描述符、配置、在线流水线、读写接口和仲裁
│   │   ├── datapath/                # DMA 数据通路与共享 SRAM 适配
│   │   └── adapters/                # Weight／Activation／Quant／NICE 适配器
│   ├── quantizer/                   # FP32→MXFP8 块量化器及原语
│   ├── mxe/
│   │   ├── primitives/              # 解码、乘法、指数、CSA 等基础单元
│   │   ├── accum/                   # 流式累加和可变移位
│   │   ├── blockdot/                # 块点积和 Wallace 树
│   │   ├── finalize/                # LZA、FP32 打包和最终化
│   │   ├── compat/                  # LLMT 与块累加兼容模块
│   │   ├── array/                   # 4-MXE 阵列及复用 Buffer 顶层
│   │   └── system/                  # 复用 Buffer SRAM 及控制
│   ├── softmax/                     # 当前 Softmax 全部 RTL／头文件，共 17 个文件
│   │   ├── acc65_to_softmax_fx16.sv
│   │   ├── mxe_result_output_select.sv
│   │   ├── softmax_s_vector_fifo.sv
│   │   ├── softmax_s_tile_max4.sv
│   │   ├── softmax_exp8_pipe.sv
│   │   ├── softmax_exp_uq15_lut.svh # exp 查找表，被 exp8_pipe 包含
│   │   ├── softmax_exp_fifo128.sv
│   │   ├── softmax_reciprocal_u53_x4.sv
│   │   ├── softmax_normalize8_pipe.sv
│   │   ├── softmax_probability_block_buffer.sv
│   │   ├── attention_softmax_s2_core.sv
│   │   ├── softmax_probability_scale.sv
│   │   ├── softmax_probability_e4m3.sv
│   │   ├── softmax_mxfp8_entry_packer.sv
│   │   ├── activation_fill_arbiter.sv
│   │   ├── attention_softmax_s4_datapath.sv
│   │   └── softmax_sram_1r1w.sv     # 工艺宏适配，不进入默认行为级仿真清单
│   └── shared_sram/                 # 512 KiB 多 Bank 共享 SRAM 行为模型
├── sim/
│   ├── Makefile                     # 构建、严格运行、当前回归、绘图和 lint
│   ├── src/
│   │   ├── attention_main.cpp       # 并行调度、逐周期驱动、数值与周期检查
│   │   └── attention_reference.hpp  # 数值、量化与矩阵参考模型
│   ├── scripts/
│   │   ├── run_packaged_regression.py # 当前封装版本完整回归与基线比对
│   │   ├── export_attention_inputs.py # 可选：重新导出真实 KWT-1 输入
│   │   ├── plot_s4_dataflow_timeline.py # 通用单层数据流时间图，保留历史文件名
│   │   ├── plot_timeline.py          # R9 历史时间图
│   │   └── compare_results.py        # 两份 JSON 严格比较
│   ├── data/kwt1_layer0_attention.bin # 真实第 0 层输入及 FP32 黄金张量
│   ├── results/                     # JSON、P Entry、日志和时间图
│   └── build/                       # Verilator 生成目录
└── syn/                             # 当前统一 N6 DC 脚本及历史综合脚本；口径见面积报告
```

## 2. 当前单层数据流

```text
离线 MXFP8：X、Wq、Wk、Wv
        │
        ▼
共享 SRAM ──DMA──> Activation／Weight 双 Bank 复用 Buffer
        │                         │
        │                         ▼
        │                       4-MXE
        │                         │
        │       Q／K／V：ACC65→FP32写回共享 SRAM
        │                         │
        │                         ▼
        │             FP32→MXFP8 量化器＋Entry Packer
        │                         │
        │                         └──直写非活跃复用 Bank
        │
        │       QKᵀ：ACC65→SQ8.8，不写共享 SRAM
        │                         │
        │                         ▼
        │             FX16 Softmax＋本地 MXFP8 编码
        │                         │
        │                         └──100 个 P Entry 直写 AB0
        │
        └──────PV_lo／PV_hi：FP32 写回并最终 DMA 读回校验
```

本目录的“单层 Attention”只包括 Q／K／V、QKᵀ、Softmax 和 PV，**不包括**注意力输出投影、残差、LayerNorm、FFN、GELU 或完整 12 层控制。

## 3. 环境与一键复现

需要 Verilator、GNU Make、C++14 编译器和 Python 3。绘图额外需要 `matplotlib`。服务器环境可执行：

```bash
export VERILATOR_ROOT=/home/user005/tmp/vlenv/share/verilator
export PATH=/home/user005/tmp/vlenv/bin:$PATH
cd attention_top/sim
make clean
make -j4
make regression
make plot
```

`make regression` 会依次：

1. 运行真实 RTL 单层仿真；
2. 检查数值、量化 Block、NICE／DMA、Softmax Entry、Bank 和最终读回；
3. 将完整 JSON 与 `sfifo128_attention_results.json` 比较；
4. 将 100 个 P Entry 与 `sfifo128_s4_p_entries.bin` 逐字节比较；
5. 单独报告旧双倒数性能门限状态。

迁移／当前配置一致时打印：

```text
PACKAGED_ATTENTION_REGRESSION_PASS
LEGACY_S4_PERFORMANCE_GATE_FAIL
```

第二行是当前单倒数方案的真实性能状态，不是数值或封装迁移失败。脚本返回 0 仅表示**当前配置与冻结的 128 项基线完全一致**；没有修改 C++ 中的旧门限。

### 单独使用各入口

```bash
make lint                 # 默认 RTL 的 Verilator lint
make -j4                  # 只构建仿真器
make run                  # 原始严格 S4 运行；当前配置预期返回 2
make regression           # 当前封装版本的完整一致性回归
make plot                 # 根据当前 RESULT 生成 PNG＋SVG 时间图
make data                 # 可选：从归档权重和激活重新生成输入 bin
make clean                # 只清理 Verilator 构建目录
```

可通过变量覆盖输入和输出：

```bash
make regression INPUT=data/kwt1_layer0_attention.bin RESULT=results/my_run.json
make plot RESULT=results/my_run.json
```

`make run` 保留原始严格 S4 判定：`max Group II≤50` 且 `QK credit stall=0`。当前单倒数配置分别为 55 和 51，因此打印 `ATTENTION_VALIDATION_FAIL` 并返回 2；不要把该返回码误判为仿真崩溃。

## 4. 当前实测结果

当前冻结基线为 `sim/results/sfifo128_attention_results.json`：

| 指标 | 当前结果 |
| --- | ---: |
| 核心周期 | **6758 cycles** |
| 150 MHz 核心时间 | **45.05333333 μs** |
| MXE 发射周期／发射率 | 5250／**77.68570583%** |
| 共享 SRAM 读／写授权利用率 | 46.478248%／50.384729% |
| 平均有效读／写带宽 | 13.698727／16.123113 B/cycle |
| QK credit stall／最大 Group II | 51／55 cycles |
| P_lo 就绪／QK 结束 | 6396／6646 cycles |
| P_hi 就绪／PV_lo 结束 | 6891／7930 cycles |
| 量化 Block | 652 real＋4 padding |
| 量化器最大 outstanding | 2 |
| P 共享 SRAM 流量 | **0 B** |
| 最终 O_lo／O_hi DMA 读回 | **逐位一致** |
| PV 相对 FP32 L2 | 0.02230712128 |
| P Entry SHA-256 | `50544f578af462a2cc0cf64d67d6a9120a87dfe45ebd9406400d006355dbb7ab` |

历史 R9 为 8032 cycles；当前版本减少 1274 cycles。历史双倒数 S4 为 6638 cycles、Group II＝50、credit stall＝0，但面积更高，不能把旧结果当作当前配置结果。

默认输出文件：

```text
sim/results/attention_results.json
sim/results/attention_run.log
sim/results/s4_qk_fx16.bin          # 文件名保留 S4 历史前缀
sim/results/s4_p_entries.bin        # 100×132 B，含 padding Entry
sim/results/attention_dataflow_timeline.png
sim/results/attention_dataflow_timeline.svg
```

## 5. 输入数据边界

`data/kwt1_layer0_attention.bin` 已随工程提供，正常 RTL 回归不需要模型仓库或 Python 虚拟环境。它包含一个真实 KWT-1 样本的第 0 层 X、Wq、Wk、Wv 和 FP32 黄金 Q／K／V／S／P。

只有执行 `make data` 重新导出时，才需要工作区的 `mxfp8_verification_archive/`、NumPy 和已归档激活。X／Wq／Wk／Wv 在 C++ 测试平台中按冻结规则离线量化后预装，仿真不计这套预装过程的内部量化请求。

4445 条 KWT-1 Top-1 结果来自独立的全网 bit-exact 软件模型，不是 12 层硬件 RTL 仿真。当前 RTL 的实测范围是一个真实输入的第 0 层 Attention 数据流。

## 6. 综合与维护约定

- 后续单层集成修改统一以本目录为源，更新 `filelists/attention.f`，不要再引回 `softmax_desgin/rtl/`。
- `softmax_sram_1r1w.sv` 例化 `RAMTP128X16`，只在定义 `SOFTMAX_USE_SMIC40_SRAM` 并提供工艺宏库时使用，因此不列入默认行为级仿真清单。
- 修改 RTL 后必须重新运行 `make regression`；如果调度或周期有意改变，应建立新的基线并单独审核数值结果，不能继续要求整份周期 JSON 与旧基线相同。
- 当前完整 Encoder DC 使用根工程的 `filelists/encoder_full.f` 和 `syn/dc/run_full_encoder_dc_150mhz.sh`，覆盖完整 Softmax、两次残差／LayerNorm、FFN1／FFN2、真实 GELU RTL、共享 SRAM spill 与复用 Buffer 宏。连续化版本 `run_20261109_021910` 的 Total cell area 为 **2.111763295624 mm²**，其中标准单元 **1.327377559296 mm²**、已计价 SRAM 宏 **0.784385736328 mm²**；较上一版增加 **0.012431243676 mm²（0.592152%）**。150 MHz pre-layout setup 已收敛，但仍有 8 条微小 hold、13 条 max-transition 及 29 条 min-capacitance 显示精度余项，不能宣称完整 signoff。N6 历史基线 `run_20261108_004647` 为 **1.926260534407 mm²**，与当前结果的差值包含新增 FFN／GELU，不能当作 FIFO 改造的净收益。详见 `DC_AI_Engine_当前顶层面积报告.md`；`DC_150MHz_面积报告.md` 保留旧 Attention 顶层历史基线。默认 `attention.f` 仍用于不含 N6 的 Attention 行为级回归。
- 本目录不包含 E203 CPU、完整固件或完整 12 层硬件模型。NICE 请求由 C++ 测试平台按协议驱动。

实现状态和后续完整模型工作见 `KWT-1当前实现与待实现流程.md`，参数及优化方向见 `单层Attention参数与优化方向.md`。
