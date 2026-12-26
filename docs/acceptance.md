# ExportDrift 0.8.1 终审验收与复现

[GitHub Release](https://github.com/alexander627gyx-dev/exportdrift/releases/tag/v0.8.1) · [发布提交 7c2717b](https://github.com/alexander627gyx-dev/exportdrift/commit/7c2717b16b7468020fdaf654cda61199f998d89f) · [双平台 CI](https://github.com/alexander627gyx-dev/exportdrift/actions/runs/51774477464) · [Mooncakes 0.8.1](https://mooncakes.io/docs/alexander627gyx-dev/exportdrift@0.8.1)

ExportDrift 在 CSV 入库前检查表头。它按契约识别别名，拒绝歧义映射，支持批量巡检、契约差异分析和流式标准化。业务字段的取值与类型仍由下游验证。

## 先看一次实际导入

在源码根目录运行以下命令。最后一步需要 Python 3.10+ 和标准库 SQLite 支持。Windows 上可用 `python` 或 `py -3` 代替 `python3`。

```sh
moon run --target js examples/batch
moon build --target js
python3 examples/integrations/sqlite_pipeline.py _build/js/debug/build/cmd/exportdrift/exportdrift.js
```

批量示例应跳过引号未闭合的输入，继续识别改名后的两列。SQLite 示例应导入两份合规文件，拦截一份异常文件，最终写入 2 行，金额合计 85.00。

## 1. 九项验收依据

以下数据对应标签 `v0.8.1`，复核于 2026-12-26。主分支后续的测试清理和文档调整不改变已发布包。精确复现时请检出该标签。

| 验收项 | 证据与复核方法 |
| --- | --- |
| MoonBit 实现与编译器 | [模块清单](../moon.mod) 声明 JS 与 Wasm GC。最低要求为 `moonc 1.0.0-rc1`，本次使用 `1.0.0-rc3+59b6157b9` 和 Node.js 24.21.0。标签内 40 个 `.mbt` 文件，按 `.mbt`、`.mjs`、`.py` 的 LF 字节数统计，MoonBit 占 92.33%。 |
| 公开仓库与提交 | [版本历史](https://github.com/alexander627gyx-dev/exportdrift/commits/v0.8.1/) 截至发布共 38 次提交。[更新日志](../CHANGELOG.md) 记录重试、契约比较和流式输出的修复。 |
| 源码结构与核心功能 | [架构](architecture.md) 与 [接口约定](stability.md) 说明 SDK 和 CLI 分工。核心库仅依赖 MoonBit 标准库，文件操作使用 Node.js。 |
| 安装与使用 | [README](../README.md) 给出包安装、示例、参数和退出码。CLI 需要 Node.js 22.4+。文件发布依赖硬链接，目标存在或文件系统不支持时会报错。 |
| 持续集成 | [工作流](../.github/workflows/ci.yml) 在 Ubuntu 和 Windows 调用[共享检查步骤](../.github/actions/verify/action.yml)。两平台均运行检查、构建和测试，Ubuntu 另检查全仓 95% 下限及 12 个核心模块各自的覆盖率下限。 |
| 可运行示例 | [批量检查](../examples/batch/main.mbt) 与 [完整工作流](../examples/workflow/main.mbt) 在两个后端各运行一次，四次均成功。工作流断言在每个后端各通过 1 项。 |
| 核心路径测试 | Wasm GC 122/122，JS 172/172。JS 覆盖点 2,557/2,648（96.56%）。另以真实 CLI 子进程复跑 50 项，未叠加计算。Python CSV 对照覆盖 40 组标准化、20 组重排与幂等性、7 类边界输入、20 组契约对比。 |
| 注册表发布 | [发布任务](https://github.com/alexander627gyx-dev/exportdrift/actions/runs/51774926864) 成功。新工程安装精确版本后，两后端运行示例成功。安装目录中的 70 个文件与标签源码及 `moon info --target js` 生成的接口文件逐一比对，内容一致。 |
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
  moon add alexander627gyx-dev/exportdrift@0.8.1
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
