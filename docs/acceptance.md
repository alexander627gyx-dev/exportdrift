# ExportDrift 终审验收对照表

本文档是一页式客观验收索引，将各项核验维度映射到仓库内源码、文档、CI 证据与可直接在本地复现的命令，便于快速逐项核查。

---

## 1. 核心核验对照总表

| 核验维度 | 仓库与公开证据位置 | 本地复现命令 | 实测基线（`v0.7.3`） |
| --- | --- | --- | --- |
| **MoonBit 实现与编译器版本** | 24 个 `.mbt` 源文件（纯 MoonBit 核心库 + 最小化 JS 宿主 I/O）、[scripts/check-version.mjs](../scripts/check-version.mjs) | `moon version --all`、`node scripts/check-version.mjs` | `moonc >= 1.0.0-rc1`；按 LF 字节统计 MoonBit 占比 **97.25%**（395,901 / 407,087 字节，未修改语言统计规则） |
| **公开仓库与提交记录** | GitHub 公开仓库、[CHANGELOG.md](../CHANGELOG.md)、[docs/development-history.md](./development-history.md) | `git log --oneline` | `2026-12-04` 起 **36 个有效提交**，演进清晰无空提交 |
| **核心功能与模块结构** | 核心库 `header.mbt` / `contract.mbt` / `check.mbt` / `batch.mbt` / `diff.mbt` / `bindings.mbt` / `normalize.mbt` / `reorder.mbt` / `policy.mbt`；CLI `cmd/exportdrift/`；[docs/architecture.md](./architecture.md) | `moon info --target js` | 纯算法核心零外部运行时依赖，`moon.mod` 显式声明 `supported_targets = "+js+wasm-gc"` |
| **README 与示例可复现** | [README.md](../README.md)、[examples/batch/main.mbt](../examples/batch/main.mbt)、[examples/workflow/main.mbt](../examples/workflow/main.mbt)、合成样例 [examples/](../examples) | `moon run --target js examples/batch`、`moon run --target js examples/workflow`（双后端） | 安装、构建、测试、双轨命令对照、硬链接限制与全部 CLI/SDK 示例均实测可复现 |
| **持续集成（CI）** | [.github/workflows/ci.yml](../.github/workflows/ci.yml)、[.github/actions/verify/action.yml](../.github/actions/verify/action.yml) | 见下方「3 分钟完整复现清单」 | `ubuntu-latest` + `windows-latest` 双平台矩阵，Node.js 22 & 24 冒烟，覆盖检查、格式、构建、测试、>= 90% 覆盖率门禁、双示例与解包校验 |
| **全量测试与覆盖率** | `*_test.mbt`、[cmd/exportdrift/cli_wbtest.mbt](../cmd/exportdrift/cli_wbtest.mbt)、[examples/workflow/main.mbt](../examples/workflow/main.mbt)、[scripts/smoke.mjs](../scripts/smoke.mjs) | `moon test --target js --deny-warn`、`moon test --target wasm-gc --deny-warn`、`moon coverage report -f full_summary` | JS **119/119**（另 `workflow` 1/1）、Wasm GC **81/81**（另 `workflow` 1/1）、`cli_wbtest` 子进程 **38/38** + `smoke.mjs` 3 项 Node.js 检查、脚本测试 **14/14**；全仓覆盖率 **92.71%（2352/2537）** |
| **真实大文件与性能实测** | [docs/benchmarks.md](./benchmarks.md) | `moon build --target js --release --deny-warn` 后运行 `scan` / `batch` / `normalize` | `scan` 500 文件 **290.1 ms**（54.65 MiB）；位置参数重排 100 万行 **741.3 ms**（1,348,953 行/秒）；加固后 `normalize --out` 100 万行 **772.0 ms**（峰值 RSS 83.65 MiB） |
| **Mooncakes 发布与一致性** | [moon.mod](../moon.mod)、[.github/workflows/publish.yml](../.github/workflows/publish.yml)、[scripts/check-package.mjs](../scripts/check-package.mjs) | `moon info --target js && moon package && node scripts/check-package.mjs _build/publish/*.zip` | 连续发布至 `alexander627gyx-dev/exportdrift@0.7.3`（`build_status: success`）；独立消费工程安装并逐字节核对 Git 提交 |
| **开源许可证与原创性** | [LICENSE](../LICENSE)（标准 MIT）、[README.md](../README.md#开源与参考) | 查看 [LICENSE](../LICENSE) | 原创实现（参考 RFC 4180 规范），无第三方源码搬运，零私人数据或凭证 |
| **AI 可解释与开发历程** | [docs/development-history.md](./development-history.md)、[README.md](../README.md#开发历程与-ai-协作透明说明) | 核对 [docs/development-history.md](./development-history.md) 与 `git log` | 透明披露人机分工、强类型显式错误与确定性算法原则，并复盘关键缺陷与跨平台踩坑修复 |

---

## 2. 评审 3 分钟快速复现命令清单

在仓库根目录依次执行以下全部命令即可完整复现本地与 CI 的核心验收环节（要求 `moonc >= 1.0.0-rc1` 与 `Node.js >= 22.4`）：

```sh
# 1. 工具链与版本检查脚本
node scripts/check-version.mjs
node --test scripts/check-version.test.mjs

# 2. 格式检查、双后端类型检查与全量测试
moon fmt --check
moon check --target js --deny-warn
moon check --target wasm-gc --deny-warn
moon test --target js --deny-warn
moon test --target wasm-gc --deny-warn

# 3. 覆盖率报告（需工具链含 moon_cove.wasm）
moon coverage clean
moon test --target js --deny-warn --enable-coverage
moon coverage report -f full_summary

# 4. 可运行示例（JS + Wasm GC 双后端）与真实 CLI 子进程冒烟
moon run --target js examples/batch
moon run --target wasm-gc examples/batch
moon run --target js examples/workflow
moon run --target wasm-gc examples/workflow
moon test --target js examples/workflow --deny-warn
moon test --target wasm-gc examples/workflow --deny-warn
moon build --target js
node scripts/smoke.mjs _build/js/debug/build/cmd/exportdrift/exportdrift.js

# 5. Mooncakes 发布包打包、逐字节清单核对与解包重建验证
moon info --target js
moon package
node scripts/check-package.mjs _build/publish/alexander627gyx-dev-exportdrift-0.7.3.zip
```

---

## 3. 关键高风险场景与回归测试锚点

针对定期 CSV 导入中最易静默放行或损坏数据的边界，均可直接在对应测试位置查证：

| 高风险场景 / 已修复缺陷 | 核心实现 | 对应自动化测试锚点 |
| --- | --- | --- |
| **`normalize` 零匹配静默丢数防护**（默认值不可掩盖零匹配、显式 `--allow-zero-matches` 告警） | `policy.mbt` / `normalize.mbt` | [normalize_test.mbt](../normalize_test.mbt#L176)、[cli_wbtest.mbt](../cmd/exportdrift/cli_wbtest.mbt#L1127) |
| **`CsvNormalizer` 上限与关闭防重入守卫**（默认 64 KiB 表头 / 16 MiB 单记录、`errdefer` + `closed` 守卫） | `normalize.mbt` / `cmd/exportdrift/io.mbt` | [normalize_test.mbt](../normalize_test.mbt#L377)、[cli_wbtest.mbt](../cmd/exportdrift/cli_wbtest.mbt#L2169) |
| **目录读取失败隔离与 9 类真实故障恢复**（`scan_errors` 永不被过滤器隐藏、`--retry-from` 重扫失败目录） | `batch.mbt` / `cmd/exportdrift/io.mbt` | [batch_test.mbt](../batch_test.mbt#L167)、[cli_wbtest.mbt](../cmd/exportdrift/cli_wbtest.mbt#L1276) |
| **契约差异分析双方向健全性**（`allow_extra=true` 别名冲突阻断 + **704 组穷举组合属性测试** + 双向绑定校验） | `diff.mbt` / `bindings.mbt` | [diff_test.mbt](../diff_test.mbt#L222)、[diff_test.mbt](../diff_test.mbt#L362)、[bindings_test.mbt](../bindings_test.mbt#L65)、[cli_wbtest.mbt](../cmd/exportdrift/cli_wbtest.mbt#L1503) |
| **空巡检拦截与 v2 历史报告指纹/`fail_on_empty`/路径安全绑定**（防篡改、防目录越界、防契约/策略漂移） | `contract.mbt` / `batch.mbt` | [batch_test.mbt](../batch_test.mbt#L212)、[batch_test.mbt](../batch_test.mbt#L262)、[batch_test.mbt](../batch_test.mbt#L449)、[cli_wbtest.mbt](../cmd/exportdrift/cli_wbtest.mbt#L1547) |
| **CLI 缺参防吞噬 `--strict`、重复/互斥选项与连字符参数**（`--opt=val` 与 `--`） | `cmd/exportdrift/main.mbt` | [cli_wbtest.mbt](../cmd/exportdrift/cli_wbtest.mbt#L1677)、[cli_wbtest.mbt](../cmd/exportdrift/cli_wbtest.mbt#L1865) |
| **流式无损列重排、首列 `U+FEFF` 保护与硬链接原子发布防覆盖** | `reorder.mbt` / `cmd/exportdrift/io.mbt` | [reorder_test.mbt](../reorder_test.mbt#L71)、[cli_wbtest.mbt](../cmd/exportdrift/cli_wbtest.mbt#L2029)、[cli_wbtest.mbt](../cmd/exportdrift/cli_wbtest.mbt#L2051) |
| **16,000 列超宽表头、跨块 UTF-8 与 64 KiB 表头上限** | `header.mbt` / `cmd/exportdrift/io.mbt` | [cli_wbtest.mbt](../cmd/exportdrift/cli_wbtest.mbt#L215)、[cli_wbtest.mbt](../cmd/exportdrift/cli_wbtest.mbt#L331) |
