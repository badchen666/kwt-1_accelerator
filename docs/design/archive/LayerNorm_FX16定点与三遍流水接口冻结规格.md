# LayerNorm FX16 定点与三遍流水接口冻结规格

**配置 ID：`LN64-FX16-S11-G13-R10-v1`**  
**状态：整数软件 golden、完整网络精度及三遍数值核心 RTL 对拍通过；共享存储／Packer／完整 VXE 联调待完成**  
**适用范围：KWT-1，每个 LN 行宽 64，99 行，25 个四行组，ε＝10⁻⁶**

## 1. 冻结结论

1. LayerNorm 的外部输入、行工作区、γ／β和输出均使用 16 位定点容器，但**不同信号使用不同小数位**，不是全通路统一 Q8.8。
2. 输入／输出冻结为 **S16.F11**，γ／β冻结为 **S16.F13**，归一化结果冻结为 **S16.F12**，倒数平方根冻结为 **U16.F10**。
3. 64 项求和、平方和、归一化乘积和仿射乘加全部扩位计算；舍入前不得截成 16 位。
4. 所有有符号右移舍入使用**按绝对值计算的 Round-to-Nearest-Even（RNE）**，不能使用算术右移直接截断。
5. 输入写 Buffer 时在线计算 `SUM_X／SUM_X2` 和均值；方差修正按每行两拍、每组八拍执行，再做串行 rsqrt。归一化／仿射采用两级 II=1 流水，最终数据遍原位写回 Y 并统计每个 32 元素 Block 的 max-abs，随后由共享 MXFP8 Packer 排空。
6. **动态 scale 不能在完整 Block 的 max-abs 得到之前确定**。因此不能无缓冲地从第一个 Y 元素开始直接 E4M3 编码；本规格复用行 Buffer 保存 Y，不新增 2048 bit 输出副本。
7. 所有范围错误显式报错，禁止静默回绕或未标记的饱和。恒定行跳过 rsqrt，归一化结果为 0，输出仅由 β决定。

## 2. 命名与舍入约定

- `S<W>.F<F>`：W 位有符号二进制补码，F 位小数；整数值为 `code×2^-F`。
- `U<W>.F<F>`：W 位无符号定点，F 位小数。
- `RNE_S(A,s)`：对有符号整数 A 右移 s 位，按绝对值最近舍入，中点取偶数。
- `RNE_U(A,s)`：对无符号整数 A 右移 s 位，最近舍入，中点取偶数。
- 除以 64 等价于右移 6 位；所有中间加法、减法和乘法必须防回绕。

## 3. 定点格式冻结表

| 信号 | 符号 | 格式 | 数值范围 | 说明 |
|---|---|---|---|---|
| LN 输入 X | X | S16.F11 | `[-16, 15.99951171875]` | 分辨率 `2^-11≈0.00048828125` |
| 输入求和 | SUM_X | S22.F11 | 精确覆盖 64 个 X | 16＋6＝22 位 |
| 输入原始平方和 | SUM_X2 | U38.F22 | 非负 | 输入阶段与 SUM_X 同步累加 |
| 行均值 | M | S16.F11 | 与 X 相同 | `M＝RNE_S(SUM_X,6)` |
| 方差修正中间值 | VAR_CORRECT | S40.F22 | 完整覆盖修正项 | 四行串行精确修正，禁止截断交叉项 |
| 去均值 | C | S17.F11 | `[-32, 31.99951171875]` | `C＝X−M`，扩 1 位 |
| 单项平方 | C² | U32.F22 | 非负 | 17 位 C 的完整平方，等价性基准使用 |
| 修正后平方和 | SUM_SQ | U38.F22 | 非负 | 与 `exact_sum(C²)` 逐位一致 |
| 方差＋ε | V | U36.F26 | 非负 | 平方和左移 4 位后舍入，再加 ε码 67 |
| 倒数平方根 | R | U16.F10 | `[0, 63.9990234375]` | 非恒定行必须 `0<R≤65535` |
| 归一化乘积 | C×R | S33.F21 | 有符号 | 17＋16＝33 位 |
| 归一化结果 | N | S16.F12 | `[-8, 7.999755859375]` | `N＝RNE_S(C×R,9)` |
| γ、β | G、B | S16.F13 | `[-4, 3.9998779296875]` | 分辨率 `2^-13≈0.0001220703125` |
| 仿射乘积 | N×G | S32.F25 | 有符号 | 16×16 位完整乘积 |
| 仿射累加 | N×G＋(B≪12) | S33.F25 | 有符号 | B 从 F13 对齐到 F25 |
| LN 输出 Y | Y | S16.F11 | 与 X 相同 | `Y＝RNE_S(affine,14)` |
| Block 最大绝对值 | A | U17.F11 | `[0, 16]` | 绝对值 32768 需要第 17 位 |

### 范围依据

已有 1024 条 training 样本、24 个 LN 阶段的统计表明：

- 输入全局范围：`[-13.6508657336, 13.5673892125]`。
- 输出全局范围：`[-6.1829148926, 6.0145139422]`。
- 方差全局范围：`[0.03924458347, 25.0893348246]`。
- γ范围：`[0.7825412154, 1.4600286484]`。
- β范围：`[-0.1815536022, 0.2534050345]`。
- 48 个参数数组均可无越界转换为 S16.F13；γ／β最大参数量化误差分别约 `6.10352×10⁻⁵`、`6.09383×10⁻⁵`。

这些统计支持位宽选择，但不替代 FX16 全网精度回归。

## 4. 逐行整数数值合同

对每一行 `i＝0…63`，输入码为 `X[i]`，参数码为 `G[i]、B[i]`。

### 4.1 输入在线统计：求和、均值与原始平方和

```text
SUM_X  = exact_sum_i(X[i])                         # S22.F11
SUM_X2 = exact_sum_i(X[i] * X[i])                  # U38.F22
M      = RNE_S(SUM_X, 6)                           # S16.F11
C[i]   = sign_extend(X[i]) - sign_extend(M)         # S17.F11
```

两个统计量与输入写行 Buffer 同步累加，只接受真实握手拍，不重读行 Buffer。使用总体均值，不进行其他近似。

### 4.2 每行两拍方差修正与 rsqrt

```text
SUM_SQ = SUM_X2 - 2*M*SUM_X + 64*M*M               # S40.F22中间计算，结果U38.F22
V0     = RNE_U(SUM_SQ << 4, 6)                     # U36.F26
V      = V0 + 67                                   # U36.F26
```

上式对**已舍入并冻结的 M**是精确恒等式，等价于 `exact_sum_i((X[i]-M)^2)`。不能省略交叉项 `2*M*SUM_X`，也不能简化为 `SUM_X2-64*M²`。每行修正拆成两拍：第一拍计算 `SUM_X2−2*M*SUM_X` 与 `M²`，第二拍加回 `64*M²` 并执行原方差舍入；四行串行共八拍，S40 中间精度不变。21640 行定向、随机、近常量及真实模型向量的修正平方和与最终方差均 0 失配。修正结果为负或超过 38 位时报告 `ERR_INTERNAL`。

`67＝RNE(10⁻⁶×2^26)`，所以硬件 ε 为：

```text
67 / 2^26 = 0.00000099837779998779296875
```

使用总体方差，分母固定为 64，不使用无偏方差。

非恒定行：

```text
D, rem = divmod(2^46, V)
q      = isqrt(D)
r      = D - q*q
R      = RNE(sqrt(2^46 / V)) = q 或 q+1
```

R 的舍入规则与已有 Q24 基线一致：

- `r>q`：向上；
- `r<q`：向下；
- `r＝q`：比较 `4×rem` 与 V；若大于则向上，若等于则取偶数方向。

位宽约束：

- 非恒定且 `V≤16384` 时，R 超出 U16.F10，必须报告 `RSQRT_RANGE`，不得静默饱和。
- 合法非恒定行要求 `V≥16385`，此时 `D<2^32`，商可用 32 位保存，根可用 16 位保存。
- 恒定行定义为所有 `C[i]＝0`：跳过除法和平方根，置 `R＝0、constant＝1`，所有 `N[i]＝0`。

### 4.3 第三遍：归一化与仿射

```text
P_norm[i] = C[i] * R                               # S33.F21
N[i]      = RNE_S(P_norm[i], 9)                    # S16.F12

P_aff[i]  = N[i] * G[i] + (B[i] << 12)             # S33.F25
Y[i]      = RNE_S(P_aff[i], 14)                    # S16.F11
```

硬件将上述计算拆为两级 II=1 流水：第一级完成 `C×R` 与归一化 RNE，第二级完成 `N×G+β`、输出 RNE、max-abs 和原位写回。理想情况下每拍仍接受一个 pair，只增加一级填充延迟；输出阻塞时两级数据及 metadata 必须保持稳定。

恒定行自然退化为：

```text
Y[i] = RNE_S(B[i], 2)
```

即只输出量化后的 β，不依赖 rsqrt。

## 5. 范围与异常冻结规则

| 错误码 | 名称 | 触发条件 | 行为 |
|---:|---|---|---|
| 0 | OK | 无错误 | 正常输出 |
| 1 | PROTOCOL | pair 顺序、last、组号、参数数量或模式切换错误 | 当前组作废，错误粘滞 |
| 2 | INPUT_RANGE | X、G、B 转换后超出各自 16 位范围 | 不启动或终止当前组 |
| 3 | NORMALIZED_RANGE | N 超出 S16.F12 | 当前组输出无效 |
| 4 | OUTPUT_RANGE | Y 超出 S16.F11 | 当前 Block 输出无效 |
| 5 | RSQRT_RANGE | 非恒定行 `V≤16384`，或 R 不在 `1…65535` | 当前组输出无效 |
| 6 | INTERNAL | 累加器、队列或状态保护失败 | 当前组输出无效并上报 |

规则：

1. 任何错误都必须带 `ln_id、row_group、row_index、phase` 信息。
2. 出错后允许排空接口，但对应 Entry 不得被标记为有效计算结果。
3. 无效行由 `row_valid` 排除在 SUM_X、SUM_SQ 和 max-abs 之外。
4. 最后一组只有 3 个有效行，`row_valid＝4'b0111`；无效行量化填充为项目零码 `0x80`，scale 为 127。
5. 有效全零 Block 同样使用项目零码 `0x80` 和 scale 127。

## 6. 四行组与行 Buffer 接口

### 6.1 参数装载接口

参数在一个 LN 阶段开始前装载，25 个四行组共享，不得每行重复加载。

| 信号 | 位宽 | 含义 |
|---|---:|---|
| `param_valid／param_ready` | 1／1 | ready/valid 握手 |
| `param_ln_id` | 5 | 0…23，对应 12 层×2 个 LN |
| `param_index` | 6 | 0…63 |
| `param_gamma` | 16 | S16.F13 |
| `param_beta` | 16 | S16.F13 |
| `param_last` | 1 | `param_index＝63` 时置 1 |

参数未完整装载或 `param_last` 错误时，不得接受计算组。

### 6.2 组命令接口

| 信号 | 位宽 | 含义 |
|---|---:|---|
| `group_valid／group_ready` | 1／1 | 四行组命令握手 |
| `group_ln_id` | 5 | 必须与当前参数 ln_id 一致 |
| `group_row_group` | 5 | 0…24 |
| `group_row_valid` | 4 | 四行有效掩码 |
| `group_dst_bank` | 1 | Activation Buffer 目标 Bank |

`group_ready` 的充分条件：S FIFO 已预留 32 Entries、行 Buffer 已释放、参数有效、上一组无未处理错误。

### 6.3 S FIFO 输入流

沿用现有接口：

```text
s_out_valid／s_out_ready
s_out_data[127:0]        # 4行×2列×S16.F11
s_out_valid_mask[7:0]
s_out_row_group[4:0]
s_out_pair_index[5:0]
s_out_last
```

LN 模式约束：

- 每组 `pair_index＝0…31`，`s_out_last＝(pair_index＝31)`。
- `pair_index[4]＝0` 写 Bank0，`pair_index[4]＝1` 写 Bank1。
- Bank 内偏移为 `pair_index[3:0]`。
- 两个 Bank 合起来构成一个 `4×64` 行工作区。
- 行 Buffer 未释放时，由 S FIFO 缓冲后续输入，不能覆盖当前组。

## 7. 在线统计数值核心接口冻结

### 7.1 行 Buffer 读命令与读数据

当前数值核心内部仅在归一化阶段顺序读取 `pair_index＝0…31`，均值和方差均不再发起 Buffer 重读。共享物理行 Buffer 接入时使用以下读命令：

| 信号 | 位宽 | 含义 |
|---|---:|---|
| `rd_valid／rd_ready` | 1／1 | 读命令握手 |
| `rd_phase` | 2 | 固定为 2＝归一化；0／1 保留但不再使用 |
| `rd_pair_index` | 5 | 0…31 |
| `rd_row_group` | 5 | 当前四行组 |
| `rd_last` | 1 | pair 31 |

读数据：

| 信号 | 位宽 | 含义 |
|---|---:|---|
| `x_valid／x_ready` | 1／1 | 读数据握手 |
| `x_data` | 128 | 8 个 S16.F11 |
| `x_valid_mask` | 8 | 元素有效掩码 |
| `x_phase` | 2 | 固定为 2 |
| `x_pair_index` | 5 | 与读命令一致 |
| `x_last` | 1 | pair 31 |

同步 RAM 的一拍延迟由预取／保持队列吸收；所有 valid 数据在 ready 前必须保持稳定。`VAR_CORRECT／VAR_CORRECT_ADD` 两拍修正只消费输入阶段寄存的 `SUM_X／SUM_X2／M`，不占用 Buffer 读端口。

### 7.2 统计结果接口

均值结果：

```text
mean_valid／mean_ready
mean_data[63:0]          # 4×S16.F11
mean_row_valid[3:0]
mean_row_group[4:0]
```

方差／rsqrt 结果：

```text
stat_valid／stat_ready
stat_rsqrt[63:0]         # 4×U16.F10
stat_constant[3:0]
stat_row_valid[3:0]
stat_row_group[4:0]
```

rsqrt 单元可以在内部串行处理 4 行，但第三遍启动前必须收齐当前组的全部有效行统计结果。

### 7.3 第三遍 Y 原位写回

```text
y_valid／y_ready
y_data[127:0]            # 8×S16.F11
y_valid_mask[7:0]
y_pair_index[4:0]
y_row_group[4:0]
y_last                    # pair 31
```

第三遍每读取一个 X pair，就在同一地址原位写入对应 Y pair。该 X 此后不再使用，因此覆盖是安全的。

每个半行 Block 完成时产生：

```text
block_valid／block_ready
block_row_group[4:0]
block_index              # 0＝Bank0，1＝Bank1
block_max_abs[67:0]      # 4×U17.F11
block_row_valid[3:0]
block_last                # block_index＝1
```

`block_max_abs` 只在 pair 0…15 或 16…31 全部完成后有效。

### 7.4 量化读接口

```text
q_valid／q_ready
q_data[127:0]            # 8×S16.F11
q_pair_index[3:0]        # Block 内 0…15
q_block_index            # 0…1
q_row_group[4:0]
q_max_abs[67:0]          # 整个 Block 保持不变
q_row_valid[3:0]
q_block_last              # q_pair_index＝15
q_group_last              # block 1且q_pair_index＝15
```

Packer 的 MXFP8 行为：

- 每行 64 维对应 2 个 Block；每四行组输出 2 个 Entry。
- `fill_entry＝row_group×2＋block_index`。
- 99 行共 50 个有效 Entry。
- 使用完整 Block 的 max-abs 选择动态 E8M0 scale，元素使用有符号 E4M3 RNE。
- 行 Buffer 只有在最后一个 Entry 被下游接受后才能释放。

## 8. 在线统计与量化时序约束

每个四行组原三个数据阶段均为 `4×64／8＝32 cycles`。优化后只有两个 32 拍数据阶段：

```text
输入写Buffer：32 cycles，同时完成SUM_X、SUM_X2和均值
方差修正：8 cycles，每行两拍、四行串行；随后执行串行rsqrt
归一化／仿射：32个输入拍＋1级填充，两级II=1流水，原位写回Y并统计Block max-abs
```

输入统计只使用真实握手数据，最后一拍用包含本拍的累加值计算均值。输入完成后的行 Buffer 计算读取从 96 cycles 降为 32 cycles／组；相对最初版本每组净节省 56 cycles 和 64 个 Buffer 读取拍，25 组完整 LN 共节省 1400 cycles 和 1600 个读取拍。实测逐位回归的无反压组周期为 44～183 cycles，平均 168.834 cycles；强制反压组周期为 44～200 cycles，平均 182.715 cycles。两组统计均包含提前错误终止，不能当作正常组固定延迟。

动态 scale 引入以下强制顺序：

```text
第三遍 Bank0 完成 → Bank0可量化
第三遍 Bank1 完成 → Bank1可量化
两个Entry均被接受 → 行Buffer释放
```

允许 Bank0 量化与第三遍 Bank1 计算重叠；不增加输出副本时，仍存在最后一个 Block 的量化排空。按 8 路编码估算：

- 不重叠：量化额外 32 cycles／组；
- Bank0 与 Bank1 计算重叠：量化尾部额外 16 cycles／组；
- 量化排空、rsqrt、backpressure 和控制开销另计。

此前“约 2500 cycles／次 LN”的理想估算不再作为接口性能承诺。

## 9. 反压、错误与模式切换

1. 所有 ready/valid 通道在阻塞期间保持 valid、数据和 metadata 稳定。
2. 组内阶段顺序固定为 `LOAD_ONLINE_STATS→VAR_CORRECT→VAR_CORRECT_ADD→RSQRT→PASS2→QUANT→RELEASE`；输入统计只在真实输入握手时更新，PASS2 两级流水在输出阻塞时保持数据及 metadata 稳定。
3. 第三遍 Y 写回和量化读只能在不同 Bank 上重叠，禁止同 Bank 同地址读写竞争。
4. 发生错误后，组内数据可以排空，但必须抑制有效完成标志并保留错误码。
5. Softmax／LayerNorm 切换前，S FIFO、行 Buffer、数值流水、rsqrt、量化与 Packer 必须全部为空，`drain_done＝1` 后才能改变 mode。
6. 复位取消在途组；下一次完整参数装载和组命令重新建立状态，不要求清空数据 RAM。

## 10. 已完成检查与未关闭验收

### 已完成

- 48 个真实 γ／β数组的 S16.F13 范围与量化误差核查。
- 24 个 LN 阶段、1024 条 training 样本的输入／输出／方差范围核对。
- 10010 行整数算术健全性检查：10000 行随机数据和 10 行恒定／小方差边界。
- 其中 10006 行按合同完成，4 行低于非恒定行 rsqrt 支持域，按规格返回 `RSQRT_RANGE`。
- 整数 golden model 的 4106 行 scalar／Numba 交叉检查全部一致；10255 个 RNE 和 4105 个 rsqrt 用例均为 0 失配。
- 48 条全网 smoke 通过，serial／Numba logits 逐位一致，相对父版本 0 个预测翻转。
- 1024 条 training 的 24 阶段逐元素回归通过：共 2433024 行，0 个范围错误；最大绝对误差 0.00768171878，最大行 L1 为 0.11932845561。
- 4445 条 validation 全网回归通过：4349／4445，Top-1 为 97.84026997%；新增 LN 损失 0.0 pp，整网相对 E0 损失 0.08998875 pp，均满足目标门槛。
- 检查脚本和结果位于 `vxe_design/tools/` 与 `vxe_design/results/`；完整报告为 `vxe_design/results/LayerNorm_FX16整数GoldenModel回归报告.md`。
- 数值核心 RTL 完成 151 组逐位对拍：147 个正常组的 4704 个 Y pair 与 4704 个原位读回 pair 全部一致，4 个错误组按合同终止；真实 KWT training／validation 共 96 组包含在内。
- 输入写 Buffer 与在线 `SUM_X／SUM_X2` 已融合，独立均值和方差读取阶段均删除；方差修正按每行两拍、每组八拍执行，21640 行等价性检查为 0 失配。结构上每组节省 56 cycles 和 64 个 Buffer 读取拍，25 组共节省 1400 cycles 和 1600 个读取拍。
- 归一化／仿射已拆成两级 II=1 流水；每行两个 32 元素 Block 的 max-abs 全部一致；2096 次实际反压后的 valid/data/metadata 稳定性检查通过；独立 rsqrt 的 4105 个用例及恒定行旁路通过；RTL lint 为 0 warning、0 error。
- 使用综合专用 rsqrt 桩的局部 DC 已在 SMIC40 HVT、TT 1.10 V 25°C、150 MHz 下收敛：WNS／TNS＝0.00 ns，逻辑级数 76，总 cell area 为 117376.863680（约 0.117377 mm²）。该结果不包含真实精确 rsqrt，不能作为完整 LayerNorm 面积或完整时序验收。
- RTL 验收报告为 `vxe_design/results/LayerNorm_FX16三遍流水RTL逐位对拍验收报告.md`，机器可读摘要为 `vxe_design/results/ln_rtl_acceptance.json`；局部 DC 报告为 `vxe_design/results/LayerNorm流水化局部DC报告.md`。

以上结果关闭了整数软件模型、全网精度和**数值核心＋内部行工作区**的 RTL 数值验收，并关闭了 rsqrt 桩局部核心的 150 MHz 综合检查；不代表共享存储、Packer、完整 VXE 或包含真实 rsqrt 的完整 DC 已通过。

### 尚未关闭

1. 参数化 S FIFO／共享物理行 Buffer 的协议替换及连续组验证。
2. Bank 重叠量化、signed MXFP8 Entry、Entry 地址和 Softmax／LayerNorm 模式切换验证。
3. 完整系统实际性能与共享 SRAM 带宽验收，以及包含真实精确 rsqrt 的完整 DC 面积与时序验收。

## 11. 追溯文件

- `vxe_design/results/ln_fx16_input_parameter_audit.json`
- `vxe_design/results/ln_fx16_contract_sanity.json`
- `_github_upload/kwt-1_accelerator/encoder_hw/LN_SPEC.md`
- `_github_upload/kwt-1_accelerator/docs/history/20261023_encoder_operator_profile_v0/profile.json`
- `attention_top/rtl/softmax/softmax_s_vector_fifo.sv`
- `attention_top/rtl/softmax/softmax_probability_block_buffer.sv`
- `attention_top/rtl/softmax/softmax_mxfp8_entry_packer.sv`
