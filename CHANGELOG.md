# 更新日志

## 0.2.0 (2026-12-17)

### 新增
- **MoonBit 批量巡检 SDK（`batch.mbt`）**：
  - `BatchFilter`：支持扩展名（大小写不敏感）、文件名 Glob、相对路径 Glob（含 `**`）与排除规则，采用无回溯动态规划匹配。
  - `PreparedContract::check_batch` 与 `PreparedContract::recheck_failed`：统一批量检查引擎，支持单文件失败隔离（`Compatible` / `Incompatible` / `ParseError` / `ReadError`）、进度回调（`BatchProgress`）、协作式取消（`CancellationToken`）与确定性 JSON/文本报告（`BatchReport::format_text`）。
  - `extract_failed_paths`：从历史 JSON 批量报告提取失败路径用于定向复检。
- **`batch` CLI 子命令**：
  - 支持递归目录扫描、`--ext`、`--name`、`--exclude-name`、`--path`、`--exclude-path`、`--retry-from`、`--out`（安全暂存发布且拒绝覆盖已有文件）、`--progress` 与 `--json`。
  - 支持 `SIGINT`/`SIGTERM` 取消，取消后返回退出码 `2` 且不发布不完整报告。
- **验证与 CI 增强**：
  - CI 与包验证脚本补充 `moon fmt --check` 及 `wasm-gc` 后端检查、测试和示例运行。
  - 新增架构文档（`docs/architecture.md`）与 500 文件真实目录巡检性能记录（`docs/benchmarks.md`）。

## 0.1.6 (2026-12-16)

- 新增增量表头边界扫描器 `HeaderScanner` 与 `PreparedContract::check_csv`。
- 优化 CLI 分段读取逻辑并在首条完整逻辑记录结束后停止读取。
