# ExportDrift 实测性能记录

所有数据均在本机实际执行测得，不包含估算值。

## 测试环境

- 编译器：`moonc v1.0.0-rc1+3c0520448 (2026-11-26)`
- 运行时：`Node.js v24.21.0`（Windows x64）
- 构建模式：`moon build --target js --release --deny-warn`

## 第一阶段（0.2.0）：批量目录巡检实测

### 场景：500 文件多层嵌套目录混合故障巡检

- **目录构成**：10 个地区目录 × 25 个日期子目录，共 500 个真实 CSV 文件
  - 485 个正常/别名 CSV 文件（交替使用标准列名与中文别名）
  - 5 个缺列不兼容 CSV 文件
  - 5 个未闭合引号损坏 CSV 文件
  - 5 个非法 UTF-8 字节序列 CSV 文件
- **命令**：`node _build/js/release/build/cmd/exportdrift/exportdrift.js batch examples/payments-contract.json <tmp_dir> --json`
- **实测结果**：
  - 端到端总耗时（含 Node.js 子进程启动、目录遍历、500 次表头读取校验与完整 JSON 输出）：**307.9 ms**
  - 吞吐量：**1,624.2 files/sec**
  - 返回退出码：`1`（符合存在异常文件的预期）
  - 汇总核对：`compatible=485, incompatible=5, parse_errors=5, read_errors=5, cancelled=false, complete=true`
- **验证后处理**：测试临时目录已自动递归删除。

## 第三阶段（0.4.0）：流式 CSV 列重排与标准化输出实测

所有样本均包含 UTF-8 BOM、CRLF、中文别名重排表头、带引号嵌套逗号金额、多行字段与转义双引号、额外列以及缺失的可选 `note` 列。CLI 参数为 `--extra drop --delimiter semicolon --default note=DEFAULT --json`。

| 数据规模 | 输入大小 | 输出大小 | 端到端耗时 | 吞吐量（MiB/s） | 吞吐量（rows/s） | 峰值 Heap | 峰值 RSS | 输出一致性核对 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 200,000 行 | 10.80 MiB | 7.25 MiB | 269.0 ms | 40.13 MiB/s | 743,370 rows/s | 15.94 MiB | 79.49 MiB | 重新解析 200,001 行，表头与首尾行全一致 |
| 1,000,000 行 | 53.98 MiB | 36.23 MiB | 906.5 ms | 59.55 MiB/s | 1,103,096 rows/s | 18.80 MiB | 112.23 MiB | 流式重扫 1,000,001 行，规范表头与行数全一致 |

- **内存扩展性观察**：输入规模放大 5 倍（10.80 MiB → 53.98 MiB）后，Node.js 堆峰值仅由 15.94 MiB 增至 18.80 MiB，验证了 64 KiB 流式读取与增量分块写出避免了整文件载入内存。
- **验证后处理**：所有大型临时 CSV 样本及输出目录在测试完成后已自动删除。

## 0.6.0 专项加固后性能与内存回归实测

在完成 0.6.0 五项安全加固（默认零匹配保护、目录扫描错误隔离、v2 报告指纹绑定、差异分析健全性及严格 CLI 参数校验）后，于同一套工具链环境重新执行 release 构建实测，并通过全量流式重解析校验每一行输出的数据完整性：

| 场景 | 规模 | 输入 / 输出大小 | 端到端耗时 | 吞吐量 | 进程峰值 RSS | 完整性核对 |
| --- | --- | --- | --- | --- | --- | --- |
| 流式 `normalize`（BOM+CRLF+别名+引号+转分号+默认值） | 200,000 行 | 8.01 MiB → 6.87 MiB | 257 ms | 777,888 rows/s（31.16 MiB/s） | 78.95 MiB | 流式重解析 200,001 行，表头与首尾行全一致 |
| 流式 `normalize`（同上） | 1,000,000 行 | 40.05 MiB → 34.33 MiB | 721 ms | 1,387,157 rows/s（55.56 MiB/s） | 111.94 MiB | 流式重解析 1,000,001 行，表头与首尾行全一致 |
| `batch --strict --json`（10 分片混合正常/缺列/坏引号/坏 UTF-8） | 500 文件 | 490 兼容 + 10 异常 | 301 ms | 1,663 files/s | 62.10 MiB | 退出码 1，`scan_errors=0, complete=true` |

- **结论**：0.6.0 新增校验与报告绑定机制未引入任何可观测的性能或峰值内存退化；所有临时目录与大文件样本在验证结束后已立即彻底清理。

## 0.7.3 补充实测：`scan`、`CsvReorderer` 与加固后 `normalize --out`

在为 `CsvNormalizer` 补充表头/记录字节上限计费与 `closed` 守卫后，于同一台机器（`moonc v1.0.0-rc1+3c0520448`、`Node.js v24.21.0`、`moon build --target js --release --deny-warn`）实测补齐了 `scan` 与位置参数无损重排（`CsvReorderer`）基线，并复核了 `normalize --out` 吞吐与内存：

| 场景 | 规模 | 输入 / 输出大小 | 端到端耗时 | 吞吐量 | 峰值 RSS | 一致性核对 |
| --- | --- | --- | --- | --- | --- | --- |
| `scan --failures-only --json`（10 目录混合） | 500 文件 | 490 兼容 + 5 漂移 + 5 损坏 | 290.1 ms | 1,723 files/s | 54.65 MiB | 退出码 `2`，仅列出 10 条异常 |
| `batch --strict --json`（同上 500 文件） | 500 文件 | 490 兼容 + 5 漂移 + 5 损坏 | 311.2 ms | 1,607 files/s | 64.87 MiB | 退出码 `1`，`scan_errors=0, complete=true` |
| 流式 `normalize --out`（BOM+CRLF+别名+引号+转分号+默认值） | 200,000 行 | 6.74 MiB → 6.93 MiB | 238.7 ms | 837,882 rows/s（28.23 MiB/s） | 66.80 MiB | 200,001 行与规范表头全一致 |
| 位置参数 `normalize` / `CsvReorderer`（保留额外列+CRLF） | 200,000 行 | 6.74 MiB → 6.36 MiB | 212.1 ms | 942,830 rows/s（31.77 MiB/s） | 66.90 MiB | 200,001 行与无损表头全一致 |
| 流式 `normalize --out`（同上） | 1,000,000 行 | 34.12 MiB → 35.08 MiB | 772.0 ms | 1,295,375 rows/s（44.20 MiB/s） | 83.65 MiB | 1,000,001 行与规范表头全一致 |
| 位置参数 `normalize` / `CsvReorderer`（同上） | 1,000,000 行 | 34.12 MiB → 32.21 MiB | 741.3 ms | 1,348,953 rows/s（46.03 MiB/s） | 116.67 MiB | 1,000,001 行与无损表头全一致 |

- **结论**：`CsvNormalizer` 新增的轻量字节计数和关闭守卫未导致可观测的性能或峰值内存退化（100 万行峰值 RSS 为 83.65 MiB）；测试临时目录与大文件样本在脚本 `finally` 块中已自动彻底删除。

## 0.8.0 可复现基准脚本实测（`scripts/benchmark.mjs`）

从 `0.8.0` 起，所有性能实测均可通过仓库内置的 [scripts/benchmark.mjs](../scripts/benchmark.mjs) 一键复现（自动校验输出表头与行数，并在 `finally` 中自动清理全部临时样本）：

```sh
moon build --target js --release --deny-warn
# CI 双平台自动运行的快速冒烟（200 文件 + 200,000 行）
node scripts/benchmark.mjs --rows 200000 --files 200
# 全规模复现（500 文件 + 1,000,000 行）
node scripts/benchmark.mjs --rows 1000000 --files 500
```

| 档位 | 场景 | 规模 | 端到端耗时 | 吞吐量 | 峰值 RSS |
| --- | --- | --- | --- | --- | --- |
| **CI 冒烟档** | `scan --failures-only --json` | 200 文件 | 142.3 ms | 1,405 files/s | — |
| **CI 冒烟档** | `batch --strict --json` | 200 文件 | 166.1 ms | 1,204 files/s | — |
| **CI 冒烟档** | `normalize --out`（BOM+CRLF+转分号+默认值） | 200,000 行（6.74 → 6.93 MiB） | 225.2 ms | 888,138 rows/s | 66.17 MiB |
| **CI 冒烟档** | 位置参数 `normalize` / `CsvReorderer` | 200,000 行（6.74 → 6.36 MiB） | 216.2 ms | 925,261 rows/s | 66.05 MiB |
| **百万行档** | `scan --failures-only --json` | 500 文件 | 290.4 ms | 1,722 files/s | — |
| **百万行档** | `batch --strict --json` | 500 文件 | 298.6 ms | 1,674 files/s | — |
| **百万行档** | `normalize --out`（同上） | 1,000,000 行（34.12 → 35.08 MiB） | 762.7 ms | 1,311,142 rows/s | 83.36 MiB |
| **百万行档** | 位置参数 `normalize` / `CsvReorderer` | 1,000,000 行（34.12 → 32.21 MiB） | 710.5 ms | 1,407,494 rows/s | 115.96 MiB |
