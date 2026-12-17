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
