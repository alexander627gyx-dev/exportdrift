# ExportDrift 0.9.1 终审验收与复现

[GitHub Release](https://github.com/alexander627gyx-dev/exportdrift/releases/tag/v0.9.1) · [双平台 CI](https://github.com/alexander627gyx-dev/exportdrift/actions/workflows/ci.yml) · [Mooncakes 0.9.1](https://mooncakes.io/docs/alexander627gyx-dev/exportdrift@0.9.1)

ExportDrift 在 CSV 入库前检查表头。它按契约识别别名，拒绝歧义映射，支持批量巡检、契约差异分析、流式标准化以及纯 MoonBit 离线 HTML5/SVG 可视化报告。业务字段的取值与类型仍由下游验证。

## 送审环境复核

送审分支 `main` 要求 `moonc >= 1.0.0-rc3`。Windows 与 Ubuntu CI 均运行下列版本测试和编译器检查。请在送审快照的仓库根目录复现，已发布的 `v0.9.1` 标签和 Mooncakes 包保留原内容。

```sh
moon version --all
node --test scripts/check-version.test.mjs
node scripts/check-version.mjs
```

本地使用 `moonc v1.0.0-rc3+59b6157b9` 验证。检查脚本读取 `moonc -v`，拒绝 rc1、rc2、冲突版本和失败的命令，接受 rc3、更高编号的候选版及后续正式版。仍需 Node.js 22.4 或更新版。

## 先看一次可视化演练与实际导入

在源码根目录运行以下命令即可一键生成包含 SVG 列映射冲突连线图、批量巡检环形图、契约差异和标准化对照的离线交互页面，并验证 SQLite 端到端入库门禁（Windows 可将 `/tmp/exportdrift-demo.html` 换为 `"$env:TEMP\exportdrift-demo.html"`，用 `python` 代替 `python3`）：

```sh
moon run --target js cmd/exportdrift -- demo --html /tmp/exportdrift-demo.html
moon run --target js examples/batch
moon build --target js
python3 examples/integrations/sqlite_pipeline.py _build/js/debug/build/cmd/exportdrift/exportdrift.js
```

用浏览器打开生成的 `exportdrift-demo.html` 可离线交互查看全部四类可视化视图；批量示例应跳过引号未闭合的输入，继续识别改名后的两列；SQLite 示例应导入两份合规文件，拦截一份异常文件，最终写入 2 行，金额合计 85.00。

## 1. 九项验收依据

### 0.9.1 报告回归检查

用下方命令生成演示页。在批量巡检页确认通过率为 2/5（40%），另列 1 处目录故障，保留范围不完整提示。在契约演进页搜索“争用”或 `alias_added`，两者都应找到同一条变更，并可展开原始诊断。零文件和 12 类变更的回归用例见 [报告测试](../report_html_test.mbt)。

### 0.9.0 历史基线

以下数据对应 `v0.9.0`（2026-12-30）。精确复现时请检出标签 `v0.9.0`。

| 验收项 | 证据与复核方法 |
| --- | --- |
| MoonBit 实现与编译器 | [模块清单](../moon.mod) 声明 JS 与 Wasm GC。历史验证使用过 rc1 和 rc3。当前送审最低版本为 `moonc 1.0.0-rc3`。44 个 `.mbt` 文件，按 `.mbt`、`.mjs`、`.py` 的 LF 字节数统计，MoonBit 占 **93.35%**（545,007 / 583,829 字节）。 |
| 公开仓库与提交 | [版本历史](https://github.com/alexander627gyx-dev/exportdrift/commits/main/) 截至 `v0.9.0` 共 41 次提交。[更新日志](../CHANGELOG.md) 记录各阶段演进、0.8.1 加固与 0.9.0 可视化引擎。 |
| 源码结构与核心功能 | [架构](architecture.md) 与 [接口约定](stability.md) 说明 SDK、可视化引擎 [report_html.mbt](../report_html.mbt) 和 CLI 分工。核心库零第三方包依赖，离线可视化无需外部 CDN。 |
| 安装与使用 | [README](../README.md) 给出包安装、示例、参数、`--html` / `demo --html` 与退出码。CLI 需要 Node.js 22.4+。文件发布依赖硬链接，目标存在或文件系统不支持时会报错。 |
| 持续集成 | [工作流](../.github/workflows/ci.yml) 在 Ubuntu 和 Windows 调用[共享检查步骤](../.github/actions/verify/action.yml)。两平台均运行检查、构建、测试、Python Oracle、SQLite 集成、20 万行基准与打包解包校验；Ubuntu 另检查全仓 95% 下限及 **13 个核心模块**各自的覆盖率下限（含 `report_html.mbt >= 95%`）。 |
| 可运行示例与可视化 | [批量检查](../examples/batch/main.mbt) 与 [完整工作流](../examples/workflow/main.mbt) 在双后端各运行一次；`demo --html` 一键输出实时交互可视化页面，`check`/`batch`/`diff` 均支持 `--html`。 |
| 核心路径测试 | Wasm GC **125/125**，JS **176/176**（另 `examples/workflow` 双后端各 1/1）。JS 覆盖点 **3,284/3,385（97.02%）**，其中 `report_html.mbt` **98.56%**、`cmd_demo.mbt` **100%**。真实 CLI 子进程复跑 **51/51**。Python CSV 对照覆盖 40 组标准化、20 组重排与幂等性、7 类边界输入、20 组契约对比。 |
| 注册表发布 | 发布至 `alexander627gyx-dev/exportdrift@0.9.0`（`build_status: success`），并在仓库外全新工程安装验证 JS / Wasm GC 双后端运行与逐字节内容一致。 |
| 许可证与来源 | [MIT 许可证](../LICENSE) 与模块声明一致。[开发历程](development-history.md) 记录实现选择、AI 辅助范围和回归验证。 |

### 从注册表验证 SDK

在标签源码根目录执行以下 POSIX shell 命令。示例目录只复制调用方代码和包配置，依赖由 Mooncakes 安装。源码根目录以外的路径可防止本地源码参与模块解析。

```sh
consumer=$(mktemp -d) || exit 1
mkdir "$consumer/app"
cp examples/workflow/moon.pkg examples/workflow/main.mbt "$consumer/app/"
(
  set -e
  cd "$consumer"
  printf '%s\n' 'name = "review/consumer"' > moon.mod
  moon add alexander627gyx-dev/exportdrift@0.9.1
  moon run app --target wasm-gc --release --deny-warn
  moon run app --target js --release --deny-warn
)
```

两次均应输出 `strict: compatible=true, matched=2` 和 `diff: impact=ManualReview, backward=false, forward=false`。示例刻意包含一个解析错误与一个读取错误，批处理仍应完成。验证后可清理本次创建的消费工程。

## 2. 源码完整复现


在仓库根目录运行以下命令。性能冒烟使用 20 万行和 200 个文件，历史测量的规模和运行环境见[性能记录](benchmarks.md)。

```sh
# 1. 工具链与版本检查脚本
moon version --all
node scripts/check-version.mjs
node --test scripts/check-version.test.mjs

# 2. 格式检查、双后端类型检查与全量测试（含纯 MoonBit 性质测试）
moon fmt --check
moon check --target js --deny-warn
moon check --target wasm-gc --deny-warn
moon test --target js --deny-warn
moon test --target wasm-gc --deny-warn

# 3. 覆盖率报告（全仓 >= 95% 且 13 核心模块达标）
moon coverage clean
moon test --target js --deny-warn --enable-coverage
moon coverage report -f full_summary

# 4. 可运行示例（JS + Wasm GC 双后端）、可视化演示、CLI 冒烟、独立 Python csv Oracle、SQLite 集成与基准冒烟
moon run --target js examples/batch
moon run --target wasm-gc examples/batch
moon run --target js examples/workflow
moon run --target wasm-gc examples/workflow
moon test --target js examples/workflow --deny-warn
moon test --target wasm-gc examples/workflow --deny-warn
moon build --target js
node scripts/smoke.mjs _build/js/debug/build/cmd/exportdrift/exportdrift.js
python3 scripts/verify_oracle.py _build/js/debug/build/cmd/exportdrift/exportdrift.js
python3 examples/integrations/sqlite_pipeline.py _build/js/debug/build/cmd/exportdrift/exportdrift.js
moon build --target js --release --deny-warn
node scripts/benchmark.mjs --cli _build/js/release/build/cmd/exportdrift/exportdrift.js --rows 200000 --files 200

# 5. Mooncakes 发布包打包、逐字节清单核对与解包重建验证
moon info --target js
moon package
node scripts/check-package.mjs _build/publish/alexander627gyx-dev-exportdrift-0.9.1.zip
```

---

## 3. 关键高风险场景与回归测试锚点

针对定期 CSV 导入中最易静默放行或损坏数据的边界，均可直接在对应测试位置查证：

| 高风险场景 / 已修复缺陷 | 核心实现 | 对应自动化测试锚点 |
| --- | --- | --- |
| **纯 MoonBit 离线 HTML/SVG 可视化报告、防 XSS 与原子不覆盖发布** | [可视化引擎](../report_html.mbt) · [demo 命令](../cmd/exportdrift/cmd_demo.mbt) | [HTML/XSS/SVG 测试](../report_html_test.mbt#L2) · [CLI --html 测试](../cmd/exportdrift/cli_html_wbtest.mbt#L2) |
| 失败文件重试沿用原策略，目录恢复后仍拦截空任务 | [批量重试](../batch_retry.mbt) | [沿用策略](../batch_test.mbt#L551) · [空目录重扫](../cmd/exportdrift/cli_batch_wbtest.mbt#L541) |
| 单列顺序变化保持兼容，匹配比例越界或下溢时拒绝执行 | [契约差异](../diff.mbt) · [检查策略](../policy.mbt) | [单列契约](../diff_test.mbt#L576) · [阈值边界](../cmd/exportdrift/cli_diff_args_wbtest.mbt#L498) |
| 单列空值保留为 `""`，最后一次回调取消仍返回失败，输出表头超限时不发布 | [流式标准化](../normalize.mbt) | [取消](../normalize_test.mbt#L466) · [单列空值](../normalize_test.mbt#L486) · [输出表头](../cmd/exportdrift/cli_normalize_scan_wbtest.mbt#L549) |
| **独立 Python `csv` 差分、随机分块等价与往返性质**（40 组标准化 + 20 组重排幂等 + 20 组 `diff` 真实 CSV 交叉） | `normalize.mbt` / `reorder.mbt` / `diff.mbt` | [verify_oracle.py](../scripts/verify_oracle.py)、[property_test.mbt](../property_test.mbt#L42)、[property_test.mbt](../property_test.mbt#L179) |
| **SQLite 端到端入库门禁**（拦截歧义/缺列导出、标准化合规导出入库并聚合核对） | `cmd/exportdrift/cmd_normalize.mbt` | [sqlite_pipeline.py](../examples/integrations/sqlite_pipeline.py) |
| **`normalize` 零匹配静默丢数防护**（默认值不可掩盖零匹配、显式 `--allow-zero-matches` 告警） | `policy.mbt` / `normalize.mbt` | [normalize_test.mbt](../normalize_test.mbt#L176)、[cli_normalize_scan_wbtest.mbt](../cmd/exportdrift/cli_normalize_scan_wbtest.mbt#L92) |
| **`CsvNormalizer` 上限与关闭防重入守卫**（默认 64 KiB 表头 / 16 MiB 单记录、`errdefer` + `closed` 守卫） | `normalize.mbt` / `cmd/exportdrift/io_publish.mbt` | [normalize_test.mbt](../normalize_test.mbt#L377)、[cli_normalize_scan_wbtest.mbt](../cmd/exportdrift/cli_normalize_scan_wbtest.mbt#L464) |
| **目录读取失败隔离与 9 类真实故障恢复**（`scan_errors` 永不被过滤器隐藏、`--retry-from` 重扫失败目录） | `batch.mbt` / `cmd/exportdrift/io_scan.mbt` | [batch_test.mbt](../batch_test.mbt#L167)、[cli_batch_wbtest.mbt](../cmd/exportdrift/cli_batch_wbtest.mbt#L184) |
| **契约差异分析双方向健全性**（`allow_extra=true` 别名冲突阻断 + **704 组穷举组合属性测试** + 双向绑定校验） | `diff.mbt` / `bindings.mbt` | [diff_test.mbt](../diff_test.mbt#L222)、[diff_test.mbt](../diff_test.mbt#L362)、[bindings_test.mbt](../bindings_test.mbt#L65)、[cli_diff_args_wbtest.mbt](../cmd/exportdrift/cli_diff_args_wbtest.mbt#L176) |
| **空巡检拦截与 v2 历史报告指纹/`fail_on_empty`/路径安全绑定**（检查路径、计数和策略的一致性） | `contract.mbt` / `batch_retry.mbt` | [batch_test.mbt](../batch_test.mbt#L212)、[batch_test.mbt](../batch_test.mbt#L262)、[batch_test.mbt](../batch_test.mbt#L449)、[cli_batch_wbtest.mbt](../cmd/exportdrift/cli_batch_wbtest.mbt#L411) |
| **CLI 缺参防吞噬 `--strict`、重复/互斥选项与连字符参数**（`--opt=val` 与 `--`） | `cmd/exportdrift/args.mbt` | [cli_diff_args_wbtest.mbt](../cmd/exportdrift/cli_diff_args_wbtest.mbt#L220)、[cli_diff_args_wbtest.mbt](../cmd/exportdrift/cli_diff_args_wbtest.mbt#L408) |
| **流式无损列重排、首列 `U+FEFF` 保护与硬链接原子发布防覆盖** | `reorder.mbt` / `cmd/exportdrift/io_publish.mbt` | [reorder_test.mbt](../reorder_test.mbt#L71)、[cli_normalize_scan_wbtest.mbt](../cmd/exportdrift/cli_normalize_scan_wbtest.mbt#L328)、[cli_normalize_scan_wbtest.mbt](../cmd/exportdrift/cli_normalize_scan_wbtest.mbt#L350) |
| **16,000 列超宽表头、跨块 UTF-8 与 64 KiB 表头上限** | `header.mbt` / `cmd/exportdrift/io_scan.mbt` | [cli_core_wbtest.mbt](../cmd/exportdrift/cli_core_wbtest.mbt#L45)、[cli_core_wbtest.mbt](../cmd/exportdrift/cli_core_wbtest.mbt#L161) |
