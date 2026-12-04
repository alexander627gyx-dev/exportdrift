import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdtempSync, rmdirSync, unlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));
const compiled = process.argv[2] && resolve(process.argv[2]);
const contractPath = 'examples/payments-contract.json';

function run(...args) {
  const command = compiled ? process.execPath : 'moon';
  const prefix = compiled ? [compiled] : ['run', '--quiet', '--target', 'js', 'cmd/exportdrift', '--'];
  const child = spawnSync(command, [...prefix, ...args], {
    cwd: root,
    encoding: 'utf8',
    timeout: 120000,
  });
  if (child.error) throw child.error;
  assert.notEqual(child.status, null, child.stderr);
  return child;
}

const compatible = run('check', contractPath, 'examples/payments-renamed.csv', '--json');
assert.equal(compatible.status, 0, compatible.stderr);
const report = JSON.parse(compatible.stdout);
assert.equal(report.compatible, true);
assert.deepEqual(report.mapping, [
  { name: 'transaction_id', observed: '交易编号', index: 1 },
  { name: 'amount', observed: 'Amount, CNY', index: 0 },
  { name: 'settled_at', observed: '入账日期', index: 2 },
]);
assert.deepEqual(report.issues.map(issue => issue.code), [
  'extra_column', 'alias_used', 'alias_used', 'alias_used', 'order_changed',
]);

const broken = run('check', contractPath, 'examples/payments-broken.csv', '--json');
assert.equal(broken.status, 1, broken.stderr);
assert.equal(JSON.parse(broken.stdout).compatible, false);
assert.deepEqual(JSON.parse(broken.stdout).issues.map(issue => issue.code), [
  'ambiguous_column', 'missing_required',
]);
const human = run('check', contractPath, 'examples/payments-broken.csv');
assert.equal(human.status, 1, human.stderr);
assert.match(human.stdout, /Incompatible header[\s\S]*missing required column "amount"/);

const baseline = run('snapshot', 'examples/payments-baseline.csv');
assert.equal(baseline.status, 0, baseline.stderr);
const contract = JSON.parse(baseline.stdout);
assert.equal(contract.version, 1);
assert.equal(contract.enforce_order, true);
assert.equal(contract.allow_extra, false);
assert.deepEqual(contract.columns.map(column => column.name), [
  'transaction_id', 'amount', 'settled_at', 'note',
]);

const missing = run('snapshot', 'examples/does-not-exist.csv');
assert.equal(missing.status, 2, missing.stderr);
assert.match(missing.stderr, /ENOENT|no such file/i);

const dir = mkdtempSync(join(tmpdir(), 'exportdrift-smoke-'));
const fixtures = [];
function fixture(name, data) {
  const path = join(dir, name);
  writeFileSync(path, data);
  fixtures.push(path);
  return path;
}

try {
  const partial = fixture('partial.csv', '"' + 'x'.repeat(65536));
  const overLimit = run('snapshot', partial);
  assert.equal(overLimit.status, 2);
  assert.match(overLimit.stderr, /exceeds 65536 bytes/);

  const malformed = fixture('malformed.csv', Buffer.from([0xff, 0x0a]));
  const invalidHeader = run('snapshot', malformed);
  assert.equal(invalidHeader.status, 2);
  assert.match(invalidHeader.stderr, /invalid UTF-8/);

  const unparsed = fixture('unparsed.csv', Buffer.concat([
    Buffer.from('\uFEFF"id";"备注\r\n跨行"\r\n'),
    Buffer.from([0xff, 0x0a]),
  ]));
  const ignoredBody = run('snapshot', unparsed, 'semicolon');
  assert.equal(ignoredBody.status, 0, ignoredBody.stderr);
  assert.deepEqual(JSON.parse(ignoredBody.stdout).columns.map(column => column.name), [
    'id', '备注\r\n跨行',
  ]);
} finally {
  for (const fixture of fixtures) unlinkSync(fixture);
  rmdirSync(dir);
}

console.log('ExportDrift CLI smoke tests passed.');
