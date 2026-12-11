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
    maxBuffer: 4 * 1024 * 1024,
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

const badUsage = run('check', '--json');
assert.equal(badUsage.status, 2);
assert.equal(badUsage.stdout, '');
assert.match(badUsage.stderr, /Invalid arguments\.[\s\S]*Usage:/);

const help = run('--help');
assert.equal(help.status, 0, help.stderr);
assert.match(help.stdout, /Usage:/);
assert.equal(help.stderr, '');

const dir = mkdtempSync(join(tmpdir(), 'exportdrift-smoke-'));
const fixtures = [];
function fixture(name, data) {
  const path = join(dir, name);
  writeFileSync(path, data);
  fixtures.push(path);
  return path;
}

try {
  const wideColumns = Array.from({ length: 16000 }, (_, i) => i.toString(36).padStart(3, '0'));
  const wideCsv = fixture('wide.csv', `${wideColumns.join(',')}\n`);
  const wideSnapshot = run('snapshot', wideCsv);
  assert.equal(wideSnapshot.status, 0, wideSnapshot.stderr);
  const wideContract = fixture('wide.json', wideSnapshot.stdout);
  const wideCheck = run('check', wideContract, wideCsv, '--json');
  assert.equal(wideCheck.status, 0, wideCheck.stderr);
  const wideReport = JSON.parse(wideCheck.stdout);
  assert.equal(wideReport.mapping.length, wideColumns.length);
  assert.deepEqual(wideReport.issues, []);

  const partial = fixture('partial.csv', '"' + 'x'.repeat(65536));
  const overLimit = run('snapshot', partial);
  assert.equal(overLimit.status, 2);
  assert.match(overLimit.stderr, /exceeds 65536 bytes/);

  const malformed = fixture('malformed.csv', Buffer.from([0xff, 0x0a]));
  const invalidHeader = run('snapshot', malformed);
  assert.equal(invalidHeader.status, 2);
  assert.match(invalidHeader.stderr, /^CSV .+malformed\.csv": invalid UTF-8/);

  const badColumns = [
    ['quote', '交易🧾"编号\n', /unexpected quote at position 4/],
    ['after-quote', '\uFEFF"金额"元\n', /unexpected text after a closing quote at position 5/],
    ['nul', '中🧾\0文\n', /NUL in the CSV header at position 3/],
    ['blank', 'id,,amount\n', /column names and aliases must not be blank/],
  ];
  for (const [name, csv, message] of badColumns) {
    const invalid = run('snapshot', fixture(name + '.csv', csv));
    assert.equal(invalid.status, 2, invalid.stderr);
    assert.equal(invalid.stdout, '');
    assert.ok(invalid.stderr.startsWith('CSV '));
    assert.ok(invalid.stderr.includes(name + '.csv":'));
    assert.match(invalid.stderr, message);
  }

  const fullHeader = '\uFEFF' + 'x'.repeat(65529) + '🧾';
  assert.equal(Buffer.byteLength(fullHeader), 65536);
  const headerAtLimit = run('snapshot', fixture('header-limit.csv', fullHeader + '\r\n'));
  assert.equal(headerAtLimit.status, 0, headerAtLimit.stderr);
  assert.equal(JSON.parse(headerAtLimit.stdout).columns[0].name, fullHeader.slice(1));
  const headerOverLimit = run('snapshot', fixture('header-over-limit.csv', fullHeader + 'x\n'));
  assert.equal(headerOverLimit.status, 2, headerOverLimit.stderr);
  assert.match(headerOverLimit.stderr, /exceeds 65536 bytes/);

  const invalidContractPath = fixture('invalid.json', JSON.stringify({ ...contract, version: 2 }));
  const invalidContract = run('check', invalidContractPath, wideCsv, '--json');
  assert.equal(invalidContract.status, 2);
  assert.equal(invalidContract.stdout, '');
  assert.match(invalidContract.stderr, /^Contract .+invalid\.json": only contract version 1 is supported/);

  const utf8Contract = '\uFEFF' + JSON.stringify({ ...contract, description: '月度对账🧾' });
  const fullContract = Buffer.alloc(4 * 1024 * 1024, ' ');
  fullContract.write(utf8Contract);
  const contractAtLimit = run(
    'check', fixture('contract-limit.json', fullContract), 'examples/payments-baseline.csv',
  );
  assert.equal(contractAtLimit.status, 0, contractAtLimit.stderr);
  const contractOverLimit = run(
    'check',
    fixture('contract-over-limit.json', Buffer.concat([fullContract, Buffer.from(' ')])),
    'examples/payments-baseline.csv',
  );
  assert.equal(contractOverLimit.status, 2, contractOverLimit.stderr);
  assert.match(contractOverLimit.stderr, /contract exceeds 4 MiB/);
  const malformedContract = run(
    'check', fixture('malformed-contract.json', Buffer.from([0xff])), 'examples/payments-baseline.csv',
  );
  assert.equal(malformedContract.status, 2, malformedContract.stderr);
  assert.match(malformedContract.stderr, /^Contract .+malformed-contract\.json": invalid UTF-8/);

  const contractJson = JSON.stringify(contract);
  for (const [name, contents, message] of [
    ['fractional-version', contractJson.replace('"version":1', '"version":1.5'), /expected integer/i],
    ['duplicate-version', contractJson.replace('"version":1', '"version":2,"version":1'), /duplicate key "version"/i],
    ['duplicate-required', contractJson.replace('"required":true', '"required":false,"required":true'), /duplicate key "required"/i],
  ]) {
    const contractFile = fixture(`${name}.json`, contents);
    const invalid = run('check', contractFile, 'examples/payments-baseline.csv', '--json');
    assert.equal(invalid.status, 2, invalid.stderr);
    assert.equal(invalid.stdout, '');
    assert.match(invalid.stderr, message);
  }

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
