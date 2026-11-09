# KWT-1 Encoder RTL 工程

本工程收拢当前已经完成的 KWT-1 Encoder RTL、真实 E203 控制链路、共享 SRAM 硬件任务序列器、真实样本仿真、独立整数 Golden、12 层逐层链接验证、单元测试源码和综合脚本。原始工作区目录保持不变，本目录作为后续统一维护和 Git 版本管理入口。

当前已完成**一个真实 KWT-1 输入的 12 层 Encoder 主体实测**：每层使用真实权重，下一层输入直接采用上一层 RTL 的 LN2 Q8.8 输出，直接调度和真实 E203＋固件＋硬件序列器两种控制路径均通过独立逐位验收。该结果不是单门铃连续 12 层调度，也不包含逐层主机权重预载、Patch Projection 和分类头。

## 目录结构

```text
encoder_top/
├── attention_top/               # Attention 子工程，可单独构建与回归
│   ├── rtl/
│   │   ├── attention/           # dma_parallel_top 集成顶层
│   │   ├── dma/                 # DMA 核心、数据通路和适配器
│   │   ├── mxe/                 # MXFP8 4-MXE 阵列及全部原语
│   │   ├── quantizer/           # FP32→MXFP8 块量化器
│   │   ├── softmax/             # Softmax、共享 S Vector／Exp Buffer
│   │   └── shared_sram/         # 512 KiB 共享 SRAM 行为模型
│   ├── filelists/attention.f
│   ├── sim/                     # 独立 Attention 仿真、输入和冻结基线
│   └── syn/                     # Attention 综合脚本
├── rtl/
│   ├── common/                  # ACC65→Q8.8 等公共转换
│   ├── residual/                # AWc、bias、残差和 LN 写回数据流
│   ├── layernorm/               # 在线统计、rsqrt、归一化及共享量化 Buffer
│   ├── ffn/                     # FFN1 数据流、bias 和 GELU 外围控制
│   ├── gelu/                    # Q8.8 LUT GELU 及 ROM
│   ├── e203/                    # 真实 E203＋Encoder 集成顶层
│   └── sequencer/               # 共享 SRAM 描述符硬件任务序列器
├── third_party/hbirdv2/         # E203 来源固定快照、许可证和 provenance
├── filelists/
│   ├── encoder_full.f           # 完整 Encoder 有序 RTL 清单
│   └── encoder_e203.f           # E203 控制链路增量 RTL 清单
├── sim/
│   ├── src/                     # 直接调度与 E203 C++ 逐周期测试平台
│   ├── firmware/                # E203 门铃／状态轮询固件
│   ├── unit/                    # LayerNorm／GELU／残差等单元测试
│   ├── data/                    # 真实 KWT-1 单层输入及 12 层逐层链接输入
│   ├── vectors/                 # 已生成的单元验证向量
│   ├── baseline/                # 已验收的完整 Encoder 冻结结果
│   └── Makefile                 # 构建、运行、独立检查、回归和 lint
├── model/                       # 整数 Golden 与其参考模型依赖
├── tools/                       # 验证、固件生成、向量生成和绘图脚本
├── docs/                        # 当前设计和验收资料
└── syn/                         # 完整 Encoder DC 脚本与宏适配 RTL
```

## 环境与一键回归

需要 Verilator 5.x、GNU Make、支持 C++14 的编译器、Python 3 和 NumPy。已验证的仿真器版本为 Verilator 5.052。

```bash
cd encoder_top/sim
make clean
make -j8 regression
```

默认启用 `FFN1_BACKPRESSURE_TRACE`，仅观测真实 FFN1 数据流，不改变调度。可用 `BACKPRESSURE=0` 构建不带观测逻辑的版本：

```bash
make clean
make -j8 regression BACKPRESSURE=0
```

常用入口：

```bash
make build             # 只构建完整 Encoder 仿真器
make run               # 运行真实样本并导出结果
make verify            # 独立整数 Golden 逐位检查
make regression        # 运行＋独立检查＋冻结基线比较
make e203-run          # 构建固件／描述符并运行真实 E203 端到端验收
make lint              # 完整 Encoder RTL lint
make attention         # 单独运行 Attention 子工程回归
make clean             # 仅清理 Verilator 构建产物
```

## 12 层逐层链接实测结果

12 层均已完成直接调度与真实 E203 控制运行，Q／K／V、Softmax P、PV、AWc、FFN、GELU、残差和 LN 的独立数值检查全部为 0 失配。150 MHz 下累计结果如下：

| 计时口径 | 累计周期 | 累计耗时 |
|---|---:|---:|
| 直接调度核心 | 202,944 cycles | 1.35296 ms |
| 直接调度含初始 X／Wq | 210,852 cycles | 1.40568 ms |
| **E203 doorbell→done，主口径** | **217,776 cycles** | **1.45184 ms** |
| E203 core | 209,736 cycles | 1.39824 ms |
| E203 boot→complete，逐层独立启动求和 | 218,136 cycles | 1.45424 ms |

完成 `sim/` 中的构建后，可从本目录重新运行：

```bash
python tools/run_kwt1_12layer_rtl.py --start 0 --stop 12
```

结果位于 `sim/results/kwt1_12layer/`。该目录只归档汇总 JSON 和独立检查报告，大型逐周期中间转储不纳入 Git。

设计与波形资料入口：

- [最新完整单层 Encoder 泳道图](docs/images/encoder_full_swimlane.png)
- [Attention／量化／LN 优化泳道图](docs/images/)
- [整体与模块设计文档](docs/design/)
- [MXFP8 数值规格和精度验证资料](docs/mxfp8/)
- [12 层实测汇总](sim/results/kwt1_12layer/summary.json)

## 单层冻结验收结果

基于 `sample00_down` 的 KWT-1 第 0 层完整 RTL 数据流：

| 项目 | 直接调度基线 | 真实 E203＋硬件序列器 |
|---|---:|---:|
| 单层 Encoder 核心延迟 | 16,912 cycles | 17,478 cycles |
| 150 MHz 核心耗时 | 112.746667 µs | 116.520000 µs |
| 含初始 X／Wq 装载 | 17,571 cycles，117.140000 µs | doorbell→done：18,148 cycles，120.986667 µs |
| CPU 复位释放→完成响应 | 不适用 | 18,178 cycles，121.186667 µs |
| LN1／LN2 Y、Entry codes／scales | 全项 0 失配 | 全项 0 失配 |

E203 写回已合并优化：V 按每列四行执行 16 B 写，Q／K 普通行布局按水平相邻双 tile 执行 32 B 写；相对仅完成 V 优化的版本，单层核心再减少 1,250 cycles，与直接调度的差距缩小至 566 cycles。

其他已验收特性：

- 独立整数 Golden 全项 0 失配；
- GELU 为真实 Q8.8 LUT512／Q20 RTL，8 lanes，II=1；
- E203 执行 ITCM 固件和 custom-3 NICE 指令，描述符由硬件序列器从共享 SRAM 读取；
- CPU 复位释放后测试平台只观察，不代替 E203 驱动任何算子控制信号。

`make regression` 成功时打印：

```text
ENCODER_REGRESSION_PASS: 16912 cycles, 112.746667 us @ 150 MHz; independent integer Golden and frozen timing/traffic baseline match
```

`make e203-run` 成功时打印 `E203_RTL_ENCODER_PASS`。仿真输出分别写入 `sim/results/encoder_full/` 和 `sim/results/e203_run/`，不会覆盖 `sim/baseline/` 中的冻结验收结果。

## 维护约定

- 完整 Encoder 的新增或修改 RTL 必须同步更新 `filelists/encoder_full.f`；E203／序列器增量文件同步更新 `filelists/encoder_e203.f`。
- E203 固件由 `tools/gen_e203_firmware.py` 生成；共享 SRAM 描述符由 `sim/src/e203_descriptor_export.hpp` 导出。
- Attention 内部修改以 `attention_top/` 为源，并同时运行 `make attention` 与完整 Encoder 回归。
- `gelu_rom.svh` 已内化到 `rtl/gelu/`，编译不再依赖原 `_github_upload` 路径。
- 正式完整回归只依赖本目录内的 RTL、输入、模型和脚本；`tools/` 中早期分析脚本保留用于追溯，不作为统一构建入口。
- 综合结果不包含 512 KiB 共享 SRAM 的面积；该存储在 DC 中按黑盒处理，不能把现有标准单元＋已计价宏面积当作完整芯片总面积。
