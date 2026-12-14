import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const checker = fileURLToPath(new URL('./check-version.mjs', import.meta.url));
// Stub compiler output without relying on executable scripts or shell wrappers.
const loader = [
  'import childProcess from "node:child_process";',
  'import { syncBuiltinESMExports } from "node:module";',
  'childProcess.spawnSync = (command, args) => {',
  '  if (command !== "moonc" || args.join(" ") !== "-v") throw Error("Unexpected compiler invocation");',
  '  return JSON.parse(process.env.EXPORTDRIFT_MOONC_OUTPUT);',
  '};',
  'syncBuiltinESMExports();',
].join('\n');
const fixture = 'data:text/javascript;base64,' + Buffer.from(loader).toString('base64');

const cases = [
  ['accepts minimum release candidate', 'v1.0.0-rc1+abcdef (2026-11-26)', '', 0, 0],
  ['reads compiler version from stderr', 'warning: cache is unavailable', 'v1.0.0-rc2+abc123', 0, 0],
  ['accepts stable compiler version', 'v1.0.0', '', 0, 0],
  ['keeps alternate release candidate spelling', 'v1.0.0-rc.1', '', 0, 0],
  ['rejects an incomplete prerelease', 'v1.0.0-', '', 0, 1],
  ['rejects extra version components', 'v1.0.0.0', '', 0, 1],
  ['rejects a malformed prerelease suffix', 'v1.0.0-rc1._dirty', '', 0, 1],
  ['ignores version numbers in warnings', 'cache format is 1.0.0\nv0.9.8', '', 0, 1],
  ['rejects conflicting compiler versions', 'v1.0.0-rc1', 'v0.9.8', 0, 1],
  ['rejects an older release candidate', 'v1.0.0-rc0', '', 0, 1],
  ['rejects failed compiler invocation', 'v1.0.0', '', 1, 1],
];

for (const [name, stdout, stderr, status, expected] of cases) {
  test(name, () => {
    const processResult = spawnSync(process.execPath, ['--import', fixture, checker], {
      encoding: 'utf8',
      env: { ...process.env, EXPORTDRIFT_MOONC_OUTPUT: JSON.stringify({ stdout, stderr, status }) },
    });
    if (processResult.error) throw processResult.error;
    assert.equal(processResult.status, expected, processResult.stdout + processResult.stderr);
  });
}
