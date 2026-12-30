# ExportDrift · CSV 表头变更检查

> **English summary**: ExportDrift is a zero-dependency MoonBit library (`js` + `wasm-gc`) and CLI that gates recurring CSV imports against versioned JSON header contracts — catching missing/ambiguous columns, checking contract compatibility (`diff`), isolating batch directory failures (`batch`), streaming-normalizing columns with atomic no-overwrite publishing (`normalize`), and rendering self-contained offline HTML5/SVG visual reports (`--html` / `demo --html`). Verified with an independent Python stdlib `csv` differential oracle, SQLite end-to-end integration, and dual-platform CI on Ubuntu and Windows, and a JS coverage check on Ubuntu.

**快速导航**：[终审验收对照表](docs/acceptance.md) · [1.0 稳定性与入口选型](docs/stability.md) · [架构设计](docs/architecture.md) · [性能基准](docs/benchmarks.md) · [开发历程与 AI 可解释](docs/development-history.md) · [更新日志](CHANGELOG.md)

ExportDrift 是一个 MoonBit 库和命令行工具，在定期导入 CSV 前检查表头。它能按明确声明的别名识别合法改名，发现缺列、重名、额外列、顺序变更和多列争用同一字段，并给出下游可用的列位置映射。比如银行导出文件同时包含「交易编号」和 `Payment ID`，而两个名字都映射到同一个规范字段时，它会阻止导入脚本从两列中随意取一个。

## 快速开始

安装 [MoonBit 工具链](https://www.moonbitlang.com/download)（`moonc >= 1.0.0-rc3`）、Node.js 22.4+ 和 Git。以下命令下载源码并运行内置批量示例，无需安装 npm 依赖。

```sh
git clone https://github.com/alexander627gyx-dev/exportdrift.git
cd exportdrift
moon version --all
node scripts/check-version.mjs
moon run --target js examples/batch
```

[批量示例](examples/batch/main.mbt) 先读取一份契约，再逐份检查 CSV。第二份文件的引号未闭合，只跳过该文件，下一份仍可按别名导入。输出的索引从 0 开始。

```text
baseline: import id=0, amount=1
malformed: skip the CSV header has an unclosed quote
renamed: import id=1, amount=0
ambiguous: skip ambiguous_column
missing: skip missing_required
```

另提供覆盖后期核心能力的 [综合工作流示例](examples/workflow/main.mbt)（严格策略校验、`check_batch_with_policy` 失败隔离、`diff_contract_json` + `old.diff(newer)` 双向绑定、`normalize_csv` 默认值与分隔符转换、`reorder_csv` 无损重排）：

```sh
moon run --target js examples/workflow
moon run --target wasm-gc examples/workflow
```

### 一键打开可视化交互演练

从 0.9.1 开始，批量报告的通过率只统计已处理文件。演示中 5 个文件有 2 个通过（40%），另有 1 处目录故障，巡检范围仍不完整。契约变更页支持中文搜索，可展开查看原始诊断与迁移建议。

零外部网络依赖、纯 MoonBit 实时驱动生成的离线 HTML5 + 矢量 SVG 演示页（包含表头冲突 SVG 连线图、批量巡检环形图与实时筛选、契约演进差异、标准化前后表格对照与浅色/暗色主题切换）：

```sh
moon run --target js cmd/exportdrift -- demo --html /tmp/exportdrift-demo.html
```

> Windows PowerShell 可将输出路径替换为 `"$env:TEMP\exportdrift-demo.html"`，直接双击用浏览器打开。`check`、`batch` 与 `diff`（含 `--both`）同样支持 `--html <report.html>` 输出离线可视化报告。

## 构建和测试

在仓库根目录运行以下命令。最后一条命令还会启动实际 CLI 子进程，检查退出码、标准输出、标准错误和输出管道断开的行为。

```sh
node --test scripts/check-version.test.mjs
moon fmt --check
moon check --target js --deny-warn
moon check --target wasm-gc --deny-warn
moon build --target js
moon test --target js --deny-warn
moon test --target wasm-gc --deny-warn
node scripts/smoke.mjs _build/js/debug/build/cmd/exportdrift/exportdrift.js
python3 scripts/verify_oracle.py _build/js/debug/build/cmd/exportdrift/exportdrift.js
python3 examples/integrations/sqlite_pipeline.py _build/js/debug/build/cmd/exportdrift/exportdrift.js
moon build --target js --release --deny-warn
node scripts/benchmark.mjs --cli _build/js/release/build/cmd/exportdrift/exportdrift.js --rows 200000 --files 200
```

> Windows 上若使用 `python` 命令，可将上面两条 `python3` 替换为 `python`；所有验证与基准脚本均仅使用 Python 3 / Node.js 标准库，无需安装任何第三方依赖，结束后自动清理临时目录。

如需复现 CI 的覆盖率报告与 13 个核心模块逐模块下限门禁，请使用包含 `moon_cove.wasm` 的完整工具链，运行以下命令。报告统计进程内测试命中的覆盖点，不包括额外子进程的执行情况。

```sh
moon coverage clean
moon test --target js --deny-warn --enable-coverage
moon coverage report -f full_summary
```

## 使用 CLI

用合成样例验证合法变更和应拦截的歧义：

```sh
moon run --target js cmd/exportdrift -- snapshot examples/payments-baseline.csv
moon run --target js cmd/exportdrift -- check examples/payments-contract.json examples/payments-renamed.csv --json
moon run --target js cmd/exportdrift -- check examples/payments-contract.json examples/payments-broken.csv
moon run --target js cmd/exportdrift -- batch examples/payments-contract.json examples --exclude-name "*broken*" --json
moon run --target js cmd/exportdrift -- diff examples/payments-contract.json examples/payments-contract.json --json
moon run --target js cmd/exportdrift -- normalize examples/payments-contract.json examples/payments-renamed.csv --out /tmp/normalized.csv --delimiter semicolon --default note=N/A --json
moon run --target js cmd/exportdrift -- check examples/payments-contract.json examples/payments-broken.csv --html /tmp/check-broken.html
moon run --target js cmd/exportdrift -- demo --html /tmp/exportdrift-demo.html
```

> 提示：上面 `--out` / `--html` 示例使用临时路径以避免弄脏仓库工作区；Windows PowerShell 可替换为 `"$env:TEMP\..."`，验证后删除即可。

| 命令 | 预期结果 |
| --- | --- |
| `snapshot` | 输出严格的 JSON 契约，列默认必填、禁止额外列、要求相对顺序 |
| `check … payments-renamed.csv --json` | 三个规范字段分别映射到输入列 2、1、3，存在别名、额外列和重排，退出码为 0（支持 `--html <file>` 导出 SVG 映射连线报告） |
| `check … payments-broken.csv` | 两列都指向 `transaction_id`，且缺少 `amount`，退出码为 1（加 `--html <file>` 可直观查看红色冲突连线） |
| `batch … examples --exclude-name "*broken*" --json` | 递归扫描目录中符合筛选规则的 CSV，汇总各类状态并隔离单文件失败，全部兼容时退出码为 0（支持 `--html <file>` 导出环形图与筛选仪表盘） |
| `diff <old.json> <new.json> [--json]` | 结构化分析两份契约的字段、别名、必填性与策略变更并分级判定兼容性，存在破坏性变更时退出码为 1（支持 `--html <file>`，含 `--both`） |
| `normalize <contract.json> <csv> --out <out.csv>` | 流式将表头重写为规范名、按契约顺序重排数据列、填充缺失可选列默认值并转换分隔符，安全暂存后原子发布 |
| `demo --html <showcase.html> [--title <text>]` | 实时运行核心引擎生成四标签页离线交互演示 HTML（SVG 连线图 + 批量仪表盘 + 契约演进 + 标准化对照），退出码为 0 |

可将 `snapshot` 的标准输出保存为 UTF-8 JSON，再添加允许的 `aliases`，按需设置额外列和顺序规则。`snapshot` 接受 `comma`、`semicolon` 或 `tab` 作为可选分隔符。

### 0.7.0 新增的三种用法

在仓库根目录运行以下命令。第一条命令会找出示例目录中的冲突文件，因此预期退出码为 `1`。第二条命令对比同一契约，作为双向兼容的基准。第三条命令需要一个尚不存在的目标文件。

```sh
moon run --target js cmd/exportdrift -- scan examples/payments-contract.json examples --failures-only --json
moon run --target js cmd/exportdrift -- diff examples/payments-contract.json examples/payments-contract.json --both --json
moon run --target js cmd/exportdrift -- normalize examples/payments-contract.json examples/payments-renamed.csv reordered.csv
moon run --target js cmd/exportdrift -- check examples/payments-contract.json reordered.csv --json
```

**目录巡检**　`scan <contract.json> <dir> [--failures-only] [--json]` 按相对路径递归检查 CSV 表头，忽略扩展名大小写并跳过目录内的符号链接。单个文件或子目录读取失败时，继续处理其他文件。JSON 的 `files` 逐项给出 `path`、`status`、`report`、`error`。状态为 `compatible`、`drift` 或 `error`。加上 `--failures-only` 只列问题条目，`summary` 仍统计全部结果。示例中 2 份兼容、1 份冲突。出现读取或解析错误时返回 `2`，只有契约冲突时返回 `1`，全部通过或没有 CSV 时返回 `0`。需要筛选、严格策略或重试报告时请用 `batch`。

**双向兼容性**　`diff <old.json> <new.json> --both [--json] [--out <file>]` 同时检查两个方向的规范字段绑定。`backward_compatible` 要求旧契约接受的所有表头仍被新契约接受，已有规范字段仍指向原输入列。`forward_compatible` 交换新旧方向。分隔符改变按双向不兼容处理。规范名更换按删除旧列、添加新列处理。旧契约允许额外列时，给 `id` 增加别名 `key` 可能让合法的 `id,key` 出现歧义。`changes` 包含前后值、两个方向的影响，以及适用时从 0 开始的 `before_index`、`after_index`。终端位置从 1 开始。向后不兼容时返回 `1`，仅向前不兼容时返回 `0`。`--both` 与 `--direction`、`--fail-on-review` 互斥。原有的单向分级报告保持不变。

**保留输入列的重排**　`normalize <contract.json> <input.csv> <output.csv>` 使用规范名和契约顺序，可修复单纯的顺序冲突，保留允许的额外列并按原顺序追加，缺席的可选列不填充。零匹配、缺必填列、歧义等会阻止输出。需要填充、删列或转换分隔符时请使用原有的 `--out` 模式。位置参数模式按 64 KiB 分块读取 UTF-8，输入和输出表头各限 64 KiB，单条输入记录限 16 MiB，保留字段值，使用 CRLF 记录终止符。示例输出如下。

```csv
transaction_id,amount,settled_at,Currency
pay-001,42.50,2026-12-01,CNY
```

对于 `scan` 和位置参数重排，以连字符开头的路径请加 `./` 前缀。报告和 CSV 输出均须使用新路径，输出目录所在文件系统须支持硬链接。暂存文件名长度固定，目标文件名可用到文件系统允许的长度。若校验或写入失败，程序会清理暂存文件。

#### 推荐主入口 vs 轻量/兼容入口速查（详见 [docs/stability.md](docs/stability.md)）

| 对比维度 | 推荐主入口（完整/策略版） | 轻量 / 专用途入口 |
| --- | --- | --- |
| 目录巡检 | `batch`（筛选、`--strict`、`--fail-on-empty`、`--retry-from`、跟随文件符号链接，失败/扫描错误/空目录拦截退出 `1`） | `scan`（轻量汇总、`--failures-only`、跳过所有符号链接，读取/解析错误退出 `2`，空目录退出 `0`） |
| 契约差异 | `diff`（单向 `existing`/`downstream` 分级、`FieldRenamed`、`--fail-on-review`） | `diff --both`（双向绑定检查，仅向后不兼容退出 `1`，仅向前不兼容退出 `0`） |
| 列标准化 | `normalize --out`（默认 `LF` + 丢弃额外列、默认值填充、分隔符转换、`--strict`/`--json`） | `normalize <c> <in> <out>`（固定 `CRLF` + 保留额外列、不填充缺席可选列、无 `--json`） |

> 两种目录巡检均跳过目录符号链接以避免循环遍历。`0.8.x` 起上述主入口与兼容入口均受 [docs/stability.md](docs/stability.md) 的语义版本与弃用窗口保护。

MoonBit 库中可调用 `old.diff(newer)` 获取 `BindingDiff`，两个参数均为 `PreparedContract`。使用 `prepared.reorder_csv(csv)` 重排字符串，或为每份文件创建 `prepared.reorderer(header_limit=65536, record_limit=16777216)`，逐块调用 `feed(chunk)`，最后调用 `feed("", eof=true)`。每次返回完整记录，发生 `ReorderError` 时应丢弃该文件之前返回的所有片段。

### 批量巡检参数（`batch`）

```sh
exportdrift batch <contract.json> <dir> \
  [--ext <ext>] [--name <glob>] [--exclude-name <glob>] \
  [--path <glob>] [--exclude-path <glob>] \
  [--retry-from <report.json>] [--fail-on-empty] \
  [--out <file>] [--progress] [--strict] [--json]
```

- `--ext <ext>`：按扩展名筛选（大小写不敏感，可重复，默认 `.csv`；传入 `*` 表示不限扩展名）。
- `--name` / `--exclude-name`：按文件名 Glob 规则（`*`, `?`）包含或排除（可重复）。
- `--path` / `--exclude-path`：按相对 POSIX 路径 Glob 规则（`*`, `?`, `**`）包含或排除（可重复）。
- `--fail-on-empty`：筛选结果为 0 个文件时返回退出码 `1` 并标记 `empty_failed: true`（开启 `--strict` 时自动启用）。报告中通过 `empty_reason` 明确区分 `empty_directory`、`no_matching_files`、`all_filtered_out` 与 `scan_failed`。
- **目录读取失败隔离（0.6.0 加固）**：根目录或子目录读取失败（如权限不足、扫描中途目录被删除）会作为 `scan_errors`（相对路径与脱敏错误，不含本机绝对路径）正式纳入报告，且不会被任何筛选规则静默丢弃；其余可访问兄弟目录继续巡检。只要存在目录扫描失败，`summary.scan_complete` 与 `summary.complete` 均为 `false`，退出码为 `1`，禁止误报全部通过。
- `--retry-from <report.json>`：读取上一次保存的批量 JSON 报告（v2，兼容旧版 v1），校验报告完整性、计数一致性、相对路径安全性（拒绝绝对路径与 `..` 越界）、契约指纹（`contract_fingerprint`）与检查策略绑定，仅重检失败文件并重扫失败目录；不可与显式筛选参数混用，且不会将失败子集复检通过误报为全目录通过。严格模式下拒绝缺少指纹绑定的旧版 v1 报告。
- `--out <file>`：任务未被取消时，经同目录临时文件暂存并硬链接原子发布到目标路径（输出目录所在文件系统须支持硬链接）；默认禁止覆盖已有文件。被取消（退出码 `2`）时绝不发布部分报告。
- `--progress`：将逐文件巡检进度写入标准错误流，不影响标准输出 JSON。

重试 v2 报告时，CLI 要求 `--fail-on-empty` 的生效状态与原任务一致。原任务显式开启时，重试也要传入该选项。若设置不一致，CLI 返回 `2`。库函数 `parse_retry_report` 会检查保存的策略是否合法，并逐个核对失败文件是否符合原筛选条件。例如，原任务只选择 `*.csv` 时，报告中出现失败文件 `other.txt` 会使 CLI 返回 `2`。失败目录本身不受文件筛选规则限制。重试时，`total_discovered` 统计直接重试的失败文件和重扫发现的文件，按路径去重。应用原筛选条件后得到 `total_selected`。例如目录恢复后只有 TXT 文件，默认 CSV 筛选会报告 `no_matching_files`，而非 `empty_directory`。

`batch` 和 `diff` 的文本报告会转义字段中的换行、终端控制符和双向文本控制符，避免一个列名或文件名占用多行。解析 `--json` 输出后仍可取得原始值。

`extract_failed_paths` 仍接受仅包含 `results` 的旧格式。对于完整报告，它会核对处理数量、各状态计数和目录扫描结果。报告版本和计数必须精确等于整数，不能依靠浮点舍入通过校验。需要验证契约指纹和检查策略时，请使用 `parse_retry_report` 并传入 `current_policy`。

MoonBit 库的 `recheck_failed` 沿用上次的检查策略，调用 `recheck_failed_with_policy` 可显式切换。两者都保留原筛选条件和空任务保护，方便后续重扫失败目录。如果上次已取消、未执行完或因空任务失败，文件重试会原样返回该报告，请重新执行全量巡检。

### 契约差异与兼容性分析（`diff`，0.3.0 新增，0.6.0 健全性加固）

```sh
exportdrift diff <old-contract.json> <new-contract.json> \
  [--direction existing|downstream] [--fail-on-review] [--out <file>] [--json]
```

- `--direction existing`（默认）：校验**已有上游导出文件**在升级到新契约后是否继续兼容。
- `--direction downstream`：校验**按新契约生成的新导出文件**是否兼容仍使用旧契约的下游消费者。
- **兼容性健全性保障（0.6.0 加固）**：当旧契约允许额外列（`allow_extra: true`）时，新增别名、引入全新规范名重命名或新增含别名/受顺序约束的可选列均可能与历史额外列产生 `ambiguous_column` 或 `order_changed` 冲突，因此判定为 `ManualReview`（不再误判 `Compatible`）；当 `allow_extra: false` 且数学上可证明不破坏已有输入时继续保持 `Compatible`。
- 单向 `diff` 的 `FieldOrderChanged` 只比较两版均能对应的列。`old_value` 与 `new_value` 分别使用各自版本的名称，`fields` 按旧契约顺序列出所有相对位置发生变化的列，使用新规范名。仅插入或删除其他列不会触发调序报告。
- 来源契约禁止额外列时，单向 `diff` 会检查是否有两个名称（含别名）在两版中都分别指向不同列。若没有这样的组合，开启顺序检查本身不会破坏兼容性。例如，原契约只允许 `id`，新契约增加可选列 `memo` 并要求 `memo,id` 的顺序，原来的 `id` 仍可通过。
- 仅声明一列时，开启顺序检查不会改变合法表头。若来源契约还禁止额外列，合法的非空表头必然包含该列，因此仅将它从可选改为必填也保持兼容。
- 单向 `diff` 按 Unicode 码点计算规范化列名的长度和编辑距离。较长名称的长度 `n ≥ 4` 且编辑距离不超过 `max(2, floor(n / 3))` 时，会提示名称相近。名称相近仅提示人工复核，不会自动绑定字段。
- `--fail-on-review`：当存在需要人工确认的变更（如 `allow_extra=true` 下新增别名、不确定重命名候选 `rename_candidate` 或允许额外列时的字段删除）时返回退出码 `1`，用于更严格的 CI 门禁。
- `--out <file>`：以安全暂存方式（硬链接原子发布）将完整差异报告写出到新文件（拒绝覆盖已有文件，输出目录须支持硬链接）。

### 流式 CSV 标准化输出（`normalize --out`）

```sh
exportdrift normalize <contract.json> <input.csv> --out <output.csv> \
  [--extra keep|drop|reject] [--delimiter comma|semicolon|tab] \
  [--default <column=value>] [--line-ending lf|crlf] [--bom] \
  [--strict] [--allow-zero-matches|--no-zero-matches] \
  [--min-matched <n>] [--min-match-ratio <0..1>] [--json]
```

- **默认零匹配数据保护（0.6.0 加固）**：`normalize` 默认启用 `CheckPolicy::normalize_default()`（`allow_zero_matches: false`）。即使契约所有字段均为可选且 `allow_extra: true`，当输入 CSV 零规范列匹配时也会默认拒绝发布（退出码 `1`，不创建输出文件，不触碰源文件与已有目标文件），防止所有原始数据列被静默丢弃。`--default` 填充列不会掩盖零匹配，也不计入 `--min-matched` / `--min-match-ratio`。如确需零匹配转换，可显式传入 `--allow-zero-matches`，输出结果中会附带明确的数据丢失风险告警（JSON `warnings` 数组与文本 `WARNING:` 行）。
- `--out <output.csv>`：使用填充或转换选项时必填的目标文件。默认**禁止覆盖已有文件**，先流式写入同目录独占暂存文件并 `fsync`，全部校验无误后再经硬链接原子发布（输出目录须支持硬链接）。任何读取错误、行宽不匹配、契约不兼容或取消都会自动删除暂存文件且不损坏源文件。
- 两种标准化模式的输出表头上限均为 65,536 个 UTF-8 字节。计入 BOM、引号与字段内换行，不计记录终止符。超限时返回退出码 `2`，不生成目标文件。
- 如果输出只有一列，空字段会写成 `""`，避免跳过空行的读取器丢失整条记录。
- `--extra keep|drop|reject`：额外列处理策略（默认 `drop` 丢弃额外列；`keep` 追加在规范列之后；`reject` 拒绝任何额外列并返回退出码 `1`）。
- `--delimiter comma|semicolon|tab`：转换输出分隔符（默认沿用契约分隔符）。
- `--default <column=value>`：为缺失可选字段指定填充值（不同列名可重复；同一列名重复或未声明列名均返回退出码 `2`）。
- `--line-ending lf|crlf` 与 `--bom`：控制输出行尾格式及是否写入 UTF-8 BOM。

### 严格模式、命令行参数校验与连字符参数（0.5.0 / 0.6.0）

`check`、`batch` 与 `normalize` 共享同一套严格校验策略选项，可在自动化流程中避免因宽松契约、分隔符错配、隐形字符、拼写错误或漏写参数值导致的静默误放行：

```sh
exportdrift check <contract.json> <csv> --strict --min-matched 2 --min-match-ratio 0.5 --json
```

- `--strict`：开启严格模式，同时启用：
  - 禁止零匹配放行（`zero_matched_columns` 阻断，修复全可选 + `allow_extra=true` 契约放行无关文件的问题）；
  - 在 `batch` 中默认开启空任务保护（`--fail-on-empty`）与严格重试报告绑定（拒绝缺少契约指纹的旧版报告）；
  - 检测疑似分隔符配置错误（`suspected_delimiter_mismatch`，例如用逗号契约检查分号分隔文件导致整行被解析为单列）；
  - 拦截未匹配表头中的零宽/控制/双向控制字符（`invisible_char_header`）及首尾异常空白（`edge_whitespace_header`）；
  - 拒绝契约 JSON 中的任何未知字段以及契约内含不可见字符/首尾空白的名称。
- `--reject-unknown-fields`：单独要求契约 JSON 拒绝任何未知字段（默认宽松模式下仍会主动拦截疑似拼写错误如 `allow_extras`、`delimeter`、`requred` 并提示 `did you mean`，同时兼容 `description` 等元数据字段）。
- `--no-zero-matches` / `--allow-zero-matches`：显式控制零匹配表头是否阻塞（二者互斥，不可同时传入）。
- `--min-matched <n>` 与 `--min-match-ratio <0..1>`：设置最低真实匹配规范列数量与最低匹配比例（`min_matched_columns`、`min_match_ratio`）。按双精度数值直接比较，达到阈值即可通过。任意正阈值都会阻止零匹配。CLI 按原始十进制文本校验范围，超出 [0, 1] 或非零值下溢为零时返回退出码 `2`。
- **统一严格参数校验与连字符处理（0.6.0 加固）**：子命令统一拒绝缺失参数值、空值、无效数值、将后续标志（如 `--strict`、`--json`）误吞为前一个选项的值、重复的不可重复选项以及互斥选项组合；参数解析失败时直接返回退出码 `2` 且绝不创建任何输出文件或启动巡检。
  - 若选项值以 `-` 开头（如文件名筛选模式 `-*.csv` 或默认值 `-N/A`），请使用 `=` 形式传递：`--name=-*.csv`、`--default=note=-N/A`。
  - 若位置参数文件名以 `-` 开头（如 `-report.csv`），请在位置参数前加入 `--` 终止选项解析：`exportdrift snapshot -- -report.csv` 或 `exportdrift check contract.json -- -report.csv`。

### 退出码约定

- `0`：单文件 `check` 兼容、`batch` 完整通过（无失败文件、无目录扫描错误、无空任务拦截）、`scan` 无错误无漂移（含空目录）、`normalize` 校验并原子发布成功、`diff` 无破坏性变更（且在启用 `--fail-on-review` 时无人工确认项），或 `diff --both` 无向后不兼容（仅向前不兼容也返回 `0`）。
- `1`：存在契约漂移（`check` / `scan` 仅有漂移 / `normalize` 零匹配或 `--extra reject`）、`batch` 存在失败文件/目录扫描不完整/空任务失败，或 `diff` 检测到破坏性变更（或 `--fail-on-review` 检测到需人工确认变更）。
- `2`：参数无效/重复/冲突、契约或输入无效、无效或失配的重试报告、`scan` 出现读取或解析错误、读写失败、`--out` 目标已存在，或批次/标准化任务被取消（不会误报通过，也不会发布不完整输出）。

退出码为 `2` 时，诊断写入标准错误，输入文件错误会标明文件类型和路径。JSON 报告的位置从 0 开始，终端显示从 1 开始。下游应仅在 `compatible` 为 `true`（或批量结果 `status` 为 `Compatible`）时使用映射。

## 使用场景

| 数据来源 | 操作 | 预期结果 |
| --- | --- | --- |
| 财务平台每周导出流水 | 在契约中指定交易编号、金额和入账日期，登记已确认的中英文别名 | 正常切换导出语言可继续对账，编号重复或金额列丢失会拦截导入 |
| 仓库定期导出库存用于按位置同步 | 从一份已知正确的报表生成严格契约，每次同步前运行 `check` | 即使列名都保留，库存列顺序变化也会报错 |
| 多供应商月度报表接入 ETL | 登记每家供应商的列名变体，允许备注缺席，读取 JSON 映射 | 能兼容已约定的表头差异，并阻止新表头造成静默错列 |

## 契约格式

版本 1 包含 `version`、`delimiter`、`columns`、`allow_extra` 和 `enforce_order`。每列包含 `name`、`aliases`、`required`。`version` 的数值必须精确等于 `1`，例如 `1.00` 和 `10e-1` 均可，`1.0000000000000001` 会被拒绝。CLI 和库均允许契约 JSON 开头带一个 UTF-8 BOM。JSON 字段、规范名和别名不能重复。匹配区分大小写并保留空格，别名要显式声明。

`enforce_order` 只检查已匹配字段的相对顺序。允许的额外列可以插在中间，可选列可以缺席。空表头、空白列名、包含 NUL 的列名、重名和多列争用同一字段都会使检查失败。

空字符串和仅由 Unicode 空白字符组成的名称（包括全角空格和不换行空格）不能用作列名或别名，允许额外列时也一样。有效名称两端的空格保留并参与匹配。终端报告和错误消息会转义 Unicode 行分隔符、段落分隔符、C1 控制符和双向文本控制符。`snapshot` 和 `check --json` 保留原始名称。

契约类型错误会显示 JSON 路径，例如 `/columns/0/aliases/1: expected string` 表示第一列的第二个别名不是字符串。路径中的数组下标从 0 开始。别名冲突提示中的 `column` 和 `alias` 从 1 开始，同时标明重复声明和首次声明的位置。

如果契约错误或生成快照时的列名错误详情超过 512 个 Unicode 字符，CLI 会保留前 384 个和后 128 个字符，中间标记为 `[truncated]`。文件路径单独显示。此限制不影响 JSON 报告或正常的检查结果。

## 从 Mooncakes 安装库

在调用方的 MoonBit 项目根目录安装：

```sh
moon add alexander627gyx-dev/exportdrift@0.9.1
```

在调用方的 `moon.pkg` 中导入：

```text
import {
  "alexander627gyx-dev/exportdrift" @drift,
}
```

```moonbit
fn validate_export(contract_json : String, csv : String) -> @drift.Report raise {
  let contract = @drift.parse_contract(contract_json)
  let header = @drift.parse_header(csv, contract.separator())
  @drift.check_header(contract, header)
}
```

`Report.compatible` 为 `true` 时，`Report.mapping` 给出规范字段名、原始列名和从 0 开始的列索引。`Report.issues` 列出阻塞错误和允许的变化，`blocking` 为 `true` 表示必须拦截导入。

`header.mbt` 解析首个逻辑记录，支持 UTF-8 BOM、带引号的分隔符、转义引号和列名内换行。`contract.mbt` 校验契约，`check.mbt` 判断兼容性，`cmd/exportdrift` 提供本地文件和命令行适配。CLI 分段读取 CSV，找到首个完整逻辑记录后停止。CSV 表头上限为 64 KiB，包含 BOM 和引号内的换行，记录末尾的换行符另计。契约 JSON 上限为 4 MiB。数据类型、行内容及业务规则由下游导入流程检查。

### 用同一份契约检查多份 CSV

从 0.1.5 开始，可以用 `PreparedContract` 在批量导入前解析一次契约，复用规范名和别名索引。每次检查都会生成独立的报告。`prepared.contract()` 返回独立副本，修改其中的列或别名不会更改已建立的索引。需要修改列或别名时，仍可使用上面的 `parse_contract` 和 `check_header`，后者会校验修改后的契约。

```moonbit
fn validate_batch(
  contract_json : String,
  exports : Array[String],
) -> Array[Result[@drift.Report, @drift.HeaderError]] raise {
  let prepared = @drift.PreparedContract::parse(contract_json)
  exports.map(csv => {
    Ok(prepared.check_csv(csv)) catch {
      error => Err(error)
    }
  })
}
```

契约无效时，整个批次在开始前报错。契约有效时，每份输入按原顺序对应一个结果。表头语法错误会返回 `Err`，缺列等契约冲突会返回 `Ok(report)` 且 `report.compatible` 为 `false`。只有 `Ok(report)` 且 `report.compatible` 为 `true` 时才可使用映射。

0.1.6 新增的 `prepared.check_csv(csv)` 使用契约中的分隔符解析首条逻辑记录并检查表头。如果已有拆分好的列名，可以直接调用 `prepared.check_header(header)`。

CSV 语法错误的位置从 1 开始，按 Unicode 码点计数，跳过开头的 BOM。用于截取原文的 `header_length` 仍计入 BOM。比如带 BOM 的 `中🧾"` 在第 3 个字符处出现意外引号。

### 分块查找表头边界（0.1.6 新增）

对于流式输入，可以用 `HeaderScanner` 在多个文本块之间保留引号状态。每次只传入新解码的文本，按文件分别创建扫描器。返回 `None` 时继续读取，返回 `Some(n)` 时停止。若最后一块没有记录终止符，传入 `eof=true` 完成检查。

```moonbit
fn header_size() -> Int32? raise {
  let scanner = @drift.HeaderScanner::new(Comma)
  // 引号内换行，第一块尚未结束表头
  ignore(scanner.feed("\"备注\n"))
  // 第二块包含记录终止符和第一条数据，返回 Some(10)
  scanner.feed("跨行\",id\r\n1,2")
}
```

长度按 Unicode 码点计算，包含文件开头的 BOM，不含记录终止符。扫描器只保存解析状态。需要列名时，保留已读取的文本并调用 `parse_header`。

### 统一批量检查引擎与失败重检（0.2.0 新增）

从 0.2.0 开始，核心库提供统一的 `PreparedContract::check_batch`、`PreparedContract::recheck_failed`、`BatchFilter` 与 `CancellationToken`，原生支持 JavaScript 与 Wasm GC 双后端，能够隔离单文件读取或解析错误、上报进度、支持取消与失败重检：

```moonbit
fn inspect_exports(
  contract_json : String,
  paths : Array[String],
  load : (String) -> @drift.BatchInput,
) -> @drift.BatchReport raise {
  let prepared = @drift.PreparedContract::parse(contract_json)
  let filter : @drift.BatchFilter = {
    ..@drift.BatchFilter::default(),
    exclude_paths: ["**/archive/**"],
  }
  let token = @drift.CancellationToken::new()
  prepared.check_batch(paths, load, filter~, cancel=token)
}
```

### 契约版本差异分析（0.3.0 新增）

使用 `diff_contracts` 或 `diff_contract_json` 比较两份 JSON 契约，区分 `Compatible`、`ManualReview` 与 `Breaking` 变更并给出迁移建议：

```moonbit
fn check_contract_upgrade(old_json : String, new_json : String) -> @drift.ContractDiff raise {
  @drift.diff_contract_json(old_json, new_json, direction=ExistingExports)
}
```

### 流式 CSV 列重排与标准化（0.4.0 新增）

`CsvNormalizer` 会在创建时拒绝含 NUL 的默认值，错误信息只标出列名。它会复制默认值配置，每次调用 `stats()` 都会返回独立的表头和警告列表。每份输入使用独立的 `CsvStreamParser` 或 `CsvNormalizer`。传入 `eof=true`、发生错误或取消后，该实例会关闭。请勿在回调中再次调用同一实例的 `feed`。如果处理失败，请丢弃该文件已输出的全部片段。

使用 `CsvNormalizer` 以增量分块方式转换任意大小的 CSV，或使用 `PreparedContract::normalize_csv` 一步完成内存转换：

```moonbit
fn rewrite_to_semicolon(contract_json : String, csv : String) -> String raise {
  let prepared = @drift.PreparedContract::parse(contract_json)
  let opts : @drift.NormalizeOptions = {
    ..@drift.NormalizeOptions::default(),
    extra_columns: Drop,
    output_delimiter: Some(Semicolon),
    defaults: Map([("note", "N/A")]),
  }
  let (normalized, _stats) = prepared.normalize_csv(csv, options=opts)
  normalized
}
```

### 严格策略校验与契约审计（0.5.0 新增）

使用 `PreparedContract::parse_strict`、`audit_contract_json` 与 `check_header_with_policy` / `check_csv_with_policy` 在 SDK 中获得与 CLI 完全一致的防误放行保障：

```moonbit
fn strict_validate(contract_json : String, csv : String) -> @drift.Report raise {
  let prepared = @drift.PreparedContract::parse_strict(contract_json)
  let policy : @drift.CheckPolicy = {
    ..@drift.CheckPolicy::strict(),
    min_matched_columns: Some(2),
    min_match_ratio: Some(0.5),
  }
  prepared.check_csv_with_policy(csv, policy)
}
```

### 纯 MoonBit 离线 HTML/SVG 可视化报告（0.9.0 新增）

核心库提供 `Report::format_html`、`BatchReport::format_html`、`ContractDiff::format_html`、`BindingDiff::format_html` 与 `render_demo_html`，原生支持 `js` 与 `wasm-gc` 双后端、零外部资源依赖并严格防 XSS：

```moonbit
fn visual_report(contract_json : String, csv : String) -> String raise {
  let prepared = @drift.PreparedContract::parse_strict(contract_json)
  let header = @drift.parse_header(csv, prepared.separator())
  let report = prepared.check_header_with_policy(header, @drift.CheckPolicy::strict())
  report.format_html(header=Some(header), contract=Some(prepared.contract()))
}
```

## 相关项目与差异

ExportDrift 的定位非常明确：**专注定期 CSV 导入前的表头契约门禁、契约版本演进分析，以及基于已确认契约的流式列标准化与安全发布**。它与常见 CSV 解析库或通用数据校验框架是**组合互补**而非替代关系：

| 项目类型 / 代表工具 | 主要职责 | 与 ExportDrift 的差异与协作方式 |
| --- | --- | --- |
| **通用 CSV 解析库**（如 MoonBit 生态中的 NyaCSV 等） | 通用 CSV 读写、行记录解析与序列化 | ExportDrift 不以通用 CSV 解析器为目标；它围绕「表头契约 + 别名映射 + 多列歧义拦截」构建门禁，可在导入前先由 ExportDrift 验证或标准化列结构，再交由通用 CSV 解析库处理业务数据 |
| **通用数据质量与表格模式框架**（如 Frictionless Data） | 全表单元格数据类型、值域、外键与多格式数据包校验 | ExportDrift 不做全表单元格类型/业务规则校验，从而保持导入前检查极快（单表头 64 KiB 截断扫描、百余万行流式常量内存列重排），适合作为 Frictionless 或数仓入库前的轻量表头门禁与契约演进层 |
| **端到端数据桥接 / ETL 平台**（如 DataBridge 等数据管道工具） | 跨数据源抽取、复杂行级转换、多目标加载编排 | ExportDrift 是零外部依赖的嵌入式 MoonBit 库（支持 `js` 与 `wasm-gc`）和独立离线 CLI，聚焦解决定期导出 CSV 在进入 ETL 管道前的表头静默漂移、别名冲突与破坏性契约变更，可直接嵌入现有 ETL 流水线或 CI 门禁 |

简言之：**先用 ExportDrift 守住表头契约、演进兼容与规范列输出，再交由下游 CSV 解析器、类型校验框架或 ETL 管道完成入库与业务加工。**

### 端到端生态集成与 CI 门禁模板

- **SQLite 入库门禁（零外部依赖）**：[examples/integrations/sqlite_pipeline.py](examples/integrations/sqlite_pipeline.py) 演示在入库 SQLite 前调用 `exportdrift normalize --strict --out` 拦截含歧义/缺列的 `payments-broken.csv`，并将正常与改名导出统一标准化写入 `payments` 表后执行 SQL 聚合验证：
  ```sh
  python3 examples/integrations/sqlite_pipeline.py _build/js/debug/build/cmd/exportdrift/exportdrift.js
  ```
- **独立 Python 标准库 `csv` 差分 Oracle**：[scripts/verify_oracle.py](scripts/verify_oracle.py) 用 Python 标准库 `csv` 对随机多语言/BOM/CRLF/跨行引号 CSV 做逐单元格差分对照、无损重排幂等性校验与 `diff` 健全性交叉验证。
- **可直接复制的 GitHub Actions 门禁模板**：[examples/integrations/github-actions-gate.yml](examples/integrations/github-actions-gate.yml) 展示如何在下游数据仓库 PR 中自动运行 `diff --fail-on-review` 与 `batch --strict --fail-on-empty --out` 并归档审计报告。

## 已知限制

- 仅支持契约版本 `1` 与三种显式分隔符（`comma`、`semicolon`、`tab`）。
- 仅支持 UTF-8 编码文本（可选文件开头单个 UTF-8 BOM）；非 UTF-8 编码会被报告为读取错误。
- `check` / `batch` / `scan` / `snapshot` 读取单个表头的字节上限为 64 KiB，契约 JSON 上限为 4 MiB；`normalize` 通过 64 KiB 流式读写支持远大于内存的 CSV 文件，并默认限制输入表头 64 KiB、单条逻辑记录 16 MiB（`CsvNormalizer::new` 与 `PreparedContract::reorderer` 均支持自定义上限）。
- 所有文件写出（`check --html`、`batch --out/--html`、`diff --out/--html`、`demo --html`、`normalize --out` 与位置参数 `normalize`）统一采用不覆盖已有目标的硬链接原子发布；在 exFAT、FAT32 或部分不支持硬链接的网络文件系统上会直接报错并清理暂存文件，不回退到可能产生并发覆盖风险的 `rename`。
- `batch` 与 `scan` 均跳过目录符号链接以避免循环遍历；`batch` 跟随文件符号链接而 `scan` 跳过文件符号链接。
- CLI 依赖 Node.js 22.4+（使用 `process.getBuiltinModule`）；核心库（表头解析、契约校验、批量引擎、契约差异、双向绑定、流式标准化、无损列重排与严格策略）纯 MoonBit 实现，并在 `moon.mod` 中显式声明 `supported_targets = "+js+wasm-gc"`。

## Roadmap

基于上述真实边界，后续演进方向聚焦在以下非冗余能力：

- **编码适配扩展**：在保持默认严格 UTF-8 语义的前提下，评估以显式选项支持常见历史报表编码（如 GB18030 / UTF-16）转码接入。
- **契约版本 2 演进**：在需要引入列级附加元信息或扩展配置时平滑支持版本升级，并保持与版本 1 契约的双向 `diff` 兼容分析。
- **多后端宿主适配**：在 MoonBit 原生文件系统接口成熟后，评估提供不依赖 Node.js 的原生 CLI 构建目标，同时继续保持核心库 `js` 与 `wasm-gc` 双后端零依赖。
- **批量标准化流水线**：结合 `batch` 失败隔离模型与 `normalize` 原子发布机制，提供目录级批量标准化与失败清单定向续跑。

更多验收对照、1.0 稳定性策略、架构说明、性能测试数据、开发历程与 AI 协作透明说明、版本记录请参见 [docs/acceptance.md](docs/acceptance.md)、[docs/stability.md](docs/stability.md)、[docs/architecture.md](docs/architecture.md)、[docs/benchmarks.md](docs/benchmarks.md)、[docs/development-history.md](docs/development-history.md) 与 [CHANGELOG.md](CHANGELOG.md)。

## 开发历程与 AI 协作透明说明

项目使用 AI 编程助手辅助实现、重构与边界测试。此前各版本的开发记录和分工见 [开发历程](docs/development-history.md)。可视化更新见 [更新日志](CHANGELOG.md)。

`0.9.0` 的本地验证包括 176 项 JS 测试、125 项 Wasm GC 测试和 51 项 CLI 子进程测试（另含 `examples/workflow` 双后端测试、87 项 Python `csv` Oracle 核验与 SQLite 端到端集成）。MoonBit 全仓覆盖率为 **97.02%**（3284/3385，其中 `report_html.mbt` 98.56%）。按仓库中 `.mbt`、`.mjs` 和 `.py` 文件的 LF 字节数统计，MoonBit 占 **93.35%**（44 个 `.mbt` 文件）。复现命令见 [验收对照表](docs/acceptance.md)。

## 验证和发布

GitHub Actions 在 `ubuntu-latest` 与 `windows-latest` 双平台矩阵上检查编译器版本、代码格式、构建 CLI、运行 `js` 与 `wasm-gc` 双后端测试以及 16,000 列宽表头等回归测试。同一个 JavaScript 构建产物会在 Node.js 22 和 24 上执行冒烟测试。CI 还会在 Ubuntu（`unzip`）与 Windows（`tar.exe`）上分别将 Mooncakes ZIP 解包到临时目录，确认 README 和许可证存在，再使用包内源码重新构建并运行示例与 CLI 冒烟。通过后可从 CI 的 `exportdrift-mooncakes-ubuntu-latest` 与 `exportdrift-mooncakes-windows-latest` 附件下载打包结果。Mooncakes 发布流程在上传前复用这套验证。

本地先运行 `moon info --target js` 生成接口文件，再运行 `moon package`。将生成的 ZIP 路径传给 `node scripts/check-package.mjs` 即可复现解包验证。Windows 使用系统 `tar.exe`，其他系统使用 `unzip`。脚本在解压前拒绝重复、缺失或清单以外的条目，解压后再次核对文件清单，并将源码、测试、示例、文档以及库、CLI 和批量示例的接口文件与本地项目逐字节比较。增删发布文件时请同步更新脚本中的 `expected` 清单。

## 开源与参考

原始实现，采用 [MIT 许可证](LICENSE)。引号和转义规则参考 [RFC 4180](https://www.rfc-editor.org/rfc/rfc4180)，另外支持分号和制表符格式。仓库样例均为合成数据。生产代码使用 MoonBit 标准库，文件读取与终端输出通过 JavaScript FFI 对接 Node.js 内置模块。
