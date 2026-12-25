# ExportDrift 终审验收对照表

本文档是一页式客观验收索引，将各项核验维度映射到仓库内源码、文档、CI 证据与可直接在本地复现的命令，便于快速逐项核查。

---

## 1. 核心核验对照总表

下表保留 `0.8.0` 的验收基线。`0.8.1` 的本地回归结果见 [README](../README.md)，实测覆盖率为 96.56%。下方命令已更新到 `0.8.1`。

| 核验维度 | 仓库与公开证据位置 | 本地复现命令 | 实测基线（`v0.8.0`） |
| --- | --- | --- | --- |
| **MoonBit 实现与编译器版本** | 40 个 `.mbt` 模块化源文件（纯 MoonBit 核心库 + 最小化 JS 宿主 I/O）、[scripts/check-version.mjs](../scripts/check-version.mjs) | `moon version --all`、`node scripts/check-version.mjs` | `moonc >= 1.0.0-rc1`；按 LF 字节统计 MoonBit 占比 **91.52%**（417,735 / 456,441 字节，含独立 Python Oracle 与 SQLite 集成脚本，未修改统计规则） |
| **公开仓库与提交记录** | GitHub 公开仓库、[CHANGELOG.md](../CHANGELOG.md)、[docs/development-history.md](./development-history.md) | `git log --oneline` | `2026-12-04` 起 **37 个有效提交**，演进清晰无空提交 |
| **模块化结构与 1.0 稳定性** | 核心库 12 个小模块；CLI 11 个单职责文件（`main.mbt` 97 行）；[docs/architecture.md](./architecture.md)、[docs/stability.md](./stability.md) | `moon info --target js` | 纯算法核心零外部运行时依赖，`supported_targets = "+js+wasm-gc"`，重构后 `.mbti` 逐字节零漂移 |
| **README、示例与生态集成** | [README.md](../README.md)、[examples/batch/main.mbt](../examples/batch/main.mbt)、[examples/workflow/main.mbt](../examples/workflow/main.mbt)、[examples/integrations/sqlite_pipeline.py](../examples/integrations/sqlite_pipeline.py)、[github-actions-gate.yml](../examples/integrations/github-actions-gate.yml) | `moon run --target js examples/workflow`、`python3 examples/integrations/sqlite_pipeline.py` | 双后端 SDK 示例、SQLite 真实入库门禁与可复制 CI 模板均实测通过 |
| **独立外部 Oracle 与性质测试** | [scripts/verify_oracle.py](../scripts/verify_oracle.py)（零依赖 Python 标准库 `csv`）、[property_test.mbt](../property_test.mbt) | `python3 scripts/verify_oracle.py _build/js/debug/build/cmd/exportdrift/exportdrift.js` | Python `csv` 逐单元格差分 40 组 + 无损重排及幂等性 20 组 + 对抗样本 7 类 + `diff` 真实 CSV 交叉验证 20 组全过；随机 1–17 字符分块流式等价性与往返稳定全过 |
| **持续集成（CI）** | [.github/workflows/ci.yml](../.github/workflows/ci.yml)、[.github/actions/verify/action.yml](../.github/actions/verify/action.yml) | 见下方「3 分钟完整复现清单」 | `ubuntu-latest` + `windows-latest` 双平台矩阵，Node.js 22 & 24 冒烟，覆盖格式、双后端构建/测试、全仓 >= 95% + 12 核心模块覆盖率门禁、双示例、Python Oracle、SQLite 集成、20 万行基准与解包校验 |
| **全量测试与覆盖率** | `*_test.mbt`、`cmd/exportdrift/cli_*_wbtest.mbt`、[scripts/smoke.mjs](../scripts/smoke.mjs) | `moon test --target js --deny-warn`、`moon test --target wasm-gc --deny-warn`、`moon coverage report -f full_summary` | JS **125/125**（另 `workflow` 1/1）、Wasm GC **85/85**（另 `workflow` 1/1）、`cli_*_wbtest` 子进程 **40/40** + `smoke.mjs` 3 项、脚本测试 **14/14**；全仓覆盖率 **96.06%（2437/2537）**，纯核心库 **98.38%** |
| **可复现大文件性能实测** | [scripts/benchmark.mjs](../scripts/benchmark.mjs)、[docs/benchmarks.md](./benchmarks.md) | `moon build --target js --release --deny-warn && node scripts/benchmark.mjs --rows 1000000 --files 500` | `scan` 500 文件 **290.4 ms**、`batch --strict` 500 文件 **298.6 ms**；无损重排 100 万行 **710.5 ms**（1,407,494 行/秒）；`normalize --out` 100 万行 **762.7 ms**（峰值 RSS 83.36 MiB） |
| **Mooncakes 发布与一致性** | [moon.mod](../moon.mod)、[.github/workflows/publish.yml](../.github/workflows/publish.yml)、[scripts/check-package.mjs](../scripts/check-package.mjs) | `moon info --target js && moon package && node scripts/check-package.mjs _build/publish/*.zip` | 连续发布至 `alexander627gyx-dev/exportdrift@0.8.0`（`build_status: success`）；独立消费工程安装并逐字节核对 Git 提交 |
| **开源许可证与 AI 可解释** | [LICENSE](../LICENSE)（标准 MIT）、[docs/development-history.md](./development-history.md) | 查看 [LICENSE](../LICENSE) 与 `git log` | 原创实现（参考 RFC 4180 规范），透明披露人机分工与缺陷复盘，零私人数据或凭证 |

---

## 2. 评审 3 分钟快速复现命令清单

在仓库根目录依次执行以下全部命令即可完整复现本地与 CI 的核心验收环节（要求 `moonc >= 1.0.0-rc1`、`Node.js >= 22.4` 与 `Python >= 3.10`）：

```sh
# 1. 工具链与版本检查脚本
node scripts/check-version.mjs
node --test scripts/check-version.test.mjs

# 2. 格式检查、双后端类型检查与全量测试（含纯 MoonBit 性质测试）
moon fmt --check
moon check --target js --deny-warn
moon check --target wasm-gc --deny-warn
moon test --target js --deny-warn
moon test --target wasm-gc --deny-warn

# 3. 覆盖率报告（全仓 >= 95% 且 12 核心模块达标）
moon coverage clean
moon test --target js --deny-warn --enable-coverage
moon coverage report -f full_summary

# 4. 可运行示例（JS + Wasm GC 双后端）、CLI 冒烟、独立 Python csv Oracle、SQLite 集成与基准冒烟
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
node scripts/check-package.mjs _build/publish/alexander627gyx-dev-exportdrift-0.8.1.zip
```

---

## 3. 关键高风险场景与回归测试锚点

针对定期 CSV 导入中最易静默放行或损坏数据的边界，均可直接在对应测试位置查证：

| 高风险场景 / 已修复缺陷 | 核心实现 | 对应自动化测试锚点 |
| --- | --- | --- |
| **独立 Python `csv` 差分、随机分块等价与往返性质**（40 组标准化 + 20 组重排幂等 + 20 组 `diff` 真实 CSV 交叉） | `normalize.mbt` / `reorder.mbt` / `diff.mbt` | [verify_oracle.py](../scripts/verify_oracle.py)、[property_test.mbt](../property_test.mbt#L42)、[property_test.mbt](../property_test.mbt#L179) |
| **SQLite 端到端入库门禁**（拦截歧义/缺列导出、标准化合规导出入库并聚合核对） | `cmd/exportdrift/cmd_normalize.mbt` | [sqlite_pipeline.py](../examples/integrations/sqlite_pipeline.py) |
| **`normalize` 零匹配静默丢数防护**（默认值不可掩盖零匹配、显式 `--allow-zero-matches` 告警） | `policy.mbt` / `normalize.mbt` | [normalize_test.mbt](../normalize_test.mbt#L176)、[cli_normalize_scan_wbtest.mbt](../cmd/exportdrift/cli_normalize_scan_wbtest.mbt#L92) |
| **`CsvNormalizer` 上限与关闭防重入守卫**（默认 64 KiB 表头 / 16 MiB 单记录、`errdefer` + `closed` 守卫） | `normalize.mbt` / `cmd/exportdrift/io_publish.mbt` | [normalize_test.mbt](../normalize_test.mbt#L377)、[cli_normalize_scan_wbtest.mbt](../cmd/exportdrift/cli_normalize_scan_wbtest.mbt#L464) |
| **目录读取失败隔离与 9 类真实故障恢复**（`scan_errors` 永不被过滤器隐藏、`--retry-from` 重扫失败目录） | `batch.mbt` / `cmd/exportdrift/io_scan.mbt` | [batch_test.mbt](../batch_test.mbt#L167)、[cli_batch_wbtest.mbt](../cmd/exportdrift/cli_batch_wbtest.mbt#L184) |
| **契约差异分析双方向健全性**（`allow_extra=true` 别名冲突阻断 + **704 组穷举组合属性测试** + 双向绑定校验） | `diff.mbt` / `bindings.mbt` | [diff_test.mbt](../diff_test.mbt#L222)、[diff_test.mbt](../diff_test.mbt#L362)、[bindings_test.mbt](../bindings_test.mbt#L65)、[cli_diff_args_wbtest.mbt](../cmd/exportdrift/cli_diff_args_wbtest.mbt#L176) |
| **空巡检拦截与 v2 历史报告指纹/`fail_on_empty`/路径安全绑定**（防篡改、防目录越界、防契约/策略漂移） | `contract.mbt` / `batch_retry.mbt` | [batch_test.mbt](../batch_test.mbt#L212)、[batch_test.mbt](../batch_test.mbt#L262)、[batch_test.mbt](../batch_test.mbt#L449)、[cli_batch_wbtest.mbt](../cmd/exportdrift/cli_batch_wbtest.mbt#L411) |
| **CLI 缺参防吞噬 `--strict`、重复/互斥选项与连字符参数**（`--opt=val` 与 `--`） | `cmd/exportdrift/args.mbt` | [cli_diff_args_wbtest.mbt](../cmd/exportdrift/cli_diff_args_wbtest.mbt#L220)、[cli_diff_args_wbtest.mbt](../cmd/exportdrift/cli_diff_args_wbtest.mbt#L408) |
| **流式无损列重排、首列 `U+FEFF` 保护与硬链接原子发布防覆盖** | `reorder.mbt` / `cmd/exportdrift/io_publish.mbt` | [reorder_test.mbt](../reorder_test.mbt#L71)、[cli_normalize_scan_wbtest.mbt](../cmd/exportdrift/cli_normalize_scan_wbtest.mbt#L328)、[cli_normalize_scan_wbtest.mbt](../cmd/exportdrift/cli_normalize_scan_wbtest.mbt#L350) |
| **16,000 列超宽表头、跨块 UTF-8 与 64 KiB 表头上限** | `header.mbt` / `cmd/exportdrift/io_scan.mbt` | [cli_core_wbtest.mbt](../cmd/exportdrift/cli_core_wbtest.mbt#L45)、[cli_core_wbtest.mbt](../cmd/exportdrift/cli_core_wbtest.mbt#L161) |
