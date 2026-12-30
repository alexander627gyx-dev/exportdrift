import { spawnSync } from 'node:child_process';
import {
  existsSync, lstatSync, mkdtempSync, readdirSync, readFileSync, realpathSync, rmSync, statSync,
} from 'node:fs';
import { tmpdir } from 'node:os';
import { basename, dirname, join, resolve, sep } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));
// Keep the distribution explicit. Run moon info before packaging to generate
// the library, CLI and example interface files in the checkout.
const expected = new Set([
  'LICENSE', 'README.md', 'CHANGELOG.md', 'moon.mod', 'moon.pkg', 'pkg.generated.mbti',
  'bindings.mbt', 'bindings_test.mbt', 'reorder.mbt', 'reorder_test.mbt',
  'batch.mbt', 'batch_filter.mbt', 'batch_retry.mbt', 'batch_test.mbt',
  'check.mbt', 'check_test.mbt', 'contract.mbt', 'contract_test.mbt',
  'diff.mbt', 'diff_model.mbt', 'diff_test.mbt',
  'header.mbt', 'header_test.mbt',
  'normalize.mbt', 'normalize_test.mbt',
  'policy.mbt', 'policy_test.mbt', 'property_test.mbt',
  'report_html.mbt', 'report_html_test.mbt',
  'docs/acceptance.md', 'docs/architecture.md', 'docs/benchmarks.md',
  'docs/development-history.md', 'docs/stability.md',
  'cmd/exportdrift/args.mbt', 'cmd/exportdrift/cmd_batch.mbt',
  'cmd/exportdrift/cmd_check.mbt', 'cmd/exportdrift/cmd_demo.mbt', 'cmd/exportdrift/cmd_diff.mbt',
  'cmd/exportdrift/cmd_normalize.mbt', 'cmd/exportdrift/cmd_snapshot.mbt',
  'cmd/exportdrift/io.mbt', 'cmd/exportdrift/io_publish.mbt', 'cmd/exportdrift/io_scan.mbt',
  'cmd/exportdrift/main.mbt', 'cmd/exportdrift/operations.mbt',
  'cmd/exportdrift/cli_batch_wbtest.mbt', 'cmd/exportdrift/cli_core_wbtest.mbt',
  'cmd/exportdrift/cli_diff_args_wbtest.mbt', 'cmd/exportdrift/cli_helpers_wbtest.mbt',
  'cmd/exportdrift/cli_html_wbtest.mbt', 'cmd/exportdrift/cli_normalize_scan_wbtest.mbt',
  'cmd/exportdrift/moon.pkg', 'cmd/exportdrift/pkg.generated.mbti',
  'examples/payments-baseline.csv', 'examples/payments-broken.csv',
  'examples/payments-contract.json', 'examples/payments-renamed.csv',
  'examples/batch/main.mbt', 'examples/batch/moon.pkg', 'examples/batch/pkg.generated.mbti',
  'examples/workflow/main.mbt', 'examples/workflow/moon.pkg', 'examples/workflow/pkg.generated.mbti',
  'examples/integrations/github-actions-gate.yml', 'examples/integrations/sqlite_pipeline.py',
  'scripts/benchmark.mjs', 'scripts/check-package.mjs', 'scripts/check-version.mjs',
  'scripts/compiler.mjs', 'scripts/check-version.test.mjs', 'scripts/smoke.mjs',
  'scripts/verify_oracle.py',
]);

if (process.argv.length !== 3) {
  throw Error('Expected exactly one Mooncakes ZIP archive.');
}
const archive = resolve(process.argv[2]);
if (!existsSync(archive) || !statSync(archive).isFile()) {
  throw Error('Mooncakes archive not found: ' + archive);
}

const tempRoot = realpathSync(tmpdir());
const prefix = 'exportdrift-package-';
const directory = mkdtempSync(join(tempRoot, prefix));

function run(command, args, capture = false) {
  const result = spawnSync(command, args, {
    cwd: directory,
    stdio: ['ignore', capture ? 'pipe' : 'inherit', 'inherit'],
    encoding: 'utf8',
    timeout: 120000,
  });
  if (result.error) throw result.error;
  if (result.status !== 0) {
    throw Error(command + ' ' + args.join(' ') + ' failed (' + (result.signal || result.status) + ').');
  }
  return result.stdout;
}

try {
  // Extraction can silently collapse duplicate paths into one file.
  // On Windows, prefer System32 bsdtar so Git Bash's GNU tar never misreads
  // drive letters (e.g. D:\...) as remote hostnames or fails on ZIP archives.
  const windows = process.platform === 'win32';
  const systemTar = windows
    ? join(process.env.SystemRoot || 'C:\\Windows', 'System32', 'tar.exe')
    : '';
  const tool = windows ? (existsSync(systemTar) ? systemTar : 'tar.exe') : 'unzip';
  const listing = run(tool, [windows ? '-tf' : '-Z1', archive], true);
  const remaining = new Set(expected);
  for (const path of listing.replace(/\r?\n$/, '').split(/\r?\n/)) {
    if (!expected.has(path)) throw Error('Unexpected Mooncakes archive entry: ' + JSON.stringify(path));
    if (!remaining.delete(path)) throw Error('Duplicate Mooncakes archive entry: ' + path);
  }
  if (remaining.size) throw Error('Missing Mooncakes archive files: ' + [...remaining].join(', '));
  run(tool, [windows ? '-xf' : '-q', archive]);
  // Verify the entire extracted tree before building or running any of it.
  for (const path of readdirSync(directory, { recursive: true })) {
    const file = path.split(sep).join('/');
    const entry = join(directory, path);
    const stat = lstatSync(entry);
    if (stat.isDirectory()) continue;
    if (!stat.isFile() || !expected.delete(file)) {
      throw Error('Unexpected Mooncakes archive entry: ' + JSON.stringify(file));
    }
    if (!readFileSync(entry).equals(readFileSync(join(root, path)))) {
      throw Error('Mooncakes archive differs from checkout: ' + file);
    }
  }
  if (expected.size) throw Error('Missing Mooncakes archive files: ' + [...expected].join(', '));
  run('moon', ['check', '--target', 'js', '--deny-warn']);
  run('moon', ['check', '--target', 'wasm-gc', '--deny-warn']);
  run('moon', ['build', '--target', 'js']);
  run('moon', ['test', '--target', 'js', '--deny-warn']);
  run('moon', ['test', '--target', 'wasm-gc', '--deny-warn']);
  run('moon', ['run', '--target', 'js', 'examples/batch']);
  run('moon', ['run', '--target', 'wasm-gc', 'examples/batch']);
  run('moon', ['run', '--target', 'js', 'examples/workflow']);
  run('moon', ['run', '--target', 'wasm-gc', 'examples/workflow']);
  run('moon', ['test', '--target', 'js', 'examples/workflow', '--deny-warn']);
  run('moon', ['test', '--target', 'wasm-gc', 'examples/workflow', '--deny-warn']);
  run(process.execPath, ['scripts/smoke.mjs', '_build/js/debug/build/cmd/exportdrift/exportdrift.js']);
  console.log('Extracted Mooncakes archive passed the build and CLI checks.');
} finally {
  const target = realpathSync(directory);
  if (dirname(target) !== tempRoot || !basename(target).startsWith(prefix)) {
    throw Error('The package verification directory moved during the check.');
  }
  rmSync(target, { recursive: true });
}
