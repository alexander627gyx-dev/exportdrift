# ExportDrift 开发历程与 AI 协作可解释说明

本文档记录 ExportDrift 从 `2026-12-04` 立项原型演进至 `v0.9.0` 的完整开发历程、AI 辅助开发边界与人机分工、可解释性工程原则、对抗测试中暴露并修复的实际缺陷，以及可供评审者独立复现的验证证据（一页式终审验收索引另见 [docs/acceptance.md](./acceptance.md)，1.0 稳定性策略见 [docs/stability.md](./stability.md)）。

---

## 1. 项目起源与边界定位

ExportDrift 面向定期数据导出场景中的一个高频痛点：**财务对账流水、仓储库存报表、多供应商月度导出等定期 CSV 文件在进入 ETL / 数仓前，常因上游悄悄改名、中英文表头切换、多列别名冲突、列序变化或分隔符错配造成静默错列与脏数据入库**。

项目从立项起即坚持清晰、独立且克制的能力边界：

- **专注做什么**：导入前表头契约门禁（`snapshot` / `check` / `scan` / `batch`）、双方向契约版本与规范字段绑定兼容性分析（`diff` / `diff --both`）、以及基于已确认契约的流式无损列重排与原子标准化发布（`normalize` / `CsvReorderer` / `CsvNormalizer`）。
- **刻意不做什么**：不重复造通用 CSV 解析器，也不做全表单元格数据类型或业务规则校验；核心库零第三方运行时依赖，纯 MoonBit 实现并原生兼容 JavaScript 与 Wasm GC 双后端，以便直接嵌入现有导入流程或与其他 CSV/数据质量工具组合使用。

---

## 2. AI 辅助开发透明声明与可解释性原则

### 2.1 人机分工与责任边界

本项目在迭代过程中使用了 AI 编程助手（大模型编码代理）辅助原型实现、模块重构、边界用例扩展、缺陷定位与文档整理，同时严格保持**人类主导、过程透明与独立验证**：

- **人工主导与拍板**：项目选题与真实使用场景定义、核心能力范围与非目标边界、契约 JSON Schema 与退出码约定、兼容性判定方向与安全策略、对抗性缺陷复现清单、每次版本发布门槛与最终合入决策均由项目作者主导并负责。
- **AI 辅助执行**：在明确的接口契约与不变量约束下协助实现 MoonBit 核心算法、重构 CLI 统一参数解析、编写穷举组合属性测试与跨平台故障模拟用例，以及维护文档与更新日志。
- **独立验证底线**：任何由 AI 协助产出的代码与结论**均不凭口头说明直接采信**，必须通过编译器 `--deny-warn`、JS 与 Wasm GC 双后端全量测试、覆盖率审计、真实大文件流式重解析一致性核验、Ubuntu + Windows 双平台公开 CI，以及发布后在全新外部消费工程中的精确版本安装与逐字节文件比对。

### 2.2 代码与判定逻辑为何“可解释、非黑盒”

ExportDrift 将“可解释性”落实在类型系统、算法确定性与可证伪测试三个层面：

1. **MoonBit 强类型与显式错误建模**：核心库采用纯 MoonBit 编写（`v0.9.0` 按 LF 字节实测 44 个 `.mbt` 文件共 545,007 字节，计入 Python 独立 Oracle、SQLite 集成与基准脚本后 MoonBit 仍占 **93.35%**），将所有语法、契约、策略、标准化、重排与重试异常编码为显式代数类型与错误类型：
   - 独立错误域：`HeaderError`、`ContractError`、`PolicyError`、`NormalizeError`、`ReorderError`、`RetryReportError`；
   - 结构化诊断码而非模糊提示：如 `ambiguous_column`、`zero_matched_columns`、`suspected_delimiter_mismatch`、`invisible_char_header`、`edge_whitespace_header`、`min_matched_columns`、`min_match_ratio`；
   - 完备性状态显式分离：`BatchStatus`（4 类文件状态）+ `ScanError`（3 类目录扫描错误）+ `BatchSummary`（显式拆出 `finished`、`scan_complete`、`complete`、`empty_failed`、`empty_reason`）。
2. **确定性算法，拒绝不可控启发式与暗箱推断**：
   - 路径与文件名 Glob 匹配（`batch.mbt`）采用多项式时间滚动动态规划，杜绝回溯导致的指数级耗时风险；
   - 契约差异分析（`diff.mbt`）仅在删除列与新增列之间存在**唯一一对一显式名称/别名交集**时确认 `FieldRenamed`；无显式交集时绝不错误推断为已确认重命名，而是保留 `FieldRemoved` + `FieldAdded` 并附带需人工确认的 `RenameCandidate`（`ManualReview`）与原因说明；
   - 双向规范字段绑定分析（`bindings.mbt`）直接从新旧契约结构推导出 `backward_compatible` / `forward_compatible` 及具体冲突列位置，每条结论都附带可核验的前后值与影响方向；
   - 批量报告身份绑定（`contract.mbt` / `batch.mbt`）使用确定性 128 位 FNV-1a 契约指纹（JS 与 Wasm GC 双后端逐位一致），确保契约或策略漂移后无法静默复用旧报告。
3. **可证伪的自动化测试体系**：
   - 在 `diff_test.mbt` 中构建 **704 组双方向穷举组合健全性属性测试**，自动遍历 `allow_extra`、`enforce_order`、`required` 与 11 类结构变更，反向验证每条判定为 `Compatible` 的变更在测试表头空间内 100% 保持原合法 CSV 兼容；
   - 在 `cmd/exportdrift/cli_wbtest.mbt` 中覆盖 16,000 列超宽表头、9 类真实目录读取故障、硬链接防并发覆盖、首列 `U+FEFF` 边界与全部子命令参数边界；
   - 对 20 万行与 100 万行复杂 CSV 执行端到端流式转换并全量重解析核对每一行数据。

### 2.3 原创性与开源合规声明

- 全部核心算法与宿主适配均为面向本项目需求的原始实现，CSV 引号与转义语义参考公开标准 [RFC 4180](https://www.rfc-editor.org/rfc/rfc4180)（扩展支持分号和制表符），未复制任何第三方实现源码。
- 项目采用标准 [MIT 许可证](../LICENSE)，所有示例数据均为合成样本，仓库内不含任何个人敏感信息、凭证或比赛报名表内容。

---

## 3. 版本演进与完整开发历程

仓库自 `2026-12-04` 立项演进至 `2026-12-30`，累计 **41 个有效提交**（无空提交或人为拆碎提交）与 **19 个 Mooncakes 公开发布版本（`0.1.0` → `0.9.0`）**：

| 阶段 | 时间 | 版本范围 | 代表性提交 | 核心里程碑与工程演进 |
| --- | --- | --- | --- | --- |
| **阶段 0：核心原型与 MoonBit 1.0 适配** | 2026-12-04 ~ 2026-12-12 | `v0.1.0` – `v0.1.3` | `41831f9` → `fed25ee` | 建立 MIT 仓库、实现首记录表头解析（引号/BOM/换行）、v1 JSON 契约校验、别名与多列歧义/相对顺序检测、有界 CLI I/O 与示例数据；迁移至 MoonBit 1.0 `moon.mod` 与 `#derive` 语法；搭建 GitHub CI 与 Mooncakes 发布工作流。 |
| **阶段 1：契约复用、增量扫描与打包自检** | 2026-12-14 ~ 2026-12-16 | `v0.1.4` – `v0.1.6` | `1f179d4` → `7a19350` | 引入 `PreparedContract` 索引复用与 `HeaderScanner` 跨块表头边界扫描；将 CLI 端到端测试迁移至 MoonBit 白盒测试 `cmd/exportdrift/cli_wbtest.mbt`；新增 `examples/batch` 与 `scripts/check-package.mjs`（解包后逐字节核对清单并重建测试）。 |
| **阶段 2：批量目录巡检与单文件失败隔离** | 2026-12-17 | `v0.2.0` | `2468bfe` | 新增 `batch.mbt` 批量引擎、`BatchFilter`、`CancellationToken`、`batch` CLI 与原子暂存报告发布；扩展 CI 覆盖 `moon fmt --check` 与 `wasm-gc` 双后端；完成 500 文件真实目录性能实测并建立 `docs/architecture.md` 与 `docs/benchmarks.md`。 |
| **阶段 3：契约差异与双向兼容性分析** | 2026-12-17 | `v0.3.0` | `01c767a` | 新增 `diff.mbt` 与 `diff` CLI，支持 `ExistingExports` 与 `DownstreamConsumer` 双方向评估、`FieldRenamed` / `RenameCandidate` 区分、`AliasReassigned` 跨字段重绑定拦截与 `--fail-on-review` CI 退出码门禁。 |
| **阶段 4：流式 CSV 列重排与标准化输出** | 2026-12-17 | `v0.4.0` | `2898cdc` | 新增 `normalize.mbt`（`CsvStreamParser` + `CsvNormalizer`）与 `normalize` CLI，支持 64 KiB 分块流式读写、跨块 CRLF/多行引号、行宽精确定位校验、默认值填充、分隔符转换与安全暂存发布；完成 100 万行大文件实测。 |
| **阶段 5：严格模式、防误放行与双平台 CI** | 2026-12-17 | `v0.5.0` | `4205574` → `475ca16` | 新增 `policy.mbt`（`CheckPolicy`、契约拼写纠错、疑似分隔符错配检测、零宽/控制字符与首尾空白拦截、最低匹配数与比例门禁）；补充生态定位与 Roadmap；在 CI 中新增 `windows-latest` 矩阵与 `System32\tar.exe` 兼容修复。 |
| **阶段 6：终审前对抗测试驱动的专项加固** | 2026-12-17 | `v0.6.0` | `d70ed0b` | 修复对抗实测暴露的 3 项 P0 与 2 项 P1 缺陷（标准化零匹配丢数、目录读取失败漏报、`diff` 别名歧义健全性、空巡检与 v2 历史报告绑定、CLI 缺参吞噬标志），覆盖率提升至 92.18%。 |
| **阶段 7：轻量巡检、双向绑定、无损重排与文档同步** | 2026-12-18 | `v0.7.0` – `v0.7.2` | `5cc64ec` → `f003679` | 新增 `bindings.mbt`（`PreparedContract::diff` / `diff --both`）、`reorder.mbt`（`CsvReorderer` 与位置参数无损列重排）与 `cmd/exportdrift/operations.mbt`（`scan --failures-only`）；修复首列规范名以 `U+FEFF` 开头复检丢字符问题，收敛文件发布为严格不覆盖的硬链接发布；`v0.7.1`–`v0.7.2` 补齐开发历程与 AI 协作可解释文档及一页式验收对照表并同步发布包清单。 |
| **阶段 8：终审收口加固、综合示例与 CI 门禁** | 2026-12-21 | `v0.7.3` | `0171dd6` | 为 `CsvStreamParser` / `CsvNormalizer` 补齐默认 64 KiB 表头 / 16 MiB 单记录上限与 `errdefer` + `closed` 防重入守卫；`parse_retry_report` 增加 `fail_on_empty` 校验；宿主 I/O 统一路径脱敏与 `EEXIST` 友好提示；`moon.mod` 声明 `supported_targets = "+js+wasm-gc"`；新增 `examples/workflow` 综合示例与 CI 90% 覆盖率门禁。 |
| **阶段 9：模块化拆分、独立 Python Oracle、生态集成与 0.8.1 加固** | 2026-12-22 ~ 2026-12-26 | `v0.8.0` – `v0.8.1` | `27a95ba` → `5c9e232` | 无损拆分 5 个大文件为职责清晰的小模块（公开 `.mbti` 零破坏）；新增纯 MoonBit 性质测试 `property_test.mbt`、零依赖 Python 标准库 `csv` Oracle、SQLite 入库门禁、可复现基准脚本与 `docs/stability.md`；`v0.8.1` 进一步加固批量重试策略继承、单列契约差异、流式输出表头上限与回调隔离，并验证 `moonc v1.0.0-rc3`。 |
| **阶段 10：纯 MoonBit 离线 HTML/SVG 可视化引擎** | 2026-12-30 | `v0.9.0` | `v0.9.0` | 新增纯 MoonBit 可视化引擎 `report_html.mbt`（`Report`/`BatchReport`/`ContractDiff`/`BindingDiff::format_html` 与四标签页实时演示 `render_demo_html`，内置 SVG 二分列映射与冲突连线图、SVG 环形图、实时筛选搜索与浅色/暗色主题切换），CLI 新增 `--html` 与 `demo --html` 子命令；全仓覆盖率升至 **97.02%**（CI 升级为 13 模块下限），MoonBit 占比升至 **93.35%**。 |

---

## 4. 关键缺陷发现、权衡与解决复盘

以下 9 个真实问题均在对抗测试、边界审查或跨平台 CI 中实际复现并完成闭环修复：

1. **`normalize` 零匹配静默丢弃全部输入数据（P0，`v0.6.0`）**
   - **复现**：当契约所有列可选且 `allow_extra: true` 时，对完全无关的 `product,price` CSV 执行默认 `normalize`，旧版本会静默丢弃原始列、写出仅含空白规范列的文件并返回退出码 `0`。
   - **修复**：引入 `CheckPolicy::normalize_default()`（默认 `allow_zero_matches: false`），严格区分真实匹配列 `mapped_columns` 与默认值填充列 `defaulted_columns`，禁止 `--default` 掩盖零匹配或虚增阈值；显式传 `--allow-zero-matches` 时在 JSON `warnings` 与文本 `WARNING:` 输出数据丢失告警。

2. **子目录读取失败导致 `batch` 误报全部通过（P0，`v0.6.0`）**
   - **复现**：目录中存在含不兼容文件的不可读子目录时，旧扫描器将其忽略并返回 `read_errors: 0, complete: true`（退出码 `0`）。
   - **修复**：将目录读取失败与扫描中途目录消失提升为一等报告字段 `ScanError`（对宿主根路径脱敏为 `<root>`），永不被文件过滤器隐藏；分离 `finished` 与 `scan_complete`，任一目录失败均使 `complete=false`、`all_compatible()=false` 并返回退出码 `1`，且支持 `--retry-from` 定向重扫恢复后的失败目录。

3. **`diff` 在 `allow_extra: true` 下错误判定 `Compatible`（P0，`v0.6.0`）**
   - **复现**：旧契约仅声明 `id` 且 `allow_extra: true`，新契约为 `id` 增加别名 `order_id`。真实文件 `id,order_id` 在旧契约通过、在新契约因 `ambiguous_column` 失败，但旧版 `diff` 判定 `Compatible`。
   - **修复**：基于 `check_header` 阻断充要条件重审双方向下 `allow_extra`、`enforce_order`、字段增删重命名与别名增删的交互判定，并用 **704 组穷举组合属性测试** 验证无健全性反例；在 `v0.7.0` 中进一步提供 `PreparedContract::diff` / `diff --both` 双向规范字段绑定检查。

4. **空巡检与不完整历史报告重试误放行（P1，`v0.6.0`）**
   - **复现**：筛选条件零命中时严格模式仍可能退出 `0`；对已取消、损坏或无失败项的历史报告执行 `--retry-from` 可能误报零任务通过。
   - **修复**：新增 `--fail-on-empty`（`--strict` 默认开启）及四类 `empty_reason`；批量报告升级为 v2 并绑定 128 位契约指纹、策略、筛选范围与执行模式（不含宿主绝对路径）；`parse_retry_report` 在启动 I/O 前拦截计数矛盾、取消/未完成、重复/越界路径及契约/策略变更。

5. **CLI 缺少参数值时静默吞噬 `--strict` 等后续标志（P1，`v0.6.0`）**
   - **复现**：执行 `batch a.json samples --name --strict --json` 时，`--name` 将 `--strict` 吞作筛选模式，导致严格模式失效且退出码为 `0`。
   - **修复**：统一各子命令参数解析层，拒绝空格后标志 token 吞噬、重复不可重复选项、重复同列 `--default`、布尔项 `=val` 与互斥冲突（统一退出码 `2` 且解析失败时不创建任何文件）；以 `--option=<value>` 与 `--` 无歧义支持连字符参数。

6. **首列规范名以 `U+FEFF` 开头时复检丢失字符（`v0.7.0`）**
   - **现象**：当首列规范名本身以 `U+FEFF` 开头时，无 BOM 写出后再重新读取会被误剥离前导字符。
   - **修复**：统一 `header.mbt`、`normalize.mbt` 与 `reorder.mbt` 的前导 BOM 边界处理，保证首列含 `U+FEFF` 时标准化与复检往返一致。

7. **不支持硬链接的文件系统上 `renameSync` 回退可能并发覆盖目标（`v0.7.0`）**
   - **现象**：原先在 `linkSync` 失败后先 `existsSync` 再 `renameSync` 存在 TOCTOU 并发覆盖窗口。
   - **修复**：在 `cmd/exportdrift/io.mbt` 中收敛为仅使用不覆盖已有目标的硬链接原子发布，不支持硬链接时直接返回错误并清理暂存文件。

8. **MoonBit 1.0-rc1 `String::compare` 短字典序陷阱（`v0.6.0`）**
   - **现象**：排序相对路径时，`String::compare` 按 shortlex（先比长度再比字典序）排列，导致 `"vanished"` 排在 `"restricted/nested"` 之前。
   - **修复**：实现确定性逐字符字典序比较器 `lex_compare`（见 `batch.mbt` 与 `cmd/exportdrift/main.mbt`）并用单元测试锁定顺序。

9. **Windows Git Bash 下 GNU `tar.exe` 误解析盘符导致 CI 解包失败（`475ca16`）**
   - **现象**：新增 `windows-latest` CI 矩阵后，Git Bash `PATH` 中的 GNU `tar.exe` 将 `D:\...` 盘符误识别为远程主机名。
   - **修复**：在 `scripts/check-package.mjs` 中于 Windows 平台优先调用 `%SystemRoot%\System32\tar.exe`（bsdtar），实现 Ubuntu 与 Windows 双平台打包验证全绿。

---

## 5. 可复现验证与质量快照（基于 `v0.9.0`）

以下数据均可在仓库根目录按 README 构建命令直接复现：

- **语言构成**：按 Git/LF 字节实测，MoonBit 源码占比 **93.35%**（44 个 `.mbt` 文件，545,007 字节 / 16,329 行；6 个 `.mjs` 构建/校验/基准脚本 17,479 字节；2 个 `.py` 独立 Oracle 与 SQLite 生态集成脚本 21,343 字节），未修改语言统计规则。
- **双后端、独立 Oracle 与端到端测试**：
  - `moon test --target js --deny-warn`：**176 / 176 通过**（另 `examples/workflow` **1 / 1**）
  - `moon test --target wasm-gc --deny-warn`：**125 / 125 通过**（另 `examples/workflow` **1 / 1**）
  - `node scripts/smoke.mjs`（真实 CLI 子进程端到端）：`cli_*_wbtest.mbt` **51 / 51 通过** + 3 项 Node.js 独立边界场景
  - `python3 scripts/verify_oracle.py`（独立 Python 标准库 `csv` 差分 Oracle，固定种子 `20261222`）：**40** 组随机标准化逐单元格核对 + **20** 组无损重排与逐字节幂等性 + **7** 类对抗样本 + **20** 组 `diff` 真实 CSV 交叉验证全部通过
  - `python3 examples/integrations/sqlite_pipeline.py`（零依赖 SQLite 端到端入库门禁）：合规导入 2 份、拦截 1 份脏导出、SQL 聚合总额精确核对通过
  - `node --test scripts/check-version.test.mjs`：**14 / 14 通过**
- **代码覆盖率（`moon coverage report -f full_summary`）**：全仓 **97.02%（3284 / 3385）**，纯核心库 13 模块 **98.52%（2401 / 2437）**（CI 设全仓 >= 95% + 13 核心模块逐模块下限），其中 `header.mbt`、`check.mbt`、`bindings.mbt`、`diff_model.mbt`、`diff.mbt` 均达 **100%**，`report_html.mbt` 达 **98.56%（683 / 693）**，`cmd_demo.mbt` 达 **100%**。
- **可视化端到端验证**：内置浏览器实测 `exportdrift demo --html` 离线页面全部 4 个标签页、SVG 二分列映射与冲突连线、SVG 环形图、批量筛选/关键词搜索及浅色/暗色主题切换，零控制台报错、零外部网络请求。
- **持续集成与发布包核验**：
  - GitHub Actions 在 `ubuntu-latest` 与 `windows-latest` 双平台、Node.js 22 & 24 上执行编译器版本检查、格式检查、双后端构建/测试、全仓 >= 95% + 13 模块覆盖率门禁、双示例运行、独立 Python `csv` Oracle、SQLite 集成、20 万行基准冒烟及解包重验；
  - Mooncakes 已连续发布至 `0.9.0`（`supported_targets = "+js+wasm-gc"`，文档、验收对照表与代码完全同步），并通过 `scripts/check-package.mjs` 逐字节核对打包清单。
