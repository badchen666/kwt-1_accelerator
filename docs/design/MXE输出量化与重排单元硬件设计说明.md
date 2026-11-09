# MXE 输出量化与重排单元硬件设计说明

## 1. 设计目标

本单元位于 MXE 的 FP32 输出与后续 MXE 的 MXFP8 输入之间，完成三项任务：

1. 收集 MXE 每次输出的 16-lane FP32 结果，恢复后续计算所需的分块顺序。
2. 将 FP32 动态量化为 MXFP8：32 个 E4M3 数据共享一个 E8M0 scale。
3. 按 Q、K、V 在后续矩阵乘中的不同用途，分别写入 activation buffer 或 weight buffer。

同时提供 FP32 旁路。QKᵀ 分数、输出投影和 FFN 等不需要立即量化的结果，可以绕过量化通路，送往 Softmax、残差、LayerNorm 或 GELU。

本设计只描述量化、收集和重排，不改变 MXE 内部乘加结构。

## 2. 在注意力模块中的位置

```text
                         FP32 旁路
                    ┌──────────────────┐
                    │                  │
MXE FP32 输出       │                  ▼
16×FP32/cycle       │             Softmax／残差／LN／GELU
       │            │
       ▼            │
输出收集与重排 buffer │
       │            │
       ▼            │
FP32→MXFP8 量化器 ◀──┘  quant_en
       │
       ├─ Q：activation block，写入 Q buffer
       ├─ K：weight block，逻辑转置后写入 K weight buffer
       └─ V：weight block，写入 V weight buffer
```

后续数据流：

```text
Q_mxfp8、K_mxfp8 → MXE 计算 QKᵀ
P_mxfp8、V_mxfp8 → MXE 计算 PV
```

其中 Softmax 输出的 P 也可以复用本单元的 activation 量化模式。

## 3. 设计依据与基本约束

### 3.1 MXE 输出特性

当前 MXE 每个有效输出拍给出：

```text
data_out[511:0] = 16×FP32
valid_out       = 16 个 lane 同步有效
```

一次输出对应某个 token 行、某个 16 列 tile 的计算结果。当前 MXE 输出端口没有行号、列号和 ready 信号，因此：

- 行号、列号等标签由注意力调度器随 MXE 延迟对齐后提供给本单元。
- 本单元不能依靠 `ready` 直接阻止已经到达的 MXE 输出。
- 调度器必须在启动新的 MXE tile 前检查收集 buffer 的可用空间。

### 3.2 MXFP8 分块原则

MXFP8 的分块方向始终是**下一次矩阵乘的归约维 K**，不是当前 MXE 输出的 16-lane N 方向。

因此不能把一个 16-lane FP32 输出立即压缩成一个 MXFP8 block，必须先收满 32 个归约元素。

### 3.3 三种模式的数据形状

| 模式 | 当前 FP32 矩阵 | 后续矩阵乘 | 后续归约维 | 收集几何 |
| --- | --- | --- | --- | --- |
| Q_ACT | Q：99×64 | QKᵀ | 64 维特征 | 16 行×32 特征 |
| K_WGT | K：99×64 | QKᵀ，使用 Kᵀ | 64 维特征 | 16 token×32 特征 |
| V_WGT | V：99×64 | PV | 99 个 token | 32 token×16 输出通道 |

Q_ACT 和 K_WGT 的收集几何相同，但输出组织不同：

- Q_ACT 输出 16 个独立 activation block，每块 32 个元素、1 个 scale。
- K_WGT 输出 1 个 16-lane weight block，每 lane 32 个元素、各有 1 个 scale。

V_WGT 则按 32 个 token 行和 16 个输出通道组织。

## 4. 顶层接口建议

建议模块逻辑名称为 `mxfp8_output_reformatter`。以下位宽以 16-lane MXE、32 元素 MXFP8 block 为例。

### 4.1 时钟、复位与静态配置

| 信号 | 方向 | 位宽 | 说明 |
| --- | --- | ---: | --- |
| `clk` | 输入 | 1 | 时钟 |
| `rst_n` | 输入 | 1 | 异步低有效复位，与 MXE 保持一致 |
| `cfg_quant_en` | 输入 | 1 | 1：量化；0：FP32 旁路 |
| `cfg_mode[1:0]` | 输入 | 2 | 0：Q_ACT；1：K_WGT；2：V_WGT；3：通用 ACT |
| `cfg_valid_rows[5:0]` | 输入 | 6 | 当前收集块有效行数，范围 1～32 |
| `cfg_valid_lanes[4:0]` | 输入 | 5 | 当前有效 lane 数，范围 1～16 |
| `cfg_dest_base[15:0]` | 输入 | 16 | 输出 buffer 的起始地址或描述符基址 |

配置在一次收集事务期间必须保持稳定。尾部块可以通过 `cfg_valid_rows` 和 `cfg_valid_lanes` 标记有效范围。

### 4.2 MXE 输出输入接口

| 信号 | 方向 | 位宽 | 说明 |
| --- | --- | ---: | --- |
| `mxe_valid_out` | 输入 | 1 | MXE 输出有效 |
| `mxe_data_out[511:0]` | 输入 | 512 | 16×FP32 |
| `tag_row[6:0]` | 输入 | 7 | 当前输出对应的 token 行，范围 0～98 |
| `tag_col_base[6:0]` | 输入 | 7 | 当前 16-lane 输出的起始列 |
| `tag_row_last` | 输入 | 1 | 当前收集组的最后一行 |
| `tag_col_last` | 输入 | 1 | 当前收集组的最后一个 16 列 tile |
| `src_ready` | 输出 | 1 | 告知调度器是否可以启动后续 MXE 输出事务 |

`tag_*` 不是当前 MXE 自带信号，需要由注意力 FSM 产生并与 `valid_out/data_out` 对齐。

`src_ready` 连接调度器，不是直接反压当前 MXE 输出。调度器只有在收集空间和输出信用足够时，才能启动新的计算。

### 4.3 FP32 旁路输出

| 信号 | 方向 | 位宽 | 说明 |
| --- | --- | ---: | --- |
| `fp32_valid_out` | 输出 | 1 | 旁路输出有效 |
| `fp32_data_out[511:0]` | 输出 | 512 | 原始 16×FP32 |
| `fp32_tag_out[15:0]` | 输出 | 16 | 透传行列标签 |
| `fp32_ready_in` | 输入 | 1 | 下游可接收 |

旁路路径也应具备一级或两级 FIFO，避免下游短暂占用影响收集通路。

### 4.4 MXFP8 activation 输出

用于 Q 以及可复用的 P 量化：

| 信号 | 方向 | 位宽 | 说明 |
| --- | --- | ---: | --- |
| `act_valid_out` | 输出 | 1 | activation block 有效 |
| `act_data_out[255:0]` | 输出 | 256 | 32×E4M3 |
| `act_scale_out[7:0]` | 输出 | 8 | 1×E8M0 |
| `act_row_out[6:0]` | 输出 | 7 | 对应 Q/P 的行号 |
| `act_kblock_out[2:0]` | 输出 | 3 | 归约方向 block 编号 |
| `act_last_out` | 输出 | 1 | 当前行最后一个 block |
| `act_ready_in` | 输入 | 1 | activation buffer 可写入 |

### 4.5 MXFP8 weight 输出

用于 K、V：

| 信号 | 方向 | 位宽 | 说明 |
| --- | --- | ---: | --- |
| `wgt_valid_out` | 输出 | 1 | 16-lane weight block 有效 |
| `wgt_data_out[4095:0]` | 输出 | 4096 | 16×32×E4M3 |
| `wgt_scale_out[127:0]` | 输出 | 128 | 16×E8M0 |
| `wgt_ntile_out[2:0]` | 输出 | 3 | 输出列/token tile 编号 |
| `wgt_kblock_out[2:0]` | 输出 | 3 | 归约方向 block 编号 |
| `wgt_last_out` | 输出 | 1 | 当前 tile 最后一个 K block |
| `wgt_ready_in` | 输入 | 1 | weight buffer 可写入 |

### 4.6 状态接口

| 信号 | 方向 | 位宽 | 说明 |
| --- | --- | ---: | --- |
| `busy` | 输出 | 1 | 正在收集、量化或写回 |
| `tile_done` | 输出 | 1 | 一个收集块完成量化写回 |
| `error` | 输出 | 1 | 非法模式、标签越界或事务溢出 |
| `credit_count[3:0]` | 输出 | 4 | 可接受的输出事务信用，供调度器使用 |

## 5. 内部模块划分

```text
输入标签检查／事务控制
          │
          ▼
   双 bank FP32 收集 buffer
          │
          ▼
   操作数重排与尾部补零
          │
          ▼
  16 路 absmax 归约与 scale 生成
          │
          ▼
  分时复用的 FP32→E4M3 编码阵列
          │
          ▼
 ACT/WGT 输出组装与地址生成
```

### 5.1 输入事务控制器

功能：

- 检查 `cfg_mode`、行列标签和有效范围。
- 判断当前输出属于哪个收集 bank。
- 跟踪一个收集组还缺多少个 MXE 输出向量。
- 收集满后启动量化，同时允许另一 bank 继续接收。
- 根据输出写回进度维护信用计数。

建议在启动 MXE 计算前预留输出空间，而不是等 `mxe_valid_out=1` 后才判断。

### 5.2 双 bank FP32 收集 buffer

每个 bank 容纳 512 个 FP32：

```text
512×32 bit = 2048 Byte/bank
双 bank   = 4096 Byte
```

同一块物理存储可支持两种逻辑视图：

```text
Q/K：16 行×32 列×FP32
V  ：32 行×16 列×FP32
```

双 bank 的作用：

- bank 0 量化时，bank 1 收集下一组 MXE 输出。
- 避免量化器序列化编码时阻塞整个 MXE。
- 不需要保存完整的 99×64 FP32 Q/K/V，降低 SRAM 容量。

如果后续需要简化第一版设计，也可以先使用单 bank，但调度器必须等待量化写回后再启动下一组计算。

### 5.3 操作数重排与补零

重排网络不改变数值，只改变读出顺序：

- Q_ACT：按行读取 32 个特征。
- K_WGT：按 token lane 读取 32 个特征，并放入对应 weight lane。
- V_WGT：按输出通道 lane 读取 32 个 token。

尾部规则：

| 情况 | 处理 |
| --- | --- |
| Q 最后只有 3 个有效 token | 只输出 3 个 ACT block，不生成无效行 |
| K 最后只有 3 个有效 token lane | 其余 13 个 weight lane 补零 |
| V 最后一个 K block 只有 3 个有效 token | 其余 29 个归约位置补零 |
| 全零 block | scale 与数据采用既有 MXFP8 数值规范的全零约定 |

无效数据必须在 absmax 之前屏蔽，不能参与 scale 生成。

### 5.4 absmax 与 E8M0 scale 生成

量化每个 32 元素 block 前，先求：

```text
absmax = max(abs(x[0]), ..., abs(x[31]))
```

可复用 16 路归约结构：

- Q_ACT：每次处理一行的 32 个元素。
- K_WGT：每次处理一个 token lane 的 32 个特征。
- V_WGT：每次处理一个输出通道 lane 的 32 个 token。

scale 生成、E4M3 舍入、饱和、次正规数和全零 block 行为必须与现有 MXFP8 软件数值规格完全一致。不能单独定义一套近似规则，否则软件黄金模型与 RTL 将无法逐位一致。

### 5.5 E4M3 编码阵列

为了控制面积，不必实例化 512 个并行编码器。例如采用 32 路编码器：

- 一个 ACT block：32 个元素可在 1 个编码批次完成。
- 一个 16-lane WGT block：分 16 批处理，每批一个 lane。
- 输出组装寄存器收满 16 个 lane 后，再产生完整 `wgt_data_out/wgt_scale_out`。

编码路数可以参数化。若提高编码并行度，需要同步提高 absmax、写回和 buffer 带宽。

### 5.6 输出组装与地址生成

Q_ACT 输出：

```text
Q_buffer[row][kblock] = {scale, 32×E4M3}
```

K_WGT 输出：

```text
K_weight[ntile][kblock] = {16×scale, 16×32×E4M3}
```

逻辑上完成：

```text
Kᵀ[feature, token] = K[token, feature]
```

不需要单独复制一份物理转置矩阵，写地址生成器直接按 weight block 顺序存储即可。

V_WGT 输出：

```text
V_weight[ntile][kblock] = {16×scale, 16×32×E4M3}
```

地址应与 MXE 的 `weight_cache_rd_base + offset` 协议一致。

## 6. Q_ACT 工作模式

### 6.1 目的

将 Q 的 FP32 输出转换为 QKᵀ 的 activation 输入：

```text
Q：99×64
→ 每行 2 个 MXFP8 block
→ 共 198 个有效 ACT block
```

### 6.2 收集顺序

每次收集 16 个 token 行、32 个特征：

```text
Q[row_base : row_base+16,
  32*kblock : 32*kblock+32]
```

一个收集组需要每个 token 的两次 MXE 16-lane 输出：

```text
tag_col_base = 32*kblock
tag_col_base = 32*kblock+16
```

行列循环建议为：

```text
for row_group in 0..6:       # 16 行一组，最后 3 行
    for kblock in 0..1:      # 64 维特征拆成 2 块
        收集 16×32 FP32
        逐行量化为 ACT block
```

### 6.3 量化输出

对每一行独立求一个 scale：

```text
act_data_out  = Q_mxfp8[row, kblock]
act_scale_out = Q_scale[row, kblock]
act_row_out   = row
act_kblock_out= kblock
```

最后一个 row_group 只输出 3 个有效 block。

### 6.4 后续使用

QKᵀ 计算某个 query 行时，依次读取该行的两个 Q block，与 K weight cache 中对应的两个 K block 做流式累加。

## 7. K_WGT 工作模式

### 7.1 目的

将 K 的 FP32 输出转换为 QKᵀ 的 16-lane weight 输入：

```text
K：99×64
Kᵀ：64×99
K_BLOCKS = ceil(64/32) = 2
N_TILES  = ceil(99/16) = 7
```

每个 K weight block 对应：

```text
Kᵀ[32*kblock : 32*kblock+32,
   16*ntile   : 16*ntile+16]
```

在原 K 矩阵中，等价于：

```text
K[16*ntile : 16*ntile+16,
  32*kblock : 32*kblock+32]
```

因此收集几何是 **16 个 token×32 个特征**，不是 32 个 token×16 个特征。

### 7.2 量化输出

收集满 `16×32` 后：

- 每个 token 对应一个 weight lane。
- 每个 lane 对该 token 的 32 个特征求一个 scale。
- 输出一个 `16×32` weight block 和 16 个 scale。

最后一个 token tile 只有 3 个有效 lane，其余 13 个 lane 补零。

### 7.3 缓存地址

若针对 QKᵀ 配置 `K_BLOCKS=2`：

```text
K_weight_addr = ntile*2 + kblock
```

总共写 14 个地址。后续计算时：

```text
weight_cache_rd_base = ntile*2
offset               = 0,1
```

## 8. V_WGT 工作模式

### 8.1 目的

将 V 的 FP32 输出转换为 PV 的 weight 输入：

```text
V：99×64
K 维为 token 维，99 补零到 128
K_BLOCKS = 4
N_TILES  = 4
```

### 8.2 收集顺序

每次收集 32 个 token 行、16 个输出通道：

```text
V[32*kblock : 32*kblock+32,
  16*ntile  : 16*ntile+16]
```

循环建议：

```text
for ntile in 0..3:         # 64 个输出通道
    for kblock in 0..3:    # 99 个 token，最后补零
        收集 32×16 FP32
        每个输出通道 lane 独立量化
```

最后一个 K block 只包含 `V[96:99,:]` 的 3 个有效 token，其余 29 行补零。

### 8.3 量化输出与地址

每个输出通道 lane 对 32 个 token 求一个 scale，输出一个完整 weight block。

```text
V_weight_addr = ntile*4 + kblock
```

总共写 16 个地址。PV 计算时：

```text
weight_cache_rd_base = ntile*4
offset               = 0,1,2,3
```

V 在 PV 阶段被 99 个 P 行复用，因此只需在 V 投影完成后量化、装载一次。

## 9. 三种模式对比

| 项目 | Q_ACT | K_WGT | V_WGT |
| --- | --- | --- | --- |
| 后续用途 | QKᵀ activation | QKᵀ weight | PV weight |
| 原始矩阵 | Q：99×64 | K：99×64 | V：99×64 |
| 收集几何 | 16×32 | 16×32 | 32×16 |
| 每路归约元素 | 一行 32 个特征 | 一个 token 的 32 个特征 | 一个输出通道的 32 个 token |
| 输出 block 数/收集组 | 最多 16 个 ACT block | 1 个 WGT block | 1 个 WGT block |
| scale 数/收集组 | 最多 16 个，逐 block 输出 | 16 个，组成 scale 总线 | 16 个，组成 scale 总线 |
| K_BLOCKS | 2 | 2 | 4 |
| N_TILES | 不用于 Q 存储 | 7 | 4 |
| 尾部处理 | 最后仅 3 行有效 | 最后仅 3 lane 有效 | 最后仅 3 行有效，补 29 行零 |

## 10. 控制状态机

建议主 FSM：

```text
IDLE
  │
  ▼
COLLECT ───────────────┐
  │ 收满一个 FP32 bank │
  ▼                    │
REDUCE_ABSMAX          │
  │                    │
  ▼                    │
ENCODE                 │
  │                    │
  ▼                    │
WRITE_BACK             │
  │                    │
  ├─ 存在下一 bank ────┘
  │
  ▼
IDLE
```

双 bank 工作时，COLLECT 与 REDUCE/ENCODE/WRITE_BACK 可以分别作用于不同 bank。

旁路模式不进入 absmax 和 ENCODE，直接将 FP32 数据与标签送旁路 FIFO。

## 11. 与 MXE 的调度约束

### 11.1 不允许直接反压已经到达的输出

当前 MXE 没有输出 ready。若量化单元忙，MXE 仍可能输出数据。因此必须遵守：

1. 调度器启动 MXE tile 前检查 `src_ready/credit_count`。
2. 收集 buffer 必须能覆盖所有已经发射但尚未返回的 MXE 输出。
3. 不得在 buffer 满时继续启动同类型输出事务。
4. 切换 Q/K/V 模式前，必须等待前一种模式的输出全部 drain。

### 11.2 标签对齐

MXE 输出延迟固定但包含多级流水，调度器应为每个发射事务保存：

```text
row、col_base、mode、row_last、col_last、dest_base
```

在 `valid_out` 到达时弹出对应标签，与 512-bit FP32 数据一起送入本单元。

### 11.3 模式切换

推荐顺序：

```text
完成 Q/K/V 投影
→ drain MXE 输出
→ 完成 FP32 收集与量化
→ 切换 K weight bank／Q buffer 读模式
→ 启动 QKᵀ
```

不能在 Q/K/V 投影输出尚未量化写回时启动依赖这些数据的后续计算。

## 12. 推荐的第一版实现

为了降低控制复杂度，第一版可采用：

- 双 bank、每 bank 512×FP32。
- 32 路 FP32→E4M3 编码器。
- 一个共享 absmax/scale 数据通路，逐 lane 处理 WGT。
- ACT 与 WGT 分口输出。
- 调度器基于信用启动 MXE，不修改 MXE 内部流水。
- Q/K/V 分时复用整个量化器。
- P 后续复用 Q_ACT 的通用 ACT 模式。

该结构的 FP32 收集存储总量约 4 KB，主要新增面积为 FP32 比较、scale 生成、E4M3 编码和控制逻辑。实际面积、时序与功耗需要后续综合确认。

## 13. 验证要求

### 13.1 数值单元验证

- FP32 absmax、scale 和 E4M3 编码与既有软件模型逐位一致。
- 覆盖正数、负数、零、次正规数、饱和边界和全零 block。
- 验证无效行/lane 不参与 absmax。
- 验证舍入和饱和规则不依赖仿真随机性。

### 13.2 三种模式定向验证

| 模式 | 必测内容 |
| --- | --- |
| Q_ACT | 99 行、2 个 K block、最后 3 行、ACT 地址顺序 |
| K_WGT | 逻辑转置、7 个 N tile、最后 3 lane、14 个缓存地址 |
| V_WGT | 4 个 N tile、4 个 K block、末尾 29 行补零、16 个缓存地址 |

### 13.3 集成验证

- Q/K/V 投影→量化→QKᵀ，与 FP32 参考比较。
- Softmax P 量化→V 量化→PV，与 FP32 参考比较。
- 验证连续输出、bank 切换、尾部 flush 和信用耗尽场景。
- 检查 MXE 输出不会在 buffer 满时丢失。
- 最终评估完整 KWT-1 Top-1，而不能只验证单个矩阵的数值误差。

## 14. 结论

本单元的核心不是单纯的 FP32 位宽压缩，而是：

> **按照下一次矩阵乘的归约方向收集 32 个元素，生成正确的 MXFP8 block，并以 activation 或 16-lane weight 的形式写回。**

Q_ACT 与 K_WGT 复用 `16×32` 收集结构，V_WGT 使用 `32×16` 收集结构；三种模式共享 absmax、scale 和 E4M3 编码数据通路。配合双 bank 和发射信用控制，即可在不修改 MXE 核心的情况下，将 FP32 输出安全地接回 MXFP8 矩阵计算链路。
