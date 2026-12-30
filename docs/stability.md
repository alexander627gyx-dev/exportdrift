# ExportDrift API / CLI 稳定性策略与 1.0 演进计划

本文档明确 ExportDrift 在 `0.8.x` 向 `1.0.0` 演进过程中的公开接口承诺、CLI 推荐主入口与轻量兼容入口定位、退出码契约及弃用规则。

---

## 1. CLI 入口收敛与推荐矩阵

为避免不同使用习惯的调用方产生认知负担，CLI 命令按「推荐主入口」与「轻量/专用途入口」划分，两者在 `0.8.x` 及 `1.0.0` 中均保持兼容：

| 场景 | 推荐主入口 | 轻量 / 专用途入口 | 选型依据 |
| --- | --- | --- | --- |
| 目录巡检 | `batch` | `scan` | 生产 ETL、CI 门禁、严格策略、空目录保护、筛选与断点重试请用 `batch`；仅需轻量递归摘要与 `--failures-only` 且希望读取错误返回退出码 `2` 时可用 `scan` |
| 契约差异 | `diff` | `diff --both` | 常规升级评审、重命名识别、迁移建议与 `--fail-on-review` 请用 `diff`；仅需双向规范绑定布尔结论（向后不兼容返回 `1`、仅向前不兼容返回 `0`）时可用 `diff --both` |
| 列重排 / 标准化 | `normalize --out` | `normalize <c> <in> <out>` | 需要控制分隔符、行尾、BOM、额外列策略、缺失列默认值、`--strict` 或 JSON 统计时请用 `normalize --out`；仅需保留所有额外列并以 CRLF 无损重排表头列序时可用位置参数形式 |
| 单文件契约 / 可视化演示 | `snapshot` / `check` / `demo --html` | — | `check`、`batch`、`diff` 均原生支持 `--html <file>` 导出离线可视化报告；`demo --html` 一键生成全流程实时演示页 |

---

## 2. 拟在 `1.0.0` 冻结的核心稳定面

以下公开接口自 `0.8.0` 起进入预冻结状态，在未发生主版本升级前不进行破坏性变更：

### 2.1 核心 MoonBit 库（根包 `alexander627gyx-dev/exportdrift`，`+js+wasm-gc`）
- **表头解析与流式边界**：`Delimiter`、`HeaderError`、`parse_header`、`header_length`、`HeaderScanner`
- **契约解析与索引**：`Contract`、`Column`、`ContractError`、`ContractParseOptions`、`PreparedContract`（`parse` / `parse_strict` / `parse_with_options` / `fingerprint` / `check_header` / `check_csv` / `check_header_with_policy` / `check_csv_with_policy`）
- **检查报告与严格策略**：`Binding`、`Issue`、`Report`、`CheckPolicy`、`PolicyError`、`ContractDiagnostic`、`audit_contract_json`
- **批量检查与重试绑定**：`BatchFilter`、`BatchOptions`、`BatchMetadata`、`BatchStatus`、`ScanError`、`BatchSummary`、`BatchReport`、`CancellationToken`、`RetryPlan`、`RetryReportError`、`parse_retry_report`、`extract_failed_paths`、`check_batch*`、`recheck_failed*`
- **契约差异与双向绑定**：`CompatibilityDirection`、`ChangeImpact`、`ChangeKind`、`ContractChange`、`ContractDiff`、`diff_contracts`、`diff_contract_json`、`BindingChange`、`BindingDiff`、`PreparedContract::diff`
- **流式标准化与无损重排**：`ExtraColumnsPolicy`、`LineEnding`、`NormalizeOptions`、`NormalizeStats`、`NormalizeError`、`CsvStreamParser`、`CsvNormalizer`、`normalize_csv`、`ReorderError`、`CsvReorderer`、`reorder_csv`
- **纯 MoonBit 离线可视化报告**：`Report::format_html`、`BatchReport::format_html`、`ContractDiff::format_html`、`BindingDiff::format_html`、`render_demo_html`

### 2.2 CLI 行为与退出码契约
- `0`：单文件 `check` 兼容、`batch` 完整通过、`scan` 无错误无漂移（含空目录）、`normalize` 原子发布成功、`diff` 无破坏性变更（启用 `--fail-on-review` 时无人工确认项），或 `diff --both` 无向后不兼容。
- `1`：契约漂移（`check` / `scan` 仅有漂移 / `normalize` 零匹配或 `--extra reject`）、`batch` 存在失败文件 / 目录扫描不完整 / 空任务拦截，或 `diff` 检测到破坏性变更（含 `--fail-on-review` 拦截项）。
- `2`：参数错误 / 冲突、契约或 CSV 语法无效、历史重试报告无效或失配、`scan` 发生读取或解析错误、I/O 失败、目标文件已存在（硬链接拒绝覆盖）或任务取消。
- JSON 输出保持向后兼容：仅允许在次版本中新增可选字段，不删除或更改已有字段的语义与类型。

---

## 3. 语义版本与弃用政策

1. **Patch（`0.8.x` / `1.x.y`）**：仅包含缺陷修复、性能优化、诊断措辞增强与文档同步，不破坏已有 API、JSON 字段或退出码。
2. **Minor（`0.x.0` / `1.x.0`）**：新增向后兼容的可选参数、子命令选项或诊断码；任何新增选项参数都保持默认值与旧行为兼容。
3. **弃用窗口**：若未来需收敛或弃用任何公开函数、JSON 字段或 CLI 标志，将至少保留一个完整的次版本周期，在 `CHANGELOG.md`、文档与非 JSON 终端提示中明确标注迁移目标，仅在下一个主版本（如 `2.0.0`）移除。

---

## 4. 迈向 `1.0.0` 的收口清单

- [x] 核心库与 CLI 大文件按职责模块化拆分，公开 `.mbti` 零破坏
- [x] 独立外部参考实现（Python 标准库 `csv`）差分 Oracle 与随机属性测试接入双平台 CI
- [x] 零外部依赖真实生态集成（SQLite 入库门禁）与可复制 CI 模板
- [x] 全仓 >= 95% 覆盖率门禁与核心库逐模块覆盖率下限
- [ ] 在真实外部消费方与社区反馈下验证 `0.8.x` API 冻结稳定性（无接口调整需求后再切 `1.0.0`）
- [ ] 按实际需求评估非 UTF-8 显式编码转码、契约 v2 扩展与 MoonBit 原生文件系统目标
