# ExportDrift 架构设计

## 模块分层

ExportDrift 将纯算法核心与宿主 I/O 清晰隔离：核心库保持零第三方运行时依赖，原生兼容 JavaScript 与 Wasm GC 双后端；Node.js 文件系统与进程信号适配仅集中在 `cmd/exportdrift/io.mbt`。

```text
exportdrift (core library, supported_targets = "+js+wasm-gc")
├── header.mbt       # RFC 4180 表头解析与增量边界扫描器 HeaderScanner
├── contract.mbt     # JSON 契约版本校验、别名索引编译（PreparedContract）、128 位指纹与快照生成
├── check.mbt        # 表头兼容性检查、列映射与阻塞/提示诊断生成
├── batch_filter.mbt # 路径规范化与多项式时间无回溯 Glob 筛选器 BatchFilter
├── batch_retry.mbt  # v2 历史批量报告完整性、指纹/策略/fail_on_empty 绑定与相对路径越界校验
├── batch.mbt        # 单文件失败隔离批量调度引擎、取消令牌、汇总模型与文本格式化
├── diff_model.mbt   # 契约差异数据模型、影响分级与确定性文本报告格式化
├── diff.mbt         # 双方向契约结构化差异分析、可确认重命名判定与不确定重命名候选提示
├── bindings.mbt     # 双向规范字段绑定兼容性分析（PreparedContract::diff / diff --both）
├── normalize.mbt    # 流式 RFC 4180 解析器 CsvStreamParser（含字节上限）与增量标准化引擎 CsvNormalizer（含 closed 守卫）
├── reorder.mbt      # 流式无损列重排引擎 CsvReorderer（保留额外列、CRLF、严格表头/记录上限与 closed 守卫）
├── policy.mbt       # 严格模式 CheckPolicy、契约未知字段与拼写检测、分隔符错配与异常名称诊断
├── report_html.mbt  # 纯 MoonBit 离线 HTML5/SVG 可视化报告引擎（二分列映射图、环形图、交互筛选与演示页）
└── property_test.mbt # 纯 MoonBit 性质测试（随机分块等价性、契约往返确定性、幂等性与边界回归）

cmd/exportdrift (CLI executable, js / Node.js 22.4+)
├── io.mbt           # 进程参数/标准错误/终端转义、受限 UTF-8 读取、取消信号钩子与契约加载
├── io_scan.mbt      # 受限流式表头读取、递归目录扫描、目录可读性校验与重试报告加载
├── io_publish.mbt   # 独占暂存 + fsync + 硬链接原子发布、错误脱敏与 64 KiB 流式标准化读写
├── args.mbt         # 统一参数扫描器、PolicyBuilder、重复/互斥/数值/连字符参数校验
├── cmd_snapshot.mbt # snapshot 子命令
├── cmd_check.mbt    # check 子命令、终端报告渲染与 --html SVG 报告输出
├── cmd_batch.mbt    # batch 子命令（含筛选、重试、进度/取消与 --html 仪表盘输出）
├── cmd_diff.mbt     # diff 子命令分发（单向分级、双向绑定与 --html 输出）
├── cmd_normalize.mbt # normalize --out 流式标准化子命令
├── cmd_demo.mbt     # demo --html 一键实时交互演练页生成子命令
├── operations.mbt   # 轻量递归巡检 scan（--failures-only）、双向绑定对比 diff --both 与位置参数无损重排
├── main.mbt         # 精简 CLI 入口（usage、run 命令分发与 execute）
└── cli_*_wbtest.mbt # 按领域拆分的 6 个白盒测试模块（helpers / core / batch / diff_args / normalize_scan / html）

scripts/ & examples/integrations/ (external verification & ecosystem adapters)
├── scripts/verify_oracle.py                    # 零依赖 Python 标准库 csv 独立差分 Oracle
├── scripts/benchmark.mjs                       # 可复现目录巡检与流式大文件性能基准脚本
├── examples/integrations/sqlite_pipeline.py    # 零依赖 ExportDrift -> SQLite 端到端入库门禁示例
└── examples/integrations/github-actions-gate.yml # 下游仓库可复制 CI 门禁工作流模板
```

## 纯 MoonBit 离线可视化引擎设计（0.9.0）

1. **零外链与双后端可用**：[report_html.mbt](../report_html.mbt) 完全使用纯 MoonBit 字符串与矢量 SVG 几何计算生成离线自包含 HTML5 文档，原生运行在 `js` 与 `wasm-gc` 双后端；所有样式与极简交互脚本内联在单文件内，无需网络请求。
2. **安全边界与防 XSS / 防超宽卡顿**：`escape_html` 统一转义 `&`、`<`、`>`、`"`、`'` 及 C0/C1/Bidi 控制字符，前端交互脚本仅通过 DOM `hidden` 与 `classList` 操作节点、绝不拼接 `innerHTML`；SVG 二分连线图限制最多渲染 48 个列节点并采用交叉曲线防重叠标签偏移，批量表格限制渲染 500 行且优先展示全部异常文件。
3. **原子不覆盖发布**：CLI 的 `--html`（`check` / `batch` / `diff` / `demo`）统一复用 `write_report_safely`，与 `--out` 相同路径时前置报错退出码 `2`，取消任务时绝不发布不完整 HTML。

## 工程结构拆分与独立验证建设（0.8.0）

1. **模块化拆解与零接口漂移**：将原有的 5 个大型源码/测试文件按职责拆分为清晰的小型同包模块（`batch_filter.mbt` / `batch_retry.mbt` / `batch.mbt`、`diff_model.mbt` / `diff.mbt`、`io.mbt` / `io_scan.mbt` / `io_publish.mbt`、`args.mbt` + 独立子命令文件 + 97 行 `main.mbt`、5 个按主题拆分的 `cli_*_wbtest.mbt`），并通过 `moon info --target js` 逐字节核验 `pkg.generated.mbti` 哈希与 `0.7.3` 完全一致。
2. **双层独立验证体系**：在纯 MoonBit 双后端性质测试（[property_test.mbt](../property_test.mbt)）之外，引入完全独立的 Python 标准库 `csv` 差分 Oracle（[scripts/verify_oracle.py](../scripts/verify_oracle.py)），交叉校验随机多语言/BOM/CRLF/跨行引号 CSV 的逐单元格标准化输出、无损重排幂等性、对抗畸形输入阻断与真实 CSV `diff` 健全性。
3. **生态集成与质量硬门禁**：补充零依赖 SQLite 端到端入库门禁示例与可复制 GitHub Actions 模板；在双平台 CI 中加入 **全仓 >= 95% 与 12 个核心模块逐模块覆盖率下限** 门禁，并同步运行 Python Oracle、SQLite 集成与 20 万行性能基准冒烟。

## 终审前收口加固与模块补齐（0.7.0 – 0.7.3）

1. **轻量巡检、双向绑定与无损重排（0.7.0）**：在 `operations.mbt` 提供 `scan --failures-only` 轻量汇总、在 `bindings.mbt` 提供双向规范字段绑定检查（`diff --both`）并特判单列封闭契约 `optional -> required` 语义、在 `reorder.mbt` 提供保留额外列的流式无损重排 `CsvReorderer`；统一修复首列规范名以 `U+FEFF` 开头时的往返边界。
2. **硬链接原子发布与统一错误脱敏（0.7.0 / 0.7.3）**：所有文件写出收敛为独占暂存 + `fsync` + `fs.linkSync` 硬链接原子发布，拒绝并发覆盖并将 `EEXIST` 显式映射为友好拒绝提示；在 `node_write_new_file`、`node_read_utf8_limited`、`node_verify_directory`、`node_stream_normalize` 中统一脱敏目标/输入/暂存/用户主目录路径与控制字符。
3. **流式标准化上限与防重入守卫（0.7.3）**：为 `CsvStreamParser` 增加轻量 UTF-8 字节计数与可选 `header_limit` / `record_limit`，`CsvNormalizer::new` 默认启用 `65536` 字节表头上限与 `16 MiB` 单记录上限；解析和输出回调执行期间保持流关闭，仅在非末尾分块成功处理后重新开放，防止嵌套调用和结束后重复写出。
4. **重试策略绑定完善（0.7.3）**：`parse_retry_report` 新增 `current_fail_on_empty` 校验，CLI 传入实际生效的 `opts.fail_on_empty || opts.policy.strict`，防止空任务策略变更后复用旧报告。

## 终审前专项安全与健全性加固（0.6.0）

1. **标准化默认零匹配保护**：`CheckPolicy::normalize_default()` 默认设置 `allow_zero_matches: false`，确保即使用户使用全可选 + `allow_extra: true` 契约，也不会在零规范列匹配时静默丢弃全部输入列；默认值填充仅作用于输出补齐，绝不计入真实匹配列数或覆盖率门禁。显式放宽时在 `NormalizeStats.warnings` 输出明确的数据丢失告警。
2. **目录扫描完整性与 v2 批处理报告绑定**：目录扫描错误（`root_read_error`、`directory_read_error`、`directory_missing`）独立于文件筛选器记录在 `BatchReport.scan_errors` 中，并将宿主根路径脱敏为 `<root>`。`BatchSummary` 显式区分执行结束（`finished`）与扫描完整（`scan_complete`）；只有 `complete = finished && scan_complete` 且无文件/空任务失败时 `all_compatible()` 才返回 `true`。v2 报告内置确定性 128 位契约指纹（`Contract::fingerprint()`）、校验策略、筛选规则与模式标识，`parse_retry_report` 在启动任何重检前验证计数一致、路径无越界且契约/策略未漂移，并支持重扫恢复后的失败目录。
3. **契约差异分析双方向健全性**：在 `ExistingExports` 与 `DownstreamConsumer` 两个方向综合考虑 `allow_extra`、`enforce_order`、`required` 与列/别名增删重命名的组合效应，防止因额外列与新别名重叠造成 `ambiguous_column` 或 `order_changed` 却误报 `Compatible`，并通过 704 组组合属性测试自动化证伪验证。
4. **统一无歧义 CLI 参数解析**：五个子命令共用统一的参数扫描与约束校验层，在执行任何磁盘 I/O 或创建暂存文件之前完成缺失值、选项吞噬、重复选项、互斥冲突及数值边界检查，并通过 `--option=<value>` 与 `--` 规范支持连字符开头的模式和文件名。

## 防误放行与严格校验策略（0.5.0）

1. **契约配置静态防护**：默认解析即主动拦截针对已知键的拼写错误（如 `delimeter`、`allow_extras`、`requred`）并给出 `did you mean` 建议，同时继续兼容 `description` 等文档字段；开启 `--strict` / `parse_contract_strict` 时拒绝任何未知 JSON 键以及契约中含不可见控制字符或首尾异常空白的列名与别名。
2. **零匹配与覆盖率门禁**：当全可选且 `allow_extra=true` 的宽松契约遇到零匹配表头时，宽松模式输出非阻塞诊断 `zero_matched_columns`（兼容既有宽松配置），严格模式及 `--no-zero-matches` / `--min-matched` / `--min-match-ratio` 直接以阻塞错误拦截。
3. **分隔符错配与异常名称拦截**：在严格模式下自动检测未匹配表头中是否包含其他候选分隔符（逗号/分号/制表符）切分后能命中契约列的字段（`suspected_delimiter_mismatch`），并拦截含零宽字符/控制符/双向控制符（`invisible_char_header`）及首尾异常空白（`edge_whitespace_header`）的未匹配表头。SDK 与 CLI 共用同一套 `CheckPolicy` 逻辑，保证校验语义完全一致。

## 流式 CSV 标准化与安全发布（0.4.0）

1. **跨分块增量状态机**：`CsvStreamParser` 仅保存当前字段与解析状态（含 `pending_cr` 与 `quoted_cr`），可在任意文本块切分边界精确处理 UTF-8 BOM、被拆分的 `\r|\n`、跨行引号字段、转义双引号与空字段，并在每条逻辑记录结束时立即回调。
2. **行宽严格校验**：每条数据记录均校验字段数是否与表头一致，不匹配时报告精确逻辑记录号与物理起始行号（`RowWidthMismatch`）。
3. **安全暂存与原子发布**：CLI 以 64 KiB 分块读取并流式 UTF-8 解码，增量转换后分块写入同目录独占暂存文件（`O_CREAT | O_EXCL`）；仅当全部完成、刷盘 `fsync` 成功且未取消时原子发布，默认禁止覆盖已有文件，任何失败或取消自动清理暂存文件且绝不损坏源文件。

## 契约版本管理与兼容性分析（0.3.0）

1. **显式方向语义**：区分 `ExistingExports`（旧合法 CSV 能否通过新契约）与 `DownstreamConsumer`（新合法 CSV 能否通过旧契约），避免“兼容性方向模糊”导致误判。
2. **严格区分确认重命名与候选提示**：仅当删除列与新增列之间存在唯一一对一的规范名/别名交集时才判定为 `FieldRenamed`；对无别名交集但名称规范化一致、编辑距离较近或同位替换的列保留 `FieldRemoved` + `FieldAdded` 并追加 `RenameCandidate`（`ManualReview`），绝不强行错误推断。
3. **全局别名重绑定检测**：遍历两版契约全局索引，检测别名从旧字段迁移到另一字段的破坏性 `AliasReassigned` 风险。

## 批量巡检与失败隔离设计（0.2.0）

1. **多项式时间路径筛选**：`BatchFilter` 统一规范化路径分隔符，对文件名（`*`, `?`）与相对路径（`*`, `?`, `**`）采用滚动布尔动态规划（无递归回溯）匹配，避免恶意或深层模式导致的指数级回溯。
2. **错误分类隔离**：`PreparedContract::check_batch` 通过宿主 `loader` 接收每份文件的加载结果，明确区分四类状态：
   - `Compatible`：表头合法且满足契约；
   - `Incompatible`：表头合法但存在阻塞性契约冲突；
   - `ParseError`：CSV 表头语法损坏（如未闭合引号、空表头、NUL 字符）；
   - `ReadError`：文件编码错误（非法 UTF-8）、超出 64 KiB 表头上限、权限或 I/O 失败。
   单个文件失败不会中断其余文件巡检。
3. **取消安全与原子报告发布**：`CancellationToken` 在每次文件处理前后与进度回调后检查；一旦取消，立即停止后续扫描并将 `summary.cancelled = true`、`summary.complete = false`。`BatchReport::all_compatible()` 严格要求未取消且完整完成，CLI 取消时返回退出码 `2` 且绝不发布不完整的 `--out` 报告文件。
4. **失败文件重检**：`BatchReport::failed_paths()` 与 `extract_failed_paths()` 支持从内存或已落盘 JSON 报告提取所有非兼容/失败路径，供 `recheck_failed()` 与 CLI `--retry-from` 定向复检。
