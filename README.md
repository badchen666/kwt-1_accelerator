# KWT-1 Accelerator

KWT-1关键词识别加速器工程。当前阶段提供已验收的浮点参考、硬件边界、参数导出和数值比较工具，作为后续数值模型与RTL实现的基线。

P0-1至P0-6已通过：固定验证集4445条，Top-1 **97.907762%（4352/4445）**；12层拆分与独立参数重放一致；1024条训练样本标定完成。尚未冻结整数/MXFP格式、累加规则、矩阵核或SRAM布局。

## 快速复现

Windows x64、Python 3.9。在仓库根目录运行：

```powershell
git clone https://github.com/badchen666/kwt-1_accelerator.git
cd kwt-1_accelerator
./software/bootstrap.ps1 -Python python
./software/run_acceptance.ps1
```

默认安装锁定依赖并运行48条、覆盖12类的smoke：检查严格恢复、98×40 MFCC、99×64完整编码器边界、拆分重连和全部12层参数重放。仓库携带44条真实WAV，另4条静音在运行时生成，无需先下载完整数据。

完整验证和1024条训练标定：

```powershell
./software/run_acceptance.ps1 -Stage all
```

首次运行会下载约2.43GB官方原包，校验固定SHA-256后仅恢复冻结验证/标定成员。测试划分不用于调参。数据和生成的FP32参数、张量不进入Git。

## 目录

| 路径 | 内容 |
|---|---|
| `software/kwt/` | 参考封装、参数重放、标定、比较器、数据恢复与验收 |
| `software/artifacts/manifests/` | 成员、标签、顺序、文件/PCM哈希和原始枚举 |
| `software/artifacts/*.json` | 已验收统计摘要、准确率与加载检查记录 |
| `third_party/keyword-transformer/` | 固定提交的52个运行时源码及原始权重、配置与许可 |
| `tests/fixtures/` | 最小smoke音频及原始许可、来源说明 |
| `provenance/` | 权重及完整数据原包的哈希和下载地址 |
| `docs/` | 前置要求、验收报告及执行前快照 |

详细接口和恢复命令见 [software/README.md](software/README.md)，实测证据见 [验收报告](docs/软件模型前置工作验收报告.md)。第三方来源见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。本地冷归档与清理范围见 [archives/README.md](archives/README.md)。
