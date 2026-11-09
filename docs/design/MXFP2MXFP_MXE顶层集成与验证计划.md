# mxfp2mxfp_mxe 顶层集成与验证计划

版本：v1.0  
日期：2026-10-29  
任务性质：顶层 RTL 集成、可旁路量化路由、完整前端仿真与独立验收  
目标顶层：`mxfp2mxfp_mxe`

> 本文件是设计与验证计划，不代表顶层 RTL 或联调已经完成。执行者必须提交 RTL、测试、原始日志和验收报告，由独立验收者复核后才能宣布通过。

## 1. 任务目标

设计顶层模块 `mxfp2mxfp_mxe`，将现有 MXE 算子与 v2 流式量化器直接连接，形成：

```text
MXFP8 activation＋MXFP8 weight
        │
        ▼
      MXE GEMM
        │ FP32
        ▼
可旁路量化与路由控制
        │
        ├─ BYPASS：FP32 原样输出
        ├─ QUANT_ACT：MXFP8 ACT 写主存
        ├─ QUANT_K：MXFP8 WGT 写权重缓存 inactive bank
        └─ QUANT_V：MXFP8 WGT 写权重缓存 inactive bank
```

必须实现并验证：

1. MXE 的 FP32 输出直接连接量化器，不再由软件预生成 Q/K/V 向量代替投影 MXE。
2. 量化器可选择旁路；旁路时 FP32 数据和 valid 语义正确，不产生 ACT/WGT 写。
3. 非旁路时，根据 MXE 输出在下一次计算中的角色选择 ACT、K_WGT 或 V_WGT。
4. ACT 写主存 data/scale 区；K/V 写权重复用乒乓 Buffer 的 inactive bank。
5. 支持 MXE 无输出 ready 的约束，使用发射前信用和 drain 防止输出覆盖。
6. 完成真实 `X→Q,K→QKᵀ` 和 `X→V，P→PV` 完整 99 行联调。
7. 保持 MXE 与量化器已有数值、地址和回归结果，输出可独立复核的验收报告。

## 2. 设计范围与边界

### 2.1 本任务包含

- `mxfp2mxfp_mxe` 顶层 RTL。
- MXE FP32 输出到量化器的直接连接。
- BYPASS／QUANT_ACT／QUANT_K／QUANT_V 四种输出模式。
- 输出事务描述符、坐标传递、模式锁存和完成状态。
- ACT 主存写接口、WGT 权重缓存写接口和 FP32 旁路接口。
- MXE 发射前信用、在途输出计数、下游停顿和模式切换控制。
- 权重缓存 bank 分配、inactive bank 写和合法边界切换。
- 软件位精确参考模型、单元/集成/压力仿真及验收报告。

### 2.2 不包含

- 不修改 MXE 点积、流式累加、LZA、finalizer 和量化数值公式。
- 不实现 Softmax、LayerNorm、GELU、残差等算子本身。
- 主存不作为顶层内部 SRAM 实现；顶层只提供 ACT 写接口，testbench 使用地址驱动主存模型。
- 不完成完整 12 层 Encoder、SoC 或端到端 KWT-1 硬件推理。
- 不运行 DC，不给出频率、面积和功耗结论。
- 不用软件字典、捕获重放或预生成 Q/K/V FP32 输入替代真实投影直连验收。

## 3. MXE 算子与量化器设计报告要求

执行者必须在 `docs/DESIGN.md` 中分别报告两个子系统，不能只描述顶层连线。

### 3.1 MXE 算子报告

至少说明：

- MXFP8 activation/weight 输入格式和 32 元素共享 scale 规则。
- 16-lane、32 元素归约的阵列组织。
- 输入行 Buffer、权重缓存和 `row_reuse_en` 的作用。
- FP32 输出位宽、valid 时序和输出无 ready 的约束。
- `K_MAX/N_MAX/K_BLOCKS/N_TILES` 参数及本顶层使用值。
- 权重缓存地址、读基址、单端口冲突和 bank 切换规则。
- MXE 输出坐标如何由层调度器生成并随 FP32 结果送到量化器。
- 本任务是否修改 MXE；若修改，列出完整 diff 和新增回归。

### 3.2 v2 量化器报告

至少说明：

- ACT/K：`2×32×FP32＝256 Byte` block 乒乓。
- V：`32×16×FP32＝2 KiB` tile，沿 token 方向量化。
- K：两个 feature block 的 WGT 组装，共 1,056 Byte。
- V：16-lane WGT 组装，528 Byte。
- absmax、E8M0、E4M3 RNE、饱和、全零和尾块规则。
- ACT 主存 data/scale 地址公式。
- K 的逻辑转置、V 的 token K block 和 N tile 映射。
- `fp32_credit/act_write_credit/wgt_write_credit` 的含义和限制。
- v1 全局地址问题已在 v2 修复的证据。

### 3.3 顶层新增逻辑报告

至少说明：

- 四种输出模式和旁路选择点。
- MXE 输出坐标与量化事务描述符的对应关系。
- 模式锁存、在途事务和完成条件。
- 信用预留、输出 drain 和非法调度处理。
- 权重 bank 分配和不同矩阵的缓存地址规划。
- V 的 N-tile 优先调度及不启用跨 N tile 行复用的约定。

## 4. 旁路与非旁路规则

### 4.1 模式定义

建议顶层模式编码：

| 顶层模式 | 含义 | 输出目标 |
| --- | --- | --- |
| `OUT_BYPASS` | 量化器完全旁路 | FP32 输出接口 |
| `OUT_QUANT_ACT` | FP32→MXFP8 activation | 主存 data/scale 区 |
| `OUT_QUANT_K` | FP32→MXFP8 K weight，逻辑转置 | 权重缓存 inactive bank |
| `OUT_QUANT_V` | FP32→MXFP8 V weight，沿 token 量化 | 权重缓存 inactive bank |

内部量化器原有 ACT/K/V 编码可以保持不变，由顶层完成模式映射。

### 4.2 KWT-1 数据流选择表

| MXE 计算 | 输出 | 下一步操作 | 顶层模式 | 原因 |
| --- | --- | --- | --- | --- |
| `X×Wq` | Q | 作为 QKᵀ activation | `OUT_QUANT_ACT` | 量化后写主存，QKᵀ 前读回行 Buffer |
| `X×Wk` | K | 作为 QKᵀ weight | `OUT_QUANT_K` | 量化、转置并写权重缓存 |
| `Q×Kᵀ` | S | 缩放和 Softmax | `OUT_BYPASS` | 保持 FP32，不提前量化 |
| `P×V` | A | 作为输出投影 activation | `OUT_QUANT_ACT` | 量化后写主存，供 `A×Wc` 使用 |
| `X×Wv` | V | 作为 PV weight | `OUT_QUANT_V` | 沿 token 量化并写权重缓存 |
| `A×Wc` | Y | bias、残差和 LN1 | `OUT_BYPASS` | 保持 FP32/高精度 |
| `X₁×W1` | H | bias 和 GELU | `OUT_BYPASS` | 量化应发生在 GELU 之后 |
| `G×W2` | Z | bias、残差和 LN2 | `OUT_BYPASS` | 保持 FP32/高精度 |

P 和 G 不是 MXE 直接输出：

- P 来自 Softmax，G 来自 GELU。
- 它们仍可复用独立量化器的 ACT 模式。
- 若顶层增加外部 FP32 量化源 mux，必须作为独立接口明确验证；不能用该 mux 绕过 MXE 投影直连测试。

### 4.3 真正的旁路数据通路

BYPASS 必须是真正的数据旁路：

```text
MXE FP32 ───────────────────────────► FP32 输出
       └─× 不进入 FP32 block FIFO/V tile
       └─× 不执行量化/反量化
       └─× 不产生 ACT/WGT 写
```

禁止采用“先量化成 MXFP8，再解码回 FP32”的伪旁路，因为那会改变数值。

旁路输出必须保留：

- 512-bit、16-lane FP32 位型；
- 输出 valid；
- 全局 row、col_base 和 last；
- MXE 原始输出顺序。

首版允许 BYPASS 与量化模式延迟不同，验证按事务和坐标对齐，不要求四种模式固定同延迟。若系统需要固定延迟，必须另加明确规格和测试。

### 4.4 模式切换规则

- 模式在一个 MXE 输出事务完成前不得改变。
- 切换前必须等待 MXE 输出 drain、量化器 FIFO/tile drain、ACT/WGT 输出握手完成。
- `busy` 必须覆盖全部在途过程，`done` 只能在所有输出和写回完成后产生。
- BYPASS 事务不得残留量化输出；量化事务不得残留 FP32 旁路 valid。
- 忙碌期间修改模式、地址、bank 或描述符必须被拒绝或报协议错误。

## 5. 顶层微架构

### 5.1 模块划分

```text
mxfp2mxfp_mxe
├─ mxe_input_and_weight_cache_control
├─ mxfp8_mxe_full
├─ mxe_output_coordinate_tracker
├─ output_transaction_controller
│  ├─ 模式锁存
│  ├─ 在途输出计数
│  ├─ 发射前信用预留
│  └─ drain/done/error
├─ fp32_mxfp8_stream_quantizer
├─ FP32 bypass output register（可选一级）
├─ ACT main-memory write interface
└─ WGT weight-cache write/bank interface
```

### 5.2 数据选择

```text
                         ┌────────────────────► fp32_valid/data/row/col/last
MXE FP32＋坐标 ──────────┤ BYPASS
                         │
                         └─► v2 量化器 ────────► ACT 主存写
                                  │
                                  └────────────► WGT 权重缓存写
```

同一拍只能选择一个逻辑输出方向。顶层不得复制 valid 到旁路和量化两条路径。

### 5.3 输出坐标

MXE 本体只输出 FP32 向量和 valid，顶层调度器必须提供与每个输出对应的：

```text
out_row
out_col_base
out_last
out_transaction_id
```

坐标必须与 MXE 发射计划一一对应，并通过在途队列或等效计数机制对齐。禁止仅根据输出到达顺序猜坐标而不验证队列深度和乱序风险。

### 5.4 信用与在途输出

MXE 没有输出 ready，因此顶层必须在发射前检查：

1. MXE 到量化器之间可容纳全部在途 FP32 输出。
2. ACT/K block FIFO 或 V tile 有足够空间。
3. ACT/WGT 输出寄存器和下游写信用足够。
4. 坐标跟踪队列有足够空间。
5. K/V 目标 bank 不与当前计算读 bank 冲突。

若任一条件不足，停止后续 MXE 发射并等待 drain。`fp32_credit` 不能只在软件无延迟驱动场景下验证，必须与真实 MXE 输出延迟联合测试。

首版不承诺无限 backpressure；必须给出最大在途输出数和信用计算公式。

## 6. 顶层逻辑接口计划

信号名可微调，事务语义不得改变。

### 6.1 控制与描述符

至少包括：

```text
req_valid / req_ready
req_out_mode[1:0]
req_src_row_base / req_src_col_base
req_valid_rows / req_valid_cols
req_kblocks_total / req_global_kblock / req_ntile_base
req_act_data_base / req_act_scale_base
req_wgt_base / req_wgt_bank
req_last
cur_wgt_rd_bank
```

BYPASS 模式下 ACT/WGT 基地址可以为零并被忽略；量化模式下沿用 v2 的地址和范围检查。

### 6.2 MXE 输入与权重缓存

保留现有接口语义：

```text
valid_in / last_in / row_reuse_en / mxe_calc_done
data_in[255:0] / scale_data_in[7:0]
weight_in[4095:0] / scale_weight_in[127:0]
weight_cache_en
weight_cache_wr_*（静态权重或预取用）
weight_cache_bank / weight_cache_rd_base
```

动态 K/V 的量化写口与静态权重预取写口需要仲裁。任何时刻最多一个完整 16-lane WGT 写事务，且不得与计算读 bank 冲突。

### 6.3 FP32 旁路输出

```text
fp32_valid_out
fp32_ready_in
fp32_data_out[511:0]
fp32_row_out[6:0]
fp32_col_base_out[8:0]
fp32_last_out
```

`fp32_ready_in` 只用于下游接收和信用归还，不能被误解为可直接反压 MXE。若首版无输出 FIFO，必须规定下游始终可接收，或由调度器提前停止 MXE 发射。

### 6.4 ACT/WGT 输出

沿用 v2 接口：

```text
ACT：valid/ready、256-bit data、8-bit scale、data/scale 字节地址、row/kblock/last
WGT：valid/ready、4096-bit data、128-bit scale、addr/bank/ntile/kblock/last
```

### 6.5 状态与错误

至少提供：

```text
busy、done、error、error_code
mxe_output_credit、act_write_credit、wgt_write_credit
inflight_count
```

错误覆盖：非法模式、坐标失配、信用下溢、输出队列溢出、模式忙时切换、地址溢出、重复/缺失输出、同 bank 读写冲突，以及量化与旁路 valid 同时有效。

## 7. 各模式数据流

### 7.1 BYPASS

```text
MXE FP32 → 旁路寄存/直接输出 → Softmax、GELU、残差或 LN
```

验收重点：FP32 位型完全不变、坐标一致、无量化写、无残留 valid。

### 7.2 QUANT_ACT

```text
MXE FP32 → ACT/K block FIFO → 量化
         → 主存 data/scale 写
         → 后续按地址读回 activation 行 Buffer
```

地址保持：

```text
block_index   = global_row×K_BLOCKS_TOTAL + global_kblock
data_address  = act_data_base  + block_index×32
scale_address = act_scale_base + block_index
```

Q 和 PV 输出 A 均必须覆盖完整 99×64、198 个 ACT block。

### 7.3 QUANT_K

```text
X×Wk → MXE FP32 K → 每个 token 两个 feature block
     → 16-lane 逻辑转置组装
     → 权重 inactive bank
```

完整 K 为 99×64，输出 14 个 WGT block；最后 token tile 只有 3 个有效 lane。

### 7.4 QUANT_V

采用已经确认的 N-tile 优先调度：

```text
for token_base in [0,32,64,96]:
    for ntile in [0,1,2,3]:
        逐 token 重新加载 X 行
        MXE 只计算 V[token, ntile×16 : ntile×16+16]
        写入 32×16 FP32 tile
        收满后沿 token 量化并输出一个 WGT block
```

- 不启用 V 生成阶段的跨 N tile 行复用。
- 每个 V 元素只计算一次。
- 完整 V 输出 16 个 WGT block。
- 最后 token 组只有 3 行有效，其余 29 个位置补零。
- 验证报告应记录 X 行加载次数和 V 生成周期，区分功能正确性与性能开销。

## 8. 主存与权重缓存协议

### 8.1 ACT 主存

- 顶层只发写事务，testbench 按真实地址写入主存模型。
- 后续必须按地址读回并进入 MXE activation 行 Buffer。
- 主存模型应增加 written bitmap，未初始化读必须报错。
- 完整矩阵内不得出现非预期重复地址。
- 禁止用 `(row,kblock)` 字典直接送数绕过地址路径。

### 8.2 K/V 权重缓存

- 每次写一个完整 16-lane block。
- 写 bank 必须不同于当前计算读 bank。
- 同 bank 同拍读写为非法。
- 动态 K/V 与静态权重预取必须仲裁。
- 新权重写完后只能在合法行边界或完全 drain 后切换读 bank。
- `weight_cache_rd_base` 在行内包括气泡期间保持不变。
- `wgt_base` 分配不得与当前仍使用的静态权重区域重叠。

## 9. 分阶段执行计划

### 阶段 0：基线与接口冻结

1. 记录 `mxfp8_mxe`、v2 量化器和顶层工程的 Git 基线。
2. 保留现有独立验收报告和证据，不回滚历史修改。
3. 冻结四种模式、接口、地址、坐标、信用和 bank 协议。
4. 明确上次 V5 缺少 MXE 投影直连是本顶层必须关闭的阻断项。

交付：`docs/INTERFACE.md`、`docs/DESIGN.md`、基线提交和审查表。

### 阶段 1：顶层旁路集成

1. 实例化未修改的 MXE。
2. 建立 MXE 输出坐标跟踪。
3. 实现 BYPASS 数据通路和输出寄存。
4. 实现 busy/done、在途计数和模式锁存。
5. 完成 S、Y、H、Z 类 FP32 旁路单元测试。

交付：顶层框架、BYPASS RTL、单元测试。

### 阶段 2：量化器直连与路由

1. 将 MXE FP32 输出直接连接 v2 量化器。
2. 实现 ACT/K/V 三种量化模式。
3. 接入 ACT 主存写和 WGT 权重缓存写。
4. 实现信用预留、静态/动态 WGT 写仲裁和 bank 冲突检查。
5. 完成各模式独立矩阵测试。

交付：完整顶层 RTL、路由测试和 lint 日志。

### 阶段 3：完整 QKᵀ 联调

实际执行：

```text
X×Wq → MXE FP32 Q → QUANT_ACT → 主存写/读 ───────┐
                                                  ├→ MXE QKᵀ → BYPASS FP32 S
X×Wk → MXE FP32 K → QUANT_K → 权重 bank 切换 ────┘
```

规模：X 99×64，Q/K 99×64，QKᵀ 99×99。  
必须覆盖 198 个 Q ACT、14 个 K WGT、7 个 token N tile、最后 3 token 和 FP32 Softmax 前的旁路输出。

### 阶段 4：完整 PV 与 A 量化联调

实际执行：

```text
X×Wv → MXE FP32 V → QUANT_V → 权重 bank 切换 ────┐
                                                  ├→ MXE PV → QUANT_ACT → 主存
Softmax P FP32 → 量化/主存读回 activation Buffer ┘
```

规模：V 99×64，P 99×99，PV/A 99×64。  
必须覆盖 16 个 V WGT、396 个 P ACT、198 个 A ACT 和最后 3 token。P 可由位精确 Softmax 模型提供，V 必须由真实 MXE 投影产生。

### 阶段 5：旁路、压力和回归

1. 对 S/Y/H/Z 类输出做 BYPASS 定向和随机测试。
2. 在真实 MXE 输出延迟下随机拉伸 ACT/WGT ready，验证信用耗尽和恢复。
3. 连续切换 BYPASS→ACT→K→V→BYPASS，不清空存储，检查交叉污染。
4. 重跑 v2 量化器 12/12、现有存储回环 2/2 和原 MXE 32/32。
5. 复核 V7 历史模型精度；若数值规则改变，重新运行完整模型评测。

### 阶段 6：独立验收

执行者提交自测报告后，由独立验收者：

- 检查 RTL 连线和源码证据，确认不是软件向量代替投影。
- 检查测试覆盖、XML、日志、随机种子和 Git diff。
- 独立复跑关键测试和地址/协议审计。
- 关闭上次 V5 直连缺口后才能给出前端通过结论。

## 10. 完整仿真验证计划

### 10.1 V0：静态审查与 lint

检查：

- MXE 与量化器为真实例化连接。
- BYPASS 不经过量化/反量化。
- 四种模式互斥，忙碌时配置稳定。
- ACT/K/V 缓存规模未退回旧 8 KiB 共享 Buffer。
- ACT 地址、WGT 地址和 bank 协议正确。
- 输出信用覆盖 MXE 全部在途结果。
- 无多驱动、锁存器和未解释的新增阻断 lint。

通过条件：审查项全部关闭。

### 10.2 V1：MXE 与量化器原有数值回归

- 复跑量化数值定向和随机 block。
- 确认量化核心相对 v2 无未批准修改。
- 确认 MXE 核心相对基线无未批准修改。
- 比较数据、scale 和 FP32 位型，不使用宽松误差门限。

通过条件：0 失配。

### 10.3 V2：BYPASS 功能

对 S/Y/H/Z 类输出至少覆盖：

- 正负数、零、次正规、饱和边界和特殊值策略。
- 单行、多行、尾行和全部 16 lane。
- 连续输出和输出气泡。
- ready 停顿下数据、坐标和 valid 稳定。
- BYPASS 期间 `act_valid_out=0`、`wgt_valid_out=0`，无存储写。

通过条件：FP32 位型和坐标 0 失配，量化写次数为 0。

### 10.4 V3：真实 MXE→QUANT_ACT

至少执行：

- `X×Wq→Q`：99×64，198 ACT。
- `P×V→A`：99×64，198 ACT。

检查：

- MXE 输出直接驱动量化器。
- Q/A 数据、scale、全局地址和 last 逐位一致。
- 主存写后按地址读回，未初始化读为 0。
- 真实输出延迟下信用无下溢、FIFO 无覆盖。

### 10.5 V4：真实 MXE→QUANT_K／QUANT_V

K：

- `X×Wk→K` 完整 99×64。
- 14 WGT，逻辑转置、7 N tile、最后 3 lane。
- 写 inactive bank，地址和 bank 全部正确。

V：

- `X×Wv→V` 完整 99×64。
- 16 WGT，4 token K block×4 N tile。
- 末尾 29 个补零位置正确。
- N-tile 调度不使用跨 N tile 行复用，每个 V 元素只计算一次。

### 10.6 V5：完整 QKᵀ 真实链路

必须通过真实投影和存储回环产生完整 99×99 S：

- 198 Q ACT＋14 K WGT。
- Q 主存写/读，K inactive bank 写和切换。
- QKᵀ 使用 BYPASS 输出 FP32。
- 9,801 个 FP32 输出与位精确模型逐位一致。
- 禁止预生成 Q/K FP32 直接注入量化器作为通过证据。

### 10.7 V6：完整 PV 与 A 量化真实链路

- V 必须由 `X×Wv` 的真实 MXE 投影生成。
- P 可由 Softmax 位精确模型生成，但必须真实量化、写主存并读回。
- 完整 PV 为 99×64，6,336 个 FP32 中间输出与模型一致。
- PV 输出继续经 QUANT_ACT 形成 198 个 A block，数据、scale、地址逐位一致。
- 16 V WGT、396 P ACT、198 A ACT 数量全部正确。

### 10.8 V7：模式切换、信用和异常压力

至少覆盖：

- BYPASS→ACT→K→V→BYPASS 连续切换。
- ACT/WGT ready 随机停顿和长停顿。
- 信用为 0 时调度器停止发射，恢复后无丢失、重复或乱序。
- 同 bank 读写冲突、非法地址、忙时改模式、坐标失配能被预防或报错。
- 输出 stall 时数据、scale、地址、bank、坐标和 last 保持稳定。
- 主存/WGT 写 outstanding 全部完成后才 done。

### 10.9 V8：原有回归

必须重新执行：

- v2 量化器单元/矩阵：12/12。
- 现有 QK/PV 存储回环：2/2。
- 原 MXE：9/9。
- 基线/修改版等价：5/5。
- 权重缓存 K256/N64：9/9。
- 权重缓存 K160/N48：9/9。

通过条件：全部 0 failure、0 error。

### 10.10 V9：模型级精度边界

- 若顶层只连接既有 MXE 和量化器且数值逐位不变，可复核历史 V7 证据，结论最多为 `PASS_FRONTEND_ONLY`。
- 若量化规则、有效数据或模型计算改变，必须重跑约定评测集，Top-1 相对浮点基线下降不超过 2 个百分点才能声明模型精度通过。
- 模型精度历史证据不能抵消任何顶层直连、旁路或协议失败。

## 11. 验收闸门

只有同时满足以下条件，才能声明“mxfp2mxfp_mxe 前端验证完成”：

- V0～V8 全部执行，0 failure、0 error。
- BYPASS 的 FP32 位型完全不变，量化写次数为 0。
- Q/K/V 由真实 MXE 投影产生并直接连接量化器。
- 完整 99 行 QKᵀ 和 PV 通过，最终输出逐位一致。
- PV 输出 A 的 ACT 量化、主存地址和写后读路径通过。
- ACT/WGT 数据、scale、地址、bank、数量和尾块全部正确。
- 真实 MXE 输出延迟下，信用、停顿和模式切换无数据覆盖或丢失。
- v2 量化器 12/12、现有回环 2/2、原 MXE 32/32 保持通过。
- 原始日志、XML、随机种子、Git 提交和报告可追溯。
- 独立验收者确认上次“V5 投影直连缺失”已经关闭。

## 12. 必须输出的验证报告

报告保存为：

```text
mxfp2mxfp_mxe/MXFP2MXFP_MXE_ACCEPTANCE.md
```

至少包含：

1. **任务信息**：执行者、验收者、日期、分支、顶层/MXE/量化器提交。
2. **MXE 算子报告**：输入输出、缓存、参数、时序、未修改证明。
3. **量化器报告**：缓存、数值规则、地址、模式、信用和既有回归。
4. **顶层微架构**：模块图、数据通路、坐标跟踪、模式锁存和输出仲裁。
5. **旁路规则**：KWT-1 各 MXE 输出的模式选择表和真实旁路实现。
6. **接口与地址**：ACT 主存、WGT bank、FP32 旁路和错误处理。
7. **信用与调度**：最大在途数、信用公式、backpressure 和 V 的 N-tile 调度。
8. **V0～V9 结果表**：测试数、通过数、失败数、错误数和证据路径。
9. **完整 QKᵀ 证据**：真实 X×Wq/Wk、198 ACT、14 WGT、9,801 FP32。
10. **完整 PV/A 证据**：真实 X×Wv、16 WGT、396 P ACT、6,336 FP32、198 A ACT。
11. **BYPASS 证据**：S/Y/H/Z 类输出位型、坐标和零量化写。
12. **压力与异常**：信用耗尽、随机停顿、bank 冲突、忙时切换和连续模式切换。
13. **原有回归**：量化器 12/12、回环 2/2、MXE 32/32。
14. **模型精度**：历史证据复核或重新评测结果，明确边界。
15. **问题与修复**：根因、修改提交和修复后重跑。
16. **最终结论**：明确前端、模型精度、完整系统和未运行 DC 的边界。

报告结论只能使用：

```text
PASS：V0～V9 全部通过，包含重新完成的模型精度验收
PASS_FRONTEND_ONLY：V0～V8 通过，V9 仅复核有效历史证据
FAIL：存在未关闭的数值、旁路、地址、协议、直连覆盖或回归问题
```

## 13. 最终交付清单

- `mxfp2mxfp_mxe` 顶层 RTL 和文件列表。
- MXE 输出坐标跟踪、模式控制、信用和输出路由逻辑。
- 真正的 FP32 BYPASS 通路。
- MXE→量化器→主存/权重缓存的直连通路。
- 接口与微架构设计文档。
- 软件位精确参考模型和独立地址/协议审计。
- BYPASS、ACT、K、V、QKᵀ、PV/A 和压力仿真。
- 原始日志、XML、随机种子和向量 manifest。
- v2 量化器及原 MXE 全部回归结果。
- `mxfp2mxfp_mxe/MXFP2MXFP_MXE_ACCEPTANCE.md`。
- 可追溯的 Git 提交和独立验收记录。
