# 更新日志

## 0.5.0 (2026-12-17)

### 新增与修复（防误放行加固）
- **统一严格校验策略（`policy.mbt`）**：
  - 新增 `CheckPolicy`（`CheckPolicy::default()` / `CheckPolicy::strict()`）、`ContractParseOptions`、`ContractDiagnostic` 与 `audit_contract_json`，供单文件检查、批量巡检、流式标准化 SDK 与 CLI 共享完全一致的校验语义。
  - 修复全可选且 `allow_extra=true` 契约遇到零匹配表头时静默放行的问题：宽松模式显式记录 `zero_matched_columns` 诊断以兼容已有配置，严格模式（`--strict` / `--no-zero-matches`）直接阻塞拦截。
  - 新增最低匹配字段数（`min_matched_columns` / `--min-matched`）与最低匹配比例（`min_match_ratio` / `--min-match-ratio`）门禁，并在启动前校验阈值合法性。
  - 新增 JSON 契约未知字段与拼写错误检测：默认模式主动拦截疑似已知字段拼写错误（如 `allow_extras`、`delimeter`、`requred`）并给出 `did you mean` 建议；严格模式（`parse_contract_strict` / `--strict` / `--reject-unknown-fields`）拒绝一切未知 JSON 字段及含不可见字符/首尾异常空白的契约名称。
  - 新增疑似分隔符错配启发式检测（`suspected_delimiter_mismatch`）以及未匹配表头中的不可见/零宽/控制字符（`invisible_char_header`）与首尾空白（`edge_whitespace_header`）结构化错误码。
  - 完整保持原有公开 API、JSON 输出与退出码向后兼容。

## 0.4.0 (2026-12-17)

### 新增
- **流式 CSV 解析与标准化 SDK（`normalize.mbt`）**：
  - `CsvStreamParser`：跨任意文本块增量解析完整 RFC 4180 CSV 记录，正确处理 UTF-8 BOM、分块拆开的 CRLF、跨行字段、转义双引号、空字段与嵌套分隔符，并提供精确逻辑记录号与物理行列错误位置。
  - `CsvNormalizer` 与 `PreparedContract::normalize_csv`：将别名转换为规范字段名、按契约声明顺序重排数据列、为缺失可选列填充默认值、支持额外列 `Keep`/`Drop`/`Reject` 策略与逗号/分号/制表符互转、逐行校验字段数并按 64 KiB 分块输出。
- **`normalize` CLI 子命令**：
  - 支持 `--out`（默认禁止覆盖已有文件，同目录独占暂存并 `fsync` 后原子发布，失败或取消零残留）、`--extra keep|drop|reject`、`--delimiter comma|semicolon|tab`、`--default <col=val>`、`--line-ending lf|crlf`、`--bom` 与 `--json`。
  - 通过 200,000 行（10.80 MiB）与 1,000,000 行（53.98 MiB）真实大文件流式实测，峰值堆稳定在 15.94–18.80 MiB（见 `docs/benchmarks.md`）。

## 0.3.0 (2026-12-17)

### 新增
- **契约差异与兼容性分析 SDK（`diff.mbt`）**：
  - 支持 `diff_contracts` / `diff_contract_json`，结构化检测字段增删、顺序变更、可确认重命名（`FieldRenamed`）、不确定重命名候选提示（`RenameCandidate`）、必填/可选转换、别名增删及跨字段别名重绑定（`AliasReassigned`）、以及分隔符/`allow_extra`/`enforce_order` 变化。
  - 明确支持 `ExistingExports`（默认，兼容已有导出）与 `DownstreamConsumer`（兼容既有下游消费者）两种兼容性方向，分级输出 `Compatible` / `ManualReview` / `Breaking` 影响、变更原因与迁移建议。
  - 新增 `PreparedContract::contract()` 只读访问器与确定性 JSON / `ContractDiff::format_text()` 文本输出。
- **`diff` CLI 子命令**：
  - 支持 `--direction existing|downstream`、`--fail-on-review`、`--out` 与 `--json`，存在破坏性契约变更时返回退出码 `1` 以便在 CI 中阻断合入。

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
