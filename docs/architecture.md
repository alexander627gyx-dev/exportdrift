# ExportDrift 架构设计

## 模块分层

ExportDrift 将纯算法核心与宿主 I/O 清晰隔离：核心库保持零第三方运行时依赖，原生兼容 JavaScript 与 Wasm GC 双后端；Node.js 文件系统与进程信号适配仅集中在 `cmd/exportdrift/io.mbt`。

```text
exportdrift (core library, js + wasm-gc)
├── header.mbt    # RFC 4180 表头解析与增量边界扫描器 HeaderScanner
├── contract.mbt  # JSON 契约版本校验、别名索引编译（PreparedContract）与快照生成
├── check.mbt     # 表头兼容性检查、列映射与阻塞/提示诊断生成
├── batch.mbt     # 无回溯 Glob 文件筛选、单文件失败隔离批量引擎、取消令牌与报告格式化
└── diff.mbt      # 双方向契约结构化差异分析、可确认重命名判定与不确定重命名候选提示

cmd/exportdrift (CLI executable, js / Node.js 22.4+)
├── io.mbt        # 受限流式表头读取、递归目录扫描、安全暂存原子写文件、取消信号钩子
└── main.mbt      # snapshot / check / batch / diff 参数解析、退出码约定与终端转义输出
```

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
