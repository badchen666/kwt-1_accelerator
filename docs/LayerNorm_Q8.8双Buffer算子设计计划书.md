# LayerNorm Q8.8 在线统计多上下文算子设计计划书

**配置 ID：`LN64-Q88-ONLINE-D64-4CTX-v2`**  
**状态：N0～N7 已完成验收（2026-11-08）。N6 真实 `AWc ACC65→Q8.8→bias＋X→四 Slot LN→signed MXFP8 Entry→Activation Buffer` 数据流保持 6336 个有效值及 50 个 Entry 逐位一致，Wc／含 LN 排空／含参数预载为 808／880／894 cycles。N7 已对真实 LUT 完整 N6 PPA 顶层完成基线、单 LUT II=8、四 LUT、四 lane 四种统一 SMIC40 DC：基线面积 297434.462598 μm²，四 lane 面积减少 7.9613%，但产生 776 次 Wc 信用停顿，完整 Encoder 模型周期增加约 5.663%；II=8 面积和性能均无收益，四 LUT 增加 2.3881% 面积仅节省 4 cycles。默认继续冻结单 LUT II=1、8 路统计／归一化。四配置 N4／N5／N6 数值及默认 N2～N6、Softmax、6758-cycle Attention 冻结回归均通过；150 MHz setup／hold 无违例，max-transition 余项保留。完整 Encoder 周期 14832 cycles／98.880 μs 为软件模型估算，FFN／GELU／LN2 尚无完整 RTL 实测。详见 `results/LayerNorm_Q88_N4验收报告.md`、`results/LayerNorm_Q88_N5验收报告.md`、`results/LayerNorm_Q88_N6验收报告.md`、`results/LayerNorm_Q88_N7_PPA验收报告.md`**  
**适用范围：KWT-1，99×64 行矩阵，25 个四行组，8 个 Q8.8 元素／cycle**  
**取代范围：此前 E0～E1 及 `LN64-FX16-S11-G13-R10-v1` 的三遍流水、S16.F11 输入和概率 Buffer 行工作区方案均不用于本设计**

---

## 1. 设计目标与边界

1. 接收 N6 已实现的 MXE 输出投影后 `AWc＋bias＋X` Q8.8 残差结果，8 路并行输入，即每拍 `4 行×2 列`。
2. 参考论文图 8，在输入写入 Buffer 的同时计算四行各自的 sum 与 sumsq，不增加独立的统计读取阶段。
3. 使用已经改造好的 S Vector FIFO 的 LN 随机访问模式，物理容量保持 `128 Entry×128 bit`，不增加数据 SRAM 宏。
4. 目标稳态输入间隔为 **32 cycles／四行组**。LN 的内部延迟允许超过 32 cycles，但长期吞吐不能反压持续输出 AWc 的 MXE。
5. 无停顿基线使用 **4 个 32-Entry 行组上下文组成环形 Buffer**，用已有容量覆盖统计／rsqrt 和归一化延迟；双 Buffer 仅保留为允许输入停顿的最小功能模式。
6. γ／β最迟在 AWc 启动前，利用 PV 等有空闲读带宽的窗口预载；AWc 的 bias＋X 流执行期间不得与共享 SRAM 的 32 B/cycle 读端口争用带宽。
7. 本计划包括 Q8.8 LN 算术、四组环形 Buffer 调度和输出接口；N5 已新增独立 signed MXFP8 编码通路，不重写或改变 Softmax 的无符号概率 E4M3 编码器。

### 1.1 与论文及当前系统的符合性审查

| 项目 | 审查结论 | 本计划处理 |
|---|---|---|
| 图 8 输入在线 sum／sumsq | 符合 | 输入写 RAM 同拍完成四行 S／Q，不重读统计数据 |
| 图 8 方差结构 | 符合图 8，但不照搬公式（9）的错误符号 | 使用 `E[X²]−E[X]²`，整数化为 `64Q−S²` |
| 图 8 减均值、rsqrt、γ／β仿射 | 算术结构符合 | `C=(X≪6)−S`，再计算 `C×R×γ＋β` |
| 论文 ε＝10⁻⁸ | 不直接照搬 | 按当前 KWT-1 数值路径采用 10⁻⁶；属于系统数值适配，N1 重新验收 |
| 论文 s 行并行、64h 列 | 资源规模不同 | KWT-1 固定 99×64，以 4 行×2 列／拍、25 组实现 |
| 论文不规定四组环形调度 | 属于本系统新增微架构 | 用现有 128 Entries 覆盖非零统计延迟，论文未提供该时序证明 |
| 当前 RTL 是否已有 AWc＋bias＋X | **N6 已实现并通过真实输入验收** | Wc 使用 ACC65 输出，经 SHIFT=24 直接 RNE 到 Q8.8，与离线 Q8.8 bias／X 相加；四 Slot LN 结果经 signed MXFP8 写入 AB0 Entry 0～49 |
| 当前 S Vector LN 随机端口 | 已实现并通过定向回归 | 复用其 1R1W、128 bit Entry 和一拍同步读，不再改 RAM |
| Q8.8 LN 是否已有精度结论 | **N0／N1 已有全网精度结论，N6 已有真实链路逐位结论** | N1 完整 validation 精度下降满足限制；N6 的 6336 个有效 Y 和 50 个 Entry 与独立整数 golden 零失配 |

因此，本计划是“**论文图 8 的在线统计算术结构＋当前 KWT-1 的四行组环形调度**”，不是对论文硬件规模、ε或延迟的逐字复制。

## 2. 论文公式核查与采用的方差恒等式

论文原公式（9）写成了 `E(G)^2−E(G.*G)`，其符号与 LayerNorm 定义不一致。图 8 下方实际执行的是“平方和减去均值平方”，因此本设计采用数学上正确的公式：

```text
μ   = S / 64
var = Q / 64 − (S / 64)^2
S   = Σx[i]
Q   = Σx[i]^2
```

若直接使用整数输入码 `X[i]`、`S_code=ΣX[i]`、`Q_code=ΣX[i]^2`，则：

```text
D = 64 × Q_code − S_code^2
var = D × 2^-28
```

推导：

```text
X_real = X_code × 2^-8
D / 4096 是以输入码为单位的总体方差
var = (D / 4096) × 2^-16 = D × 2^-28
```

**冻结要求：**

- 直接计算 `D=64Q−S²`，不把 `Q/64`、`S/64` 或均值先舍入到 Q8.8。
- 方差使用总体方差，分母固定为 64，不使用无偏方差。
- `D=0` 是恒定行；跳过 rsqrt，归一化项为 0，输出仅为 β。
- 理论上 `D≥0`；若因位宽或控制错误出现负值，必须报 `ERR_INTERNAL`，禁止静默取绝对值。
- 禁止改成 `Q−S²/64` 后提前截断，也禁止使用论文中符号相反的表达式。

## 3. Q8.8 输入及中间数据格式冻结

### 3.1 命名约定

- `S<W>.F<F>`：W 位有符号补码，F 位小数。
- `U<W>.F<F>`：W 位无符号定点，F 位小数。
- `RNE_S(A,s)`／`RNE_U(A,s)`：右移 s 位并执行最近偶数舍入；有符号数按绝对值决定舍入方向。
- 所有加法、减法、乘法和累加先扩位，只有表中明确的位置允许 RNE 收窄。

### 3.2 冻结表

| 信号 | 格式 | 位宽依据与整数计算合同 |
|---|---|---|
| 输入 X | S16.F8 | 即 Q8.8；范围 `[-128,127.99609375]` |
| 行求和 S | S22.F8 | 64 个 S16 精确累加，16＋6＝22 位 |
| 行均值分子 M | S22.F14 | **直接令 `M_code=S_code`**，表示 `S/64`；无舍入、无除法器 |
| 原始平方和 Q | U37.F16 | 每项 `X²` 为完整 32 位，64 项精确累加需要 37 位 |
| `S²` | U44.F16 | S22 的完整平方，按非负数保存 |
| `64Q` | U43.F16 | Q 左移 6 位，禁止在 37 位容器内回绕 |
| 方差减法中间值 | signed 45 bit | 覆盖 `64Q−S²` 并检查负值和溢出 |
| 方差分子 D | U43.F28 | `D=64Q−S²`；范围检查通过后保存 |
| 加 ε 后的 V | U44.F28 | `V=D+268`；`268=RNE(10⁻⁶×2²⁸)` |
| 去均值 C | S23.F14 | `C_code=(X_code≪6)−S_code`，等价于 `X−S/64` |
| rsqrt R | U18.F11 | `R≈1/sqrt(V)`，最大值 `127.99951171875`；越界显式报错 |
| 归一化乘积 C×R | S41.F25 | 23＋18＝41 位完整乘积 |
| 归一化结果 N | S18.F12 | `N=RNE_S(C×R,13)`；保留理论归一化幅度余量 |
| γ、β | S16.F8 | 与外部 Q8.8 数据统一，离线量化并预载 |
| 仿射乘积 N×γ | S34.F20 | 18＋16＝34 位完整乘积 |
| 仿射累加 A | S35.F20 | `A=N×γ+(β≪12)`，β从 F8 对齐到 F20 |
| 输出 Y | S16.F8 | `Y=RNE_S(A,12)`，返回 Q8.8；越界报 `OUTPUT_RANGE` |
| Block max-abs | U17.F8 | `abs(-128)` 的码值 32768 需要第 17 位 |

硬件 ε 的实际值为：

```text
268 / 2^28 = 0.00000099837779998779296875
```

### 3.3 rsqrt LUT 整数合同（A6／F12 已仿真冻结）

N0 的精确整数 `RNE(sqrt(2^50/V))` 继续保留为高精度对照基线；N4 采用与论文图 8 一致的 LUT 架构，新 golden 合同为 `LN64-Q88-RSQRT-NORM2-LUT-Q17-RNE-v1`。论文没有给出原表格式，以下表项和舍入规则由本项目仿真选定，不声称复现论文原始 ROM。

对非恒定且 `V>0` 的行：

```text
msb       = floor(log2(V_code))
e         = msb − 28
parity    = e & 1
even_e    = e − parity
normalized= V_code << (43−msb)       // 44 bit，最高位位于 bit43
index     = normalized[42:37]         // 6 bit，64 个区间
fraction  = normalized[36:25]         // 12 bit 插值小数
```

两张 U18.F17 表各含 65 个节点：

```text
T0[i] = RNE(2^17 / sqrt(1+i/64))       // x∈[1,2]
T1[i] = RNE(2^17 / sqrt(2×(1+i/64)))   // x∈[2,4]
I     = Tparity[index] + RNE_S((Tparity[index+1]−Tparity[index])×fraction,12)
shift = 6 + even_e/2
R     = shift≥0 ? RNE_U(I,shift) : I<<(−shift)
```

- 两表共 `2×65×18=2340 bit=292.5 B`；第二节点地址使用 **7 bit `index+1`**，禁止 6 bit 回绕。
- 恒定行跳过 LUT，`R=0` 且无错误；非恒定 `V=0`、`R=0` 或 `R>262143` 报 `RSQRT_RANGE`，不得静默饱和。
- 插值和最终右移均执行冻结的 RNE，RTL 不得改成截断。
- N4 的 R／N／Y 与 **LUT golden** 逐位一致；与旧精确 rsqrt 的差值作为精度统计，不再要求 R 逐位相同。
- 前置验证结果：69940 个 RTL 用例零失配、3 cycles／II=1；完整 validation Top-1＝97.7952756%，相对 E0 下降 0.1349831 个百分点。详见 `results/LayerNorm_Q88_RSQRT_LUT验证报告.md`。

### 3.4 为什么不再使用 S16.F11 均值

本方案输入已经是 Q8.8。如果把 `S/64` 先舍入为 Q8.8，再计算 `(X−M)²`，均值舍入会进入所有 64 个交叉项，近常量行尤其敏感。本方案：

- 均值始终保留为 `S22.F14`；
- 方差直接由 `64Q−S²` 精确得到；
- 去均值时使用 `(X≪6)−S`，同样不先舍入均值。

因此新格式不是旧 S16.F11 方案的简单改小数位，而是新的整数数值合同，必须重新建立 golden 和全网回归。

## 4. 四组环形 Buffer 数据组织与地址映射

### 4.1 Entry 数据排布

每个 128 bit Entry 包含 8 个 Q8.8：

```text
bits [15:0]    row0, column 2k
bits [31:16]   row0, column 2k+1
bits [47:32]   row1, column 2k
bits [63:48]   row1, column 2k+1
bits [79:64]   row2, column 2k
bits [95:80]   row2, column 2k+1
bits [111:96]  row3, column 2k
bits [127:112] row3, column 2k+1
```

一个四行组：

```text
4×64×16 bit = 4096 bit = 512 B = 32 Entries
```

### 4.2 地址冻结

| 区域 | S Vector Buffer 地址 | 用途 |
|---|---|---|
| Slot 0 | 0～31 | 行组 `g mod 4 = 0` |
| Slot 1 | 32～63 | 行组 `g mod 4 = 1` |
| Slot 2 | 64～95 | 行组 `g mod 4 = 2` |
| Slot 3 | 96～127 | 行组 `g mod 4 = 3` |

地址公式：

```text
entry_addr = buffer_base + pair_index
buffer_base = group_slot × 32
group_slot  = row_group[1:0]
pair_index  = 0…31，对应列对 0…31
```

四个 Slot 是同一物理 RAM 的逻辑地址分区，不增加宏。双 Buffer 模式等价于只使用 Slot 0／1；只有在统计结果零等待或允许每 32 拍插入停顿时才可采用。

现有 Buffer 是一拍同步读、每拍 1R1W，同地址同拍读写返回旧数据。LN 数据期间不得修改 Softmax 的指针、occupancy、credit 和输出预取状态。

## 5. 四行组计算流程

### 5.1 输入与在线统计：32 cycles

第 0～31 拍：

1. 每拍向当前 Buffer 写一个 Entry。
2. 对每行的两个 X 做精确求和：
   `S[r]+=X0+X1`。
3. 对每行计算两个完整平方并累加：
   `Q[r]+=X0²+X1²`。
4. 最后一拍使用包含本拍输入的累加值锁存 S／Q；随后 `M=S` 直接成立。
5. 第 31 拍后当前组统计输入完成，不需要再从 Buffer 重读求和或平方和。

硬件需要 8 个 16×16 平方乘法位置；是否折叠为分时阵列可在 PPA 阶段比较，但折叠后仍须满足 32-cycle 组输入吞吐。

### 5.2 方差与 rsqrt LUT：和下一组输入并行

对四行分别执行：

```text
D = (Q≪6) − S²
V = D + 268
R = rsqrt_LUT_A6_F12(V)
```

- `D=0`：置 `constant=1、R=0`，跳过 LUT；非恒定行严格按第 3.3 节的两表归一化插值合同执行。
- 已验证的独立 LUT 为三级 II=1 流水：第 0 级前导位检测／归一化／地址生成，第 1 级同步 ROM 读取，第 2 级插值、指数恢复、RNE 和范围检查。
- 方差与 LUT 只使用统计寄存器，不占用 Buffer 读端口。一个共享 LUT 的峰值能力为 1 行／cycle，N4 行调度只要求 **每 8 cycles 接收一行、32 cycles 接收四行**，不得退化为旧长串行整数平方根。
- 四 Slot 基线要求从一组最后一个输入接受到该组四行 R 全部就绪的延迟 **不超过 64 cycles**；LUT 核心延迟为 3 cycles，须另外计入四行请求排队和上下文写回。
- 仿真 ROM 使用冻结的 `.mem` 文件；N4 必须提供等价的可综合 ROM／case 表并核对内容，不能把 `$readmemh` 当作 ASIC 综合交付物。
- 三级版本只证明功能与吞吐，未证明 150 MHz 时序。若 DC 需要拆分插值或可变移位级，允许增加流水级数，但必须保持逐位结果、II 和 64-cycle 上限。
- 若集成后不能达到吞吐或延迟，必须记录 MXE backpressure；不得以独立 LUT 的 II=1 代替系统稳态验证。

### 5.3 归一化与仿射：32 个 Buffer 读取拍

写端口持续接收后续行组；读端口从已经完成统计且 R 已就绪的另一 Slot 按 `pair_index=0…31` 连续读取：

```text
C = (X≪6) − S
N = RNE_S(C×R,13)
A = N×γ + (β≪12)
Y = RNE_S(A,12)
```

- 8 路 II=1 流水，RAM 一拍读延迟由地址预取和 valid 延迟寄存器补偿。
- 写口可能正在接收其他组，因此**本计划不做 Y 原位写回**；Y 直接流式输出。
- γ／β按列对寻址，四行共享同一组列参数。
- 无效行由 `row_valid` 屏蔽统计、归一化和 max-abs；第 24 组 `row_valid=4'b0111`。
- 输出携带 `row_group、pair_index、row_valid、last`，阻塞时 valid、数据和 metadata 必须保持稳定。

### 5.4 为什么无停顿基线必须使用四 Slot

设组 g 的输入窗口为 `[0,32)`，其最后一个输入在约第 31 拍被接受，统计／rsqrt 额外延迟为 L，归一化需要 32 个读取拍：

```text
最早读取完成时间 ≈ 32 + L + 32 = 64 + L
```

不同上下文数量允许的最大 L 为：

| 行组上下文 | 同一 Slot 被组 g+N 重用的起点 | 无覆盖条件 | 结论 |
|---|---:|---|---|
| 2 Slot | 64 | `64＋L≤64 → L≤0` | 非零统计延迟下必须停顿，不能承诺 32-cycle Group II |
| 3 Slot | 96 | `64＋L≤96 → L≤32` | 可覆盖较短统计延迟，但抗输出抖动余量较小 |
| 4 Slot | 128 | `64＋L≤128 → L≤64` | 本计划基线，完整利用现有 128 Entries |

因此 v1 的“第 32～63 拍计算 R 并同时读完同一组”的时序不成立，v2 予以废除。四 Slot 的典型推进为：

| 周期窗口 | 写端口 | 统计／rsqrt | 读端口 |
|---|---|---|---|
| 0～31 | 组 g 写 Slot g%4 | 组 g 输入 S／Q | 更早且 R 已就绪的组 |
| 32～63 | 组 g+1 写下一 Slot | 组 g 方差／R；组 g+1 输入 S／Q | 按 R-ready 顺序读取更早组 |
| 64～95 | 组 g+2 写下一 Slot | 多组流水推进 | 保持 work-conserving |
| 96～127 | 组 g+3 写下一 Slot | 多组流水推进 | 保持 work-conserving |
| 128 起 | 组 g+4 才能重用组 g 的 Slot | 组 g 必须已完成 Buffer 读取 | 防止覆盖 |

**释放条件分开定义：**Slot 在最后一个 X 读取命令被接受且读数据已进入不可丢失的输出流水后即可释放；统计上下文和组完成标志在全部 Y 被下游接受后释放。输出阻塞会减少可用 Slot 并最终反压输入，任何情况下不得提前覆盖未读完的 Slot。

### 5.5 L＝32 cycles 的具体调度示例

假设输入连续、下游不反压、统计／rsqrt 延迟 `L＝32 cycles`，并暂时忽略归一化输出流水延迟 P。下表描述 Buffer 读写和计算阶段，外部 Y 的有效时间还需加上 P：

| 周期窗口 | 写端口：输入＋在线 S／Q | 统计单元：方差／rsqrt | 读端口：归一化＋仿射 |
|---|---|---|---|
| 0～31 | g0 写 Slot 0 | g0 随输入累计 S／Q | 暂无就绪组 |
| 32～63 | g1 写 Slot 1 | 计算 g0 的 D、V、R | 暂无就绪组 |
| 64～95 | g2 写 Slot 2 | 计算 g1 的 D、V、R | 读取 g0／Slot 0 |
| 96～127 | g3 写 Slot 3 | 计算 g2 的 D、V、R | 读取 g1／Slot 1 |
| 128～159 | g4 写 Slot 0 | 计算 g3 的 D、V、R | 读取 g2／Slot 2 |
| 160～191 | g5 写 Slot 1 | 计算 g4 的 D、V、R | 读取 g3／Slot 3 |
| 192～223 | g6 写 Slot 2 | 计算 g5 的 D、V、R | 读取 g4／Slot 0 |

例如第 64～95 拍同时执行：写 g2、计算 g1 的统计、读取并归一化 g0。Slot 0 在 g0 读完后才可由 g4 重用，不能因地址绕回而自动视为空闲。

该例中：

```text
单组完整延迟 ≈ 32＋L＋32＋P = 64＋L＋P cycles
稳态输入／输出间隔 = 32 cycles／四行组
```

四 Slot 隐藏的是不同组之间的统计和归一化延迟，不是把单组压缩为 32 cycles。`L＝64` 时 g0 在 96～127 拍读取、g4 从第 128 拍开始重用 Slot 0，是允许无停顿调度的边界；`L＞64` 或输出长期阻塞时必须反压。

### 5.6 物理 Bank 与逻辑覆盖检查

现有数据 RAM 由 even／odd 两个 `128×64 bit 1R1W` Bank 组成，分别保存四行的偶数列和奇数列；两个 Bank 每拍共同读写一个 128 bit Entry，**不是按 Slot 分工的乒乓 Bank**。四 Slot 只是两个 Bank 内统一的逻辑地址分区。

因此，写一组、读另一组时，每个物理 Bank 每拍仍只有一读一写，不产生 Bank 端口冲突。例如第 128 拍写 g4／Slot 0、读 g2／Slot 2，even／odd Bank 都分别写地址 0、读地址 64，未超过 1R1W 能力。

N2 必须分别证明“物理端口合法”和“逻辑数据不覆盖”：

1. 每个物理 Bank 每拍最多一个读请求和一个写请求。
2. 写 Slot 必须为 `FREE`；读 Slot 必须为 `READABLE／READING`。
3. 同一 Slot 未读完不得重新分配；正常调度不得依赖同地址读写碰撞行为。
4. 统计使用寄存器，不占 Buffer 读口；Softmax／LN 模式切换仍只能在空闲时进行。
5. LN 读口没有下游 ready，只有在归一化流水及输出接收空间可接受数据时才能发起读取，防止输出丢失。

## 6. 参数、输入和输出接口冻结

### 6.1 参数预载

```text
param_valid / param_ready
param_ln_id[4:0]          # 0…23
param_index[5:0]          # 0…63
param_gamma[15:0]         # S16.F8
param_beta[15:0]          # S16.F8
param_last                 # index=63
```

每层每个 LN 只装载 64 组 γ／β，共 256 B。第一版使用寄存器组或小 RAM，禁止 AWc 期间逐拍从共享 SRAM 读取。

### 6.2 组命令

```text
group_valid / group_ready
group_ln_id[4:0]
group_row_group[4:0]      # 0…24
group_row_valid[3:0]
group_slot[1:0]            # 必须等于group_row_group[1:0]
```

`group_ready` 要求：目标 Buffer 空闲、统计上下文空闲、参数完整、上一组无未处理错误。

### 6.3 复用现有 S Vector LN 端口

```text
ln_mode
ln_wr_valid / ln_wr_ready
ln_wr_addr[6:0]
ln_wr_data[127:0]
ln_rd_valid / ln_rd_ready
ln_rd_addr[6:0]
ln_rd_data_valid
ln_rd_data[127:0]
ln_protocol_error
```

Softmax／LN 模式切换仍必须在 FIFO 空闲时执行。新增 LN 控制器负责地址、统计上下文和输出协议，不再修改 RAM 位宽或深度。

### 6.4 Q8.8 输出流

```text
y_valid / y_ready
y_data[127:0]             # 8×S16.F8
y_row_group[4:0]
y_pair_index[4:0]
y_row_valid[3:0]
y_constant[3:0]
y_block_max_abs[67:0]     # 每个32元素Block完成后有效
y_block_max_valid
y_last                    # pair=31
y_error[3:0]
```

Y 同时可供：

1. Q8.8 残差流保存，供下一次残差加法；
2. 后续 signed MXFP8 量化。

动态 MXFP8 scale 必须等完整 32 元素 Block 的 max-abs。若需要缓存 Y Block，优先复用 LN 阶段空闲的概率双 Buffer；不能借 S Vector 当前写口做原位写回，也不能在 max-abs 未齐时提前确定 scale。

## 7. 存储资源预算

| 资源 | 容量 | 是否新增 |
|---|---:|---|
| S Vector 数据 RAM | 128×128 bit＝2048 B | 否，保持原宏数量 |
| LN 四组环形使用区 | 128×128 bit＝2048 B | 否，是上述 RAM 的地址映射 |
| S Vector metadata | 128×20 bit＝320 B | 否，Softmax 原结构保留；LN 随机模式不写 metadata |
| γ／β | 2×64×16 bit＝256 B | 新增小寄存器组或复用已有参数存储 |
| 四组输入 S／Q 上下文 | 约 `4×4×(22+37)=944 bit` | 新增少量寄存器 |
| 四组 D／V／R／constant 等上下文 | 约 `4×4×(43+44+18+1)=1696 bit`，另加 error／valid 控制位 | 新增少量寄存器 |
| rsqrt LUT ROM | `2×65×18=2340 bit＝292.5 B` | 新增逻辑 ROM，不新增 SRAM 宏 |
| rsqrt 流水寄存器 | 三级 valid／metadata、地址、fraction、指数和相邻表节点 | 新增少量寄存器，N4 统计 |
| signed Y 双 Block Buffer | `2×4×32×16 bit＝512 B` | N5 新增寄存器 Buffer，仅缓存两个量化 Block，不占 S Vector 写口 |
| Y 整组大副本 | 0 | 不做原位写回，不新增 `4×64` 整组输出副本 |

该预算不构成面积签核。8 路平方、C×R、N×γ、LUT 插值乘法、前导位检测和可变移位是主要组合逻辑和寄存器面积来源。

## 8. 错误与范围规则

| 错误码 | 名称 | 触发条件 |
|---:|---|---|
| 0 | OK | 正常 |
| 1 | PROTOCOL | 组号、pair、last、参数数量、模式切换或 Buffer 所有权错误 |
| 2 | INPUT_RANGE | 上游转换到 Q8.8 时越界；本 LN 输入端只接收已合法量化的 X |
| 3 | NORMALIZED_RANGE | N 超出 S18.F12 |
| 4 | OUTPUT_RANGE | Y 超出 S16.F8 |
| 5 | RSQRT_RANGE | 非恒定行 `V=0`、LUT 插值结果非正、`R=0` 或 R 超过 U18.F11 |
| 6 | INTERNAL | `64Q−S²<0`、D／V 溢出、读写冲突或状态保护失败 |

错误必须带 `ln_id、row_group、row_index、pair_index、phase`；出错组不得产生有效完成标志。恒定行不是错误，输出 `Y=RNE_S(β,0)`，即直接输出已量化的 β。

## 9. 分阶段实施计划

### N0：建立 Q8.8 整数 golden 并冻结舍入细节

**状态：PASS（2026-11-07）。4388 行双后端对拍、8204 个 RNE 用例、4104 个 rsqrt 用例均零失配；16 条真实 KWT 输入的 38016 行 LN 通过。**

**工作：**

- 实现 `S、Q、D、V、C、R、N、A、Y` 的纯整数参考模型。
- 固定 rsqrt 最近偶数舍入、所有右移 RNE、恒定行和无效行规则。
- 与高精度浮点逐行对照，并验证 `D/4096` 与精确整数总体方差等价。
- 使用 KWT-1 真实两层 LN 的输入、γ、β生成定向和随机向量。

**验收：**

1. 随机、全零、恒定、单 LSB 偏差、正负极值、近常量和末三行组全部覆盖。
2. `D` 与直接高精度 `64ΣX²−(ΣX)²` 逐位一致。
3. rsqrt 商、根、余数舍入交叉检查 0 失配。
4. 输出格式、异常码和 golden 版本号写入机器可读配置。

### N1：Q8.8 参数与全网精度门禁

**状态：PASS（2026-11-07）。training 为 1014／1024；完整 validation 为 4351／4445＝97.8852643%，相对 E0 下降 0.0449944 个百分点，满足 2.0 个百分点限制。**

**工作：**

- 将 48 组真实 γ／β离线量化为 S16.F8。
- 用新 Q8.8 LN 替换全网对应位置，先 training 子集，再完整 validation。
- 与此前冻结父版本逐阶段比较 Y、logits 和 Top-1。

**验收：**

- 无未解释的 `INPUT_RANGE／NORMALIZED_RANGE／OUTPUT_RANGE／RSQRT_RANGE`。
- 记录参数量化误差、逐元素误差、预测翻转和 Top-1。
- 最终精度下降满足赛题研究生组 2 个百分点的限制；未通过则先调整格式，不能进入 RTL 后才发现问题。

### N2：接入双模式 S Vector Buffer 外壳

**状态：PASS（2026-11-07）。四 Slot 在 L＝1／32／64 时连续输入 idle＝0、max Group II＝32；L＝65 和双 Slot 对照按预期反压；原 Softmax 与 6758-cycle Attention 冻结回归通过。**

**工作：**

- 实现组命令、四 Slot 地址生成、输入 valid 计数和同步读 valid 对齐。
- 只在 FIFO 空闲时切换 `ln_mode`。
- 加入 Slot 所有权、组完成、模式切换和错误保护；分别记录 Slot 释放与统计上下文释放。

**验收：**

- 连续 25 组、末三行、随机输入气泡和随机输出反压。
- 每拍 1R1W、四 Slot 环绕、读写完成功能及 Slot 重用保护全部正确。
- 分别注入 L＝1、32、64、65 cycles 的统计延迟：前三种不覆盖数据，L＝65 必须反压而不是覆盖；双 Slot 在 L＞0 时必须产生可观察停顿。
- Softmax 原有单元和完整 Attention 6758-cycle 冻结回归不变。

### N3：实现在线 S／Q 与方差流水

**状态：PASS（2026-11-07）。N0 全量 4388 行／1097 组／35104 Entries 的 S／Q／D／V、constant 和 error 逐位失配为 0；64 组连续输入 idle＝0、max Group II＝32；复位取消、负方差故障注入及原 N2／Softmax／Attention 冻结回归通过。详见 `results/LayerNorm_Q88_N3验收报告.md`。**

**工作：**

- 输入写 Buffer 同拍完成 8 路 S／Q 累加。
- 最后一拍旁路包含本拍数据，避免额外等待或漏加最后一个 Entry。
- 实现 `64Q−S²`、D／V 范围检查和恒定行识别。
- 每行保存统计上下文，和下一组输入并行计算。

**验收：**

- 对 N0 golden 的所有组逐位比较 S、Q、D、V。
- 连续 32 拍输入无漏项、重复项和行串扰。
- 输出反压不会错误更新输入统计；复位取消后不残留组状态。

### N4：实现满足稳态吞吐的 rsqrt LUT 与归一化仿射

**状态：功能、稳态吞吐与 150 MHz setup／hold 时序 PASS（2026-11-07）。可综合 ROM 独立 LUT 69940 例零失配；集成后 1092 组／4368 行／34944 Entries 的 R／N／Y 逐位失配为 0，连续 64 组 idle＝0、max Group II＝32，STAT→R_READY 最大 8 cycles。SMIC40 HVT TT 的 SRAM 宏版总面积为 180205.71 μm²，其中 8 个 RAMTP128X16 宏为 38822.13 μm²；相对行为版总面积下降 34.40%。宏版 setup WNS／TNS＝0／0，最差 hold slack＝0.08 ns，保留 2 条合计 −0.01 ns 的 max-transition 报告项。随机反压、Slot 边界重用及原 N2／N3／Buffer／Softmax／Attention 冻结回归均通过。完整 validation 相对 E0 下降 0.1349831 个百分点。详见 `results/LayerNorm_Q88_N4验收报告.md`、`results/LayerNorm_Q88_N4_SRAM宏面积对比.md`。**

**工作：**

- 复用已验证的三级 II=1 LUT 核心，接入四 Slot 行请求调度，保证单共享单元每 8 cycles 至少接收一行、32 cycles 接收四行。
- 将仿真 `.mem` 转为内容一致的可综合 ROM／case 表，冻结两表各 65×18 bit 和 7 bit 第二节点地址；记录 ROM 哈希。
- 实现 C→N→Y 的 8 路 II=1 流水和 γ／β列寻址，所有舍入严格使用第 3.3 节 LUT golden。
- Slot 地址释放前，将最后读取所需的 S／R／constant／row metadata 复制到归一化流水，禁止提前复用统计寄存器。
- 记录 `RSQRT_BUSY、WAIT_STAT、WAIT_OUTPUT、GROUP_II、STAT_TO_R_READY` 和 LUT 请求排队周期。

**验收：**

1. 独立 LUT 的 69940 个 ROM／倒数／错误码用例保持零失配；集成后的 R、N、Y 与 **LUT golden** 逐位一致，恒定行和无效行正确。与旧精确整数 rsqrt 的差值只作精度统计，不视为 RTL 失配。
2. 每组最后一个输入被接受到该组四行 R 全部就绪不超过 64 cycles；超出时必须反压后续输入，不得覆盖 Slot。
3. 连续正常组稳态输入 Group II＝32 cycles，无持续 MXE backpressure；独立 LUT 的 II=1 不能替代此项系统验证。
4. 输出阻塞期间数据及 metadata 稳定，恢复后无重复和丢失；Slot 边界重用不改变最后一个元素的 S／R。
5. 使用可综合 ROM 重新完成逐位回归和 DC 检查，报告插值乘法、前导位检测、可变移位的时序与面积；未综合前不得宣称 150 MHz 收敛或具体面积收益。
6. 若吞吐或统计延迟未达到，报告实测 stall 和面积对照，不宣称 MXE 延迟完全隐藏。

### N5：signed MXFP8 与残差输出衔接

**状态：PASS（2026-11-07）。signed scale 穷举 32769 项、E4M3 穷举 1638424 项均零失配；1092 组／4368 行／34944 个 Y／2184 个 MXFP8 Entry 的 data、scale、address、last 和 max-abs 全部逐位一致。99 行／50 Entry 定向组、双路独立随机反压、输出稳定性和共同接受检查通过。连续 64 组保持 idle＝0、max Group II＝32；行为版与 SRAM 宏版结果一致。原 N4、共享 Buffer、Softmax S1 和完整 Attention 6758-cycle 冻结回归通过。详见 `results/LayerNorm_Q88_N5验收报告.md`。**

**工作：**

- 通过 `ln_q88_n5_top.sv` 输出同一 Y 的 Q8.8 残差流和量化输入流；只有两路共同接受时 N4 才前进，禁止残差端或量化端单独消费。
- 每 32 元素统计 signed max-abs，`abs(-128)` 使用 17 bit，完整 Block 后选择 103～127 的动态 E8M0 scale；signed E4M3 按绝对值 RNE，零码为 `0x80`。
- 新增经验证的 `2×4×32×16 bit＝512 B` 双 Block Buffer，不修改 S Vector 当前写口，也不修改或复用 Softmax 的无符号概率编码器。
- 每四行组形成 2 个 Entry，地址 `row_group×2+block_index`，99 行共 50 Entries；每 Entry 为四行各 32 个 E4M3 和四个 scale，第二 Block 置 `last`。
- 使用 `gen_ln_q88_n5_vectors.py` 从冻结 N4 Y 生成纯整数 Golden，并与 Softmax 软件编码路径在格式重叠范围完成 4369 项交叉核对。

**验收：**

- data、scale、address、last 和 Q8.8 Y 来源一致，所有正常 Entry 与整数 Golden 零失配。
- 无效行及有效全零 Block 使用项目零码 `0x80` 与 scale 127。
- 随机残差／Activation backpressure 下无 Block 覆盖、重复、丢失或上下文串扰；两路输出阻塞期间 valid、data 和 metadata 保持稳定。
- N5 只验收功能、接口和稳态输入能力；新增量化逻辑的 PPA 由 N7 统一综合，不外推 N4 面积。

### N6：真实 AWc→bias＋X→LN 系统联调

**状态：PASS（2026-11-07）。真实 KWT-1 layer 0、`sample00_down` 输入已跑通 `PV→A 量化→Wc ACC65→Q8.8（SHIFT=24）→bias＋X→四 Slot LN→signed MXFP8→AB0 Entry 0～49`。6336 个有效元素的 ACC65、AWc Q8.8、残差 Q8.8 和 LN Y 及 50 个 Entry 的 data／scale 均与独立整数 golden 零失配。Wc／Wc＋LN 排空／含参数预载分别为 808／880／894 cycles；Wc 发射率 99.009901%，四行组 Entry 完成间隔最大 32 cycles，最大信用占用 8／16，tile drop 和 Wc 信用停顿均为 0。共享 SRAM 每周期读／写峰值 32／0 B，Wc 后 12800 B 读取全部为 X，γ／β／bias 实时读取和其他地址读取均为 0。N4、N5、编码穷举、Softmax S1 和默认 6758-cycle Attention 冻结回归均通过。详见 `results/LayerNorm_Q88_N6验收报告.md`。**

**工作：**

- 接入输出投影的 8 路 Q8.8 残差流。
- γ／β最迟在 AWc 启动前，利用 PV 等有空闲读带宽的窗口装载；不得在 AWc 的 bias＋X 流期间实时读取。
- 按四行组连接后续 Activation／共享 SRAM 数据流。
- 统计 MXE issue、LN Group II、共享 SRAM 带宽和尾延迟。

**验收：**

- Wc 连续输出时 LN 长期吞吐足够；不以单个空组或短序列代替稳态测试。**实测 25 组、50 Entry 全链路通过，无信用停顿或丢失。**
- 共享 SRAM 读写均不超过 32 B/cycle，AWc 期间无 γ／β实时读流量。**实测读／写峰值 32／0 B/cycle；γ、β、bias 在 Wc 前通过真实 DMA 预载。**
- 与软件 golden 的 99×64 Y 和 50 个 MXFP8 Entry 逐位一致。**6336 个有效元素与 50 个 Entry 全项零失配，末组无效行零码和 scale 127 同时通过。**
- 原 Softmax 与完整 Attention 数值回归保持通过。**默认 Attention 仍为 6758 cycles＝45.053333 μs@150 MHz，冻结 JSON 和 P Entry 一致。**
- 本阶段的 880 cycles 仅为 Wc＋残差＋LN＋Entry 排空窗口，894 cycles 另含参数预载；均不是包含前置 Attention、FFN 和第二次 LN 的完整 Encoder 周期。N5／N6 未做本轮 DC，不得外推 N7 PPA。

### N7：PPA 与最终权衡

**状态：PASS（2026-11-08，PPA 与模型权衡完成；完整 Encoder 周期不是 RTL 实测）。真实 LUT 完整 N6 PPA 顶层在 SMIC40 HVT TT、6.667 ns、8 个 RAMTP128X16 宏的统一条件下，基线／II=8／四 LUT／四 lane 总面积分别为 297434.462598／297528.945786／304537.620370／273754.929508 μm²，setup／hold 均为 0 违例，max-transition 分别保留 2／5／5／2 条报告项。N6 Wc＋LN 排空分别为 880／901／876／1736 cycles；四 lane 出现 776 次信用停顿，II=8 无面积或性能收益，四 LUT 增加 2.3881% 面积仅节省 4 cycles。四 lane 节省 7.9613% 总面积，但完整 Encoder 模型由 14832 cycles 增至 15672 cycles，约增加 5.663%，仅保留为低面积备选。默认冻结单 LUT II=1、8 路统计／归一化。四配置每种均通过 4368 行／34944 Entries 的 N4、34944 Y／2184 Entry 的 N5，以及 6336 个有效值／50 Entry 的真实 N6 独立 Golden；默认 N2～N6、编码穷举、Softmax S1 和 6758-cycle Attention 回归全部通过。完整 Encoder 14832 cycles／98.880 μs 为实测前缀与 N6 加既有 FFN 调度假设的模型估算，不是完整 Encoder RTL 实测。面积细分采用 DC 真实层次；平方累加／方差、归一化／仿射不做无依据拆分，参数寄存器单独实测为 14708.736 μm²，读取 mux 仍含在 stream 层次。详见 `results/LayerNorm_Q88_N7_PPA验收报告.md`、`results/encoder_n7/ppa_summary.json` 和 `results/encoder_n7/summary.json`。**

**工作：**

- 对真实 rsqrt 和完整 LN 做统一 DC，不使用 rsqrt 桩签核。
- 分别报告平方累加、方差、rsqrt、归一化、仿射、参数和 Buffer 控制面积。
- 比较单共享 II=8 rsqrt、更高并行 rsqrt，以及降低平方／归一化 lane 数的方案。

**验收：**

- 150 MHz 时序、面积、完整 Encoder 周期和精度同时报告。
- 任何降面积改动必须重新通过 N0～N6，不能只凭单元面积选择配置。

## 10. 关键风险与回退策略

| 风险 | 影响 | 处理原则 |
|---|---|---|
| 论文公式符号被直接照搬 | 方差为负，结果完全错误 | 固定使用 `64Q−S²`，加入直接方差等价性断言 |
| Q8.8 γ／β或 Y 精度不足 | 全网 Top-1 下降 | N1 先行门禁；必要时只提高参数或输出小数位并重新冻结 |
| `64Q−S²` 位宽不足 | 大方差回绕或负值 | 45 bit 减法中间值、43／44 bit D／V及范围断言 |
| 严格双 Slot 覆盖非零统计延迟 | 归一化尚未读取，输入已覆盖原数据 | 双 Slot 只允许零等待统计或输入停顿；无停顿基线使用四 Slot |
| 四 Slot 的 L＞64 或输出长期阻塞 | 可用上下文耗尽 | 反压新组输入；提高 rsqrt 吞吐／并行度或增加输出缓冲，禁止提前覆盖 |
| 单 rsqrt 服务慢于 8 cycles／行 | 稳态反压 MXE | 提高流水／并行度，或如实接受更大 Group II；不能靠空拍平均值掩盖 |
| 8 路平方和乘法面积较大 | DC 面积超预算 | 比较折叠阵列与吞吐损失，N7 用完整系统收益决定 |
| Y 原位写回与下一组写冲突 | 1R1W 端口冲突、数据覆盖 | 本计划禁止原位写回，Y 直接输出；Block 缓存另行走空闲资源 |
| γ／β实时读取 | AWc 期间 SRAM 带宽不足 | 最迟 AWc 前预载 256 B 参数，运行时只做本地寻址 |
| Buffer 提前释放 | 归一化读到下一组数据 | 最后 X 读取且数据进入安全流水后释放 Slot；全部 Y 接受后才释放统计上下文；随机反压和看门狗验证 |

## 11. 追溯文件

- `acc_doc/Hardware_Accelerator_for_Multi-Head_Attention_and_Position-Wise_Feed-Forward_in_the_Transformer.pdf`：图 8、公式（6）～（9）。
- `acc_doc/images/fig8.png`：输入同步求和、平方和及均值平方相减结构。
- `attention_top/rtl/softmax/softmax_s_vector_fifo.sv`：已验证的 128 Entry、128 bit、LN 随机地址 1R1W 双模式接口。
- `softmax_desgin/sim/tb_softmax_s_vector_ln_buffer.sv`：连续 32 拍、全地址、读旧数据和 Softmax 切回测试。
- `vxe_design/VXE双模式复用清单.md`：历史复用分析；其中旧 S16.F11 和三遍流水不再作为本计划输入合同。
- `vxe_design/rtl/ln_q88_n5_top.sv`：N4 残差／量化共同接受包装层。
- `vxe_design/rtl/ln_q88_signed_block_buffer.sv`、`ln_q88_signed_scale.sv`、`ln_q88_signed_e4m3.sv`、`ln_q88_mxfp8_entry_packer.sv`：N5 signed MXFP8 数据通路。
- `vxe_design/sim/vectors/n5/metadata.json`：Golden 合同、数量及 SHA-256。
