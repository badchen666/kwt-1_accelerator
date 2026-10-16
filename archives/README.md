# 本地历史归档与最小工程

2026-10-16将工作区整理为 `kwt-1_accelerator` 的最小复现工程。Git保留源码、原始权重、固定清单、smoke音频、许可和验收摘要。完整数据、环境、依赖包、导出参数及检查点可恢复或再生。

`archives/local_history/`为本机冷归档，不上传Git：

- `kwt1_prework_20261015/`：上一轮软件证据包、离线依赖包、发布索引和当时的验证记录。
- `research_before_curation_20261016.zip`：前期调研源码、证据、自有MXFP V5快照和调研文档；清理前逐文件校验SHA-256。可重新获取的Git对象、仿真work库及字节码不保留。
- `research_archive_verification.json`：历史源码归档的校验结果与哈希。

旧包保持原样，其路径和脚本反映当时布局，不作为当前执行入口。完整数据原包可按 `provenance/dataset_archive.json` 恢复；旧wheel包解压可恢复当前离线依赖目录。

当前复现以根目录与 `software/README.md` 为准。清理记录见 [清理报告](../docs/最小工程清理报告.md)。历史归档留在原工作机，不随Git克隆传输。
