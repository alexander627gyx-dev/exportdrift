# 更新日志

## 0.9.1 (2026-12-30)

- 批量 HTML 报告按已处理文件计算通过率。文件解析和读取失败计入分母，目录故障单列。无文件时显示“暂无数据”，巡检范围不完整时显示警告。
- 契约报告为 12 类变更增加中文说明与迁移建议，支持中文检索。原始诊断可展开，字段名及诊断码保留。
- SDK 接口、JSON 结构和 CLI 退出码保持不变。

## 0.9.0 (2026-12-30)

### 纯 MoonBit 离线可视化报告与交互演练
- 新增纯 MoonBit 可视化渲染核心 [report_html.mbt](report_html.mbt)（原生兼容 `js` 与 `wasm-gc` 双后端、零外部 CDN/JS 依赖、严格 HTML/SVG/Bidi 控制字符转义防 XSS，支持浅色/暗色主题切换）：
  - `Report::format_html`：单文件表头契约可视化报告，内置**矢量 SVG 二分列映射与冲突连线图**（精确匹配、别名映射、相对顺序交叉、多列争用同一规范字段红色冲突连线、缺失必填列与超宽表头 >48 列截断保护）。
  - `BatchReport::format_html`：批量目录巡检仪表盘，内置**矢量 SVG 状态分布环形图**、隐私安全契约指纹元数据条、目录扫描故障红框告警、客户端实时状态筛选芯片与关键词搜索，以及 >500 行批量异常优先截断。
  - `ContractDiff::format_html` 与 `BindingDiff::format_html`：单向分级差异（含 SVG 影响条形图、筛选与迁移建议）与双向规范绑定差异可视化报告。
  - `render_demo_html`：由核心库实时计算驱动的四标签页交互演练页面（表头映射与歧义拦截对比、批量巡检与故障隔离、契约演进与双向绑定、流式标准化前后表格对照）。
- CLI 集成（全部复用独占暂存 + `fsync` + 硬链接原子发布，拒绝覆盖已有文件）：
  - `check`、`batch`、`diff`（含 `--both`）新增 `--html <file>` 选项（保留原退出码语义；`batch` 取消时不写出 HTML；`--out` 与 `--html` 指向同一路径时返回退出码 `2`）。
  - 新增 `exportdrift demo --html <showcase.html> [--title <text>]` 子命令（[cmd/exportdrift/cmd_demo.mbt](cmd/exportdrift/cmd_demo.mbt)），一键生成可离线双击查看的全功能交互演示页。
- 测试与质量门禁：新增 [report_html_test.mbt](report_html_test.mbt) 与 [cmd/exportdrift/cli_html_wbtest.mbt](cmd/exportdrift/cli_html_wbtest.mbt)，全仓覆盖率升至 **97%+**，`report_html.mbt`（>= 95%）纳入 CI 13 个核心模块覆盖率下限门禁，MoonBit 语言占比升至 **93.35%**。

## 0.8.1 (2026-12-25)

- 修复批量文件重试丢失原检查策略、筛选条件和空任务保护的问题，防止未完成的巡检被重试为通过。
- 修正单列契约的顺序与必填变更误报，复用名称索引匹配跨版本别名，减少批量重命名时的重复比较。
- `normalize --out` 现在也会检查转换后表头的 UTF-8 字节数，防止生成超过 64 KiB 复检上限的文件。
- 修复 CLI 重扫失败目录时遗失空任务保护的问题。拒绝扫描状态矛盾、标记空任务失败或以旧版本号携带 v2 元数据的重试报告。
- 标准化时显式保留单列空值。最后一次输出回调触发取消时，流式标准化会返回取消错误。
- 修复无效的 `--default` 参数在命令行诊断中回显默认值的问题。
- 隔离契约列与别名、批量筛选条件、标准化默认值和统计结果，避免外部修改影响后续检查。
- 统一契约审计与解析的版本判断。提取失败文件时核对报告计数和扫描状态，在规范化路径后检查盘符前缀。
- 修复匹配比例的边界误放行，拒绝越界和下溢为零的非零阈值。批量报告的版本与计数按原始数字校验。
- CSV 解析器与标准化器在结束、失败或取消后关闭，防止再次写出旧数据，并拒绝回调中对同一实例的嵌套调用。
- 修复契约同时改名和调序时旧名称显示错误、参与调序的字段漏报的问题。
- 批量巡检在同一批次复用筛选规则，每个路径只拆分一次，减少通配符匹配时的内存分配。
- 标准化器提前拒绝带 NUL 的默认值。缺少必填列等问题同时存在时，错误提示不再建议放行零匹配。
- 修复单向 `diff` 对含 emoji 等补充平面字符的列名误报改名候选的问题。复用规范化列名，跳过公共前后缀，只计算可能满足阈值的编辑距离。
- `batch` 和 `diff` 的文本报告转义换行、终端控制符和双向文本控制符，JSON 保留原值。
- 重试 v2 批量报告前，拒绝无效的历史检查策略和不符合原筛选条件的失败文件。目录扫描错误仍会触发重扫。
- 修正单向 `diff` 开启顺序检查时的兼容性判断。来源禁止额外列时，按两版契约中各个名称的归属判断是否可能出现顺序冲突，包括交叉别名。
- 修复重扫失败目录时发现数量偏低、空任务原因误报的问题。合并去重后统一筛选，不再对每个文件重新编译规则。
- 修复批量报告在目录权限错误时可能包含本机绝对路径的问题。扫描错误使用相对路径和系统错误码。
- 报告和 CSV 输出使用固定长度的暂存文件名，避免合法的长文件名在暂存时超限。
- 重试报告的匹配阈值按原始 JSON 数字校验，防止小数舍入为整数或非零比例下溢为零。
- 多行 CSV 字段超限时，错误位置指向超限字符所在的实际行。

## 0.8.0 (2026-12-22)

### 工程结构模块化拆分（公开 API 零破坏）
- 按职责拆分全部核心大文件，保持 `pkg.generated.mbti` 与 `0.7.3` 逐字节一致：
  - `batch.mbt`（1,379 行）拆分为 `batch_filter.mbt`（无回溯 Glob 筛选）、`batch_retry.mbt`（v2 重试报告校验与路径安全）、`batch.mbt`（调度引擎与格式化）；
  - `diff.mbt`（941 行）拆分为 `diff_model.mbt`（数据模型与文本渲染）、`diff.mbt`（双方向兼容性规则）；
  - `cmd/exportdrift/io.mbt`（816 行）拆分为 `io.mbt`（进程/诊断/契约读取）、`io_scan.mbt`（受限表头读取与目录扫描）、`io_publish.mbt`（硬链接原子发布与流式标准化）；
  - `cmd/exportdrift/main.mbt`（1,276 行）拆分为 `args.mbt`、`cmd_snapshot.mbt`、`cmd_check.mbt`、`cmd_batch.mbt`、`cmd_diff.mbt`、`cmd_normalize.mbt` 与精简分发入口 `main.mbt`（97 行）；
  - `cmd/exportdrift/cli_wbtest.mbt`（2,185 行）拆分为 5 个职责清晰的白盒测试模块（`cli_helpers_wbtest.mbt`、`cli_core_wbtest.mbt`、`cli_batch_wbtest.mbt`、`cli_diff_args_wbtest.mbt`、`cli_normalize_scan_wbtest.mbt`）。

### 独立外部 Oracle、性质测试与覆盖率跃升
- 新增零第三方依赖的 Python 标准库 `csv` 独立差分 Oracle [scripts/verify_oracle.py](scripts/verify_oracle.py)，使用固定种子覆盖 40 组随机多语言/BOM/CRLF/跨行引号/分隔符互转标准化逐单元格对照、20 组无损列重排对照与逐字节幂等性、7 类对抗畸形样本、以及 20 组随机契约 × 真实 CSV 的 `diff` 健全性交叉验证。
- 新增纯 MoonBit 性质测试 [property_test.mbt](property_test.mbt)（JS & Wasm GC 双后端运行），验证 1–17 字符随机分块流式等价性、64 KiB+ 自动刷出、契约 JSON 序列化与 128 位指纹往返确定性、`reorder_csv` 幂等性以及重试报告防御边界。
- 全仓覆盖率提升至 **96.06%（2437/2537）**（纯核心库 **98.38%**），CI 升级为 **全仓 >= 95% + 12 个核心模块逐模块覆盖率下限**门禁。

### 真实生态集成、可复现基准与 1.0 稳定性策略
- 新增零第三方依赖的端到端 SQLite 入库门禁集成示例 [examples/integrations/sqlite_pipeline.py](examples/integrations/sqlite_pipeline.py)（拦截 `payments-broken.csv`，将合规与改名导出标准化后写入 SQLite 并聚合验证），以及可直接复制的下游 CI 门禁模板 [examples/integrations/github-actions-gate.yml](examples/integrations/github-actions-gate.yml)。
- 新增可复现基准脚本 [scripts/benchmark.mjs](scripts/benchmark.mjs)（支持 `--rows` / `--files`，自动清理临时样本），CI 双平台自动执行 Python Oracle、SQLite 集成与 20 万行基准冒烟。
- 新增 [docs/stability.md](docs/stability.md) 明确 `0.8.x` → `1.0.0` API 预冻结面、CLI 推荐主入口 vs 轻量兼容入口选型矩阵、退出码契约与弃用策略；在 `README.md` 顶部补充英文简介与核心验收/文档快速导航。

## 0.7.3 (2026-12-21)

- **核心库健壮性加固**：
  - `CsvStreamParser` 支持可选 `header_limit` / `record_limit` 字节上限校验（轻量 UTF-8 字节计数），`CsvNormalizer::new` 默认启用 `65536` 字节表头上限与 `16 MiB` 单记录上限并拒绝非正数配置；同时为 `CsvNormalizer` 增加 `closed` 防重入守卫（EOF、异常或取消后均拒绝再次 `feed`，使用 `errdefer` 确保异常路径一致关闭）。
  - `parse_retry_report` 新增可选 `current_fail_on_empty` 校验参数，CLI 重试传入实际生效的 `opts.fail_on_empty || opts.policy.strict`，防止 `fail_on_empty` 设置变更后静默复用旧报告。
- **CLI 与宿主 I/O 优化**：
  - `cmd/exportdrift/io.mbt` 中 `node_write_new_file`、`node_read_utf8_limited`、`node_verify_directory` 与 `node_stream_normalize` 统一对文件路径、暂存路径、用户主目录路径和控制字符做脱敏处理，并将 `fs.linkSync` 的 `EEXIST` 明确映射为拒绝覆盖提示。
  - 更新 `usage()` 与 `scan` 缺参/连字符报错信息，显式标注硬链接限制、`scan` 读取/解析错误退出码 `2`、`diff --both` 仅向前不兼容返回 `0` 以及双轨子命令差异。
- **元数据、示例、CI 与文档同步**：
  - `moon.mod` 新增 `supported_targets = "+js+wasm-gc"` 显式声明双后端支持。
  - 新增综合可运行示例 `examples/workflow/`（覆盖 `parse_strict`/`CheckPolicy::strict`、`check_batch_with_policy` 失败隔离、`diff_contract_json` 与 `old.diff(newer)` 双向绑定、`normalize_csv` 与 `reorder_csv`），并纳入 CI 双后端运行测试及 `scripts/check-package.mjs` 打包核验清单。
  - `.github/actions/verify/action.yml` 增加 90% 最低覆盖率门槛门禁。
  - 同步更新 `docs/architecture.md`（补全 `0.7.0`–`0.7.3` 模块与设计）、`docs/benchmarks.md`（补测 `scan`、`CsvReorderer` 与加固后 `normalize --out` 实测数据）、`docs/development-history.md`、`docs/acceptance.md` 与 `README.md`（校正精确 MoonBit 占比 `97.25%`、双轨命令对照、硬链接限制说明及测试口径）。

## 0.7.2 (2026-12-18)

- 新增一页式终审验收对照表 [docs/acceptance.md](docs/acceptance.md)，集中映射各项验收维度、一键复现命令、实测基线与高风险测试锚点，并在 `README.md` 与 `docs/development-history.md` 增加索引入口。
- 将 `docs/acceptance.md` 纳入 `scripts/check-package.mjs` 打包校验清单，同步发布 `0.7.2` 补丁版以保持 GitHub、README 与 Mooncakes 分发包完全一致（库 API 与 CLI 行为相对 `0.7.0` 无变更）。

## 0.7.1 (2026-12-18)

- 补充仓库内开发历程与 AI 协作可解释性说明文档（`docs/development-history.md`）并在 `README.md` 增加索引说明。
- 将 `docs/development-history.md` 纳入 `scripts/check-package.mjs` 发布包校验清单，并同步发布 `0.7.1` 补丁版以保持 GitHub、README 与 Mooncakes 分发包内容完全一致（库 API 与 CLI 行为相对 `0.7.0` 无变更）。

## 0.7.0 (2026-12-18)

- 新增 `scan` 和 `--failures-only`，支持递归巡检、单文件失败隔离和相对路径汇总。原有 `batch` 的重试报告格式保持不变。
- 新增 `diff --both` 和 `PreparedContract::diff`，报告新旧契约双向绑定兼容性及列位置。
- 新增位置参数形式的 `normalize` 和 `CsvReorderer`，以流式方式重排现有列，保留允许的额外列。原有 `normalize --out` 和 `normalize_csv` 继续支持填充和格式转换。
- 修复首列规范名以 U+FEFF 开头时复检丢失字符的问题。改进版本错误诊断、分块解析和编译器版本检查。
- 文件发布只使用不覆盖目标的硬链接。文件系统不支持硬链接时返回错误，避免并发写入覆盖已有文件。

## 0.6.0 (2026-12-17)

### 专项缺陷修复与安全加固
- **P0：修复 `normalize` 零匹配导致有效数据全部静默丢弃的问题**：
  - 新增 `CheckPolicy::normalize_default()`（`allow_zero_matches: false`），`CsvNormalizer::new`、`PreparedContract::normalize_csv` 与 `normalize` CLI 默认拒绝零规范列匹配的 CSV（退出码 `1`，不创建输出或残留暂存文件，不触碰源文件与已有目标文件）。
  - 严格区分真实匹配列（`mapped_columns`）与默认值填充列（`defaulted_columns`），禁止 `--default` 掩盖零匹配或虚增 `--min-matched` / `--min-match-ratio`。
  - 支持显式 `--allow-zero-matches` 兼容选项，并在 `NormalizeStats.warnings` 及文本输出 `WARNING:` 中明确提示潜在数据丢失风险；在 `--json` 下遇到漂移阻断时输出结构化 JSON 错误。
- **P0：修复目录读取失败导致 `batch` 误报全部通过的问题**：
  - 新增 `ScanError`、`BatchOptions`、`BatchMetadata` 与 `PreparedContract::check_batch_with_options`，将根目录/子目录读取失败及扫描中途目录缺失纳入 `scan_errors`（保留相对路径并对宿主绝对路径脱敏），绝不因任何文件筛选规则静默遗漏。
  - 在 `BatchSummary` 中明确分离执行完成（`finished`）、扫描覆盖完整（`scan_complete`）与综合完整（`complete`），存在任意目录扫描错误时 `all_compatible()` 严格返回 `false`、CLI 返回退出码 `1`，并支持通过 `--retry-from` 定向重扫恢复后的失败目录。
- **P0：修复 `diff` 在 `allow_extra=true` 下错误判定 `Compatible` 的健全性问题**：
  - 系统修订 `ExistingExports` 与 `DownstreamConsumer` 双方向中字段增删、重命名、别名增删与 `allow_extra`/`enforce_order` 的交互判定：当 `allow_extra=true` 导致历史或新增额外列可能与新别名/新列发生 `ambiguous_column` 或 `order_changed` 冲突时判定为 `ManualReview`（`--fail-on-review` 退出码 `1`），当 `allow_extra=false` 等可证明安全场景继续保持 `Compatible`。
  - 补充 704 组双方向穷举组合健全性属性测试与真实 CSV 交叉验证，确保所有 `Compatible` 结论在测试表头空间内 100% 保持原合法输入兼容。
- **P1：修复空巡检与不完整历史报告重试误放行的问题**：
  - 新增 `--fail-on-empty`（严格模式默认开启），在 `summary.empty_reason` 中精确区分 `empty_directory`、`no_matching_files`、`all_filtered_out` 与 `scan_failed`。
  - 批量报告升级为 schema v2（含确定性 128 位契约指纹 `Contract::fingerprint()`、策略、筛选范围与执行模式，不含本机绝对路径），新增 `parse_retry_report` 校验报告版本、计数一致性、未取消/已完成状态、非空失败集、相对路径安全性（防绝对路径与 `..` 越界）及契约/策略绑定，清晰区分失败子集复检通过与全目录巡检通过，同时向后兼容旧版 v1 报告（严格模式下拒绝无绑定旧报告）。
- **P1：修复 CLI 参数缺失吞噬 `--strict` 等标志的问题**：
  - 为 `snapshot`、`check`、`batch`、`diff`、`normalize` 五个子命令实现统一严格参数解析器，拒绝缺失参数值、空字符串、非法数值、空格分隔后吞噬选项标志、不可重复选项重复出现、重复同列 `--default`、布尔标志非法 `=val` 以及互斥选项冲突（`--no-zero-matches` vs `--allow-zero-matches`、`--retry-from` vs 显式筛选参数），统一返回退出码 `2` 且解析失败时不创建任何文件。
  - 支持 `--option=<value>` 传递连字符开头的值，以及 `--` 终止选项解析以支持连字符开头的位置文件名。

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
