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
