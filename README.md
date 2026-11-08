# KWT-1 单层 Encoder RTL 工程

本工程收拢当前已经完成的 KWT-1 第 0 层 Encoder RTL、真实样本仿真、独立整数 Golden、单元测试源码和综合脚本。原始工作区目录保持不变，本目录作为后续统一维护和 Git 版本管理入口。

当前实测范围是**一个真实 KWT-1 输入的一层 Encoder**，不是完整 12 层网络，也不包含 E203 CPU 或固件。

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
│   └── gelu/                    # Q8.8 LUT GELU 及 ROM
├── filelists/encoder_full.f     # 完整 Encoder 有序 RTL 清单
├── sim/
│   ├── src/                     # 完整 Encoder C++ 逐周期测试平台
│   ├── unit/                    # LayerNorm／GELU／残差等单元测试
│   ├── data/                    # 真实 KWT-1 第 0 层输入
│   ├── vectors/                 # 已生成的单元验证向量
│   ├── baseline/                # 已验收的完整 Encoder 冻结结果
│   └── Makefile                 # 构建、运行、独立检查、回归和 lint
├── model/                       # 整数 Golden 与其参考模型依赖
├── tools/                       # 验证、向量生成、绘图和历史调试脚本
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
make lint              # 完整 Encoder RTL lint
make attention         # 单独运行 Attention 子工程回归
make clean             # 仅清理 Verilator 构建产物
```

## 当前冻结验收结果

基于 `sample00_down` 的 KWT-1 第 0 层完整 RTL 数据流：

| 项目 | 结果 |
|---|---:|
| 单层 Encoder 核心延迟 | 17,419 cycles |
| 150 MHz 核心耗时 | 116.126667 µs |
| 含初始 X／Wq 装载 | 18,078 cycles，120.52 µs |
| FFN1＋GELU＋G 量化 | 6,037 cycles |
| 独立整数 Golden | 全项 0 失配 |
| GELU | 真实 Q8.8 LUT512／Q20 RTL，8 lanes，II=1 |
| LN1／LN2 Entry | 各 50 个，data／scale 均逐位一致 |

`make regression` 成功时打印：

```text
ENCODER_REGRESSION_PASS: 17419 cycles, 116.126667 us @ 150 MHz; independent integer Golden and frozen timing/traffic baseline match
```

仿真输出写入 `sim/results/encoder_full/`，不会覆盖 `sim/baseline/` 中的冻结验收结果。

## 维护约定

- 完整 Encoder 的新增或修改 RTL 必须同步更新 `filelists/encoder_full.f`。
- Attention 内部修改以 `attention_top/` 为源，并同时运行 `make attention` 与完整 Encoder 回归。
- `gelu_rom.svh` 已内化到 `rtl/gelu/`，编译不再依赖原 `_github_upload` 路径。
- 正式完整回归只依赖本目录内的 RTL、输入、模型和脚本；`tools/` 中早期分析脚本保留用于追溯，不作为统一构建入口。
- 综合结果不包含 512 KiB 共享 SRAM 的面积；该存储在 DC 中按黑盒处理，不能把现有标准单元＋已计价宏面积当作完整芯片总面积。
