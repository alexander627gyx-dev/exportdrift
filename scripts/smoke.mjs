import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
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

if (compiled) {
  const result = await new Promise((resolve, reject) => {
    const child = spawn(process.execPath, [
      compiled, 'check', contractPath, 'examples/payments-renamed.csv', '--json',
    ], {
      cwd: root,
      stdio: ['ignore', 'pipe', 'pipe'],
      timeout: 120000,
    });
    let stderr = '';
    child.stderr.setEncoding('utf8');
    child.stderr.on('data', chunk => { stderr += chunk; });
    child.once('error', reject);
    child.once('close', status => resolve({ status, stderr }));
    child.stdout.destroy();
  });
  assert.equal(result.status, 2, result.stderr);
  assert.match(result.stderr, /^Cannot write to stdout:/m);
}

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
  const wideHuman = run('check', contractPath, wideCsv);
  assert.equal(wideHuman.status, 1, wideHuman.stderr);
  const lines = wideHuman.stdout.split('\n');
  assert.equal(lines[0], 'Incompatible header');
  for (const column of [1, 255, 256, wideColumns.length]) {
    const name = JSON.stringify(wideColumns[column - 1]);
    assert.equal(lines[column], 'INFO [extra_column] unexpected name ' + name + ' at input column [' + column + ']');
  }
  assert.equal(lines.at(-1), '');

  const missingWithNewline = join(dir, 'missing\nfixture.csv');
  const escapedPath = run('snapshot', missingWithNewline);
  assert.equal(escapedPath.status, 2, escapedPath.stderr);
  assert.equal(escapedPath.stderr.trimEnd().split(/[\r\n]/).length, 1);
  assert.ok(escapedPath.stderr.includes(JSON.stringify(missingWithNewline)));

  const partial = fixture('partial.csv', '"' + 'x'.repeat(65536));
  const overLimit = run('snapshot', partial);
  assert.equal(overLimit.status, 2);
  assert.match(overLimit.stderr, /exceeds 65536 bytes/);

  const malformed = fixture('malformed.csv', Buffer.from([0xff, 0x0a]));
  const invalidHeader = run('snapshot', malformed);
  assert.equal(invalidHeader.status, 2);
  assert.match(invalidHeader.stderr, /^CSV .+malformed\.csv": invalid UTF-8/);
  const quotedEncodingErrors = [
    ['bad-lead', '"金额"', [0xff, 0x0a]],
    ['bad-continuation', '"金额"', [0xe2, 0x28, 0xa1, 0x0a]],
    ['truncated-scalar', '"金额"', [0xf0, 0x9f]],
    ['unclosed-invalid', '"金额', [0xff, 0x0a]],
    ['truncated-at-read-boundary', '"a\n' + 'x'.repeat(4090) + '"', [0xf0, 0x9f]],
    ['bad-at-limit', '"' + 'x'.repeat(65532) + '"', [0xf0, 0x28, 0x80, 0x80]],
    ['truncated-before-lf', '"' + 'x'.repeat(65532) + '"', [0xf0, 0x9f, 0x0a]],
    ['truncated-before-cr', '"' + 'x'.repeat(65533) + '"', [0xe2, 0x0d, 0x0a]],
  ];
  for (const [name, start, invalidBytes] of quotedEncodingErrors) {
    const data = Buffer.concat([Buffer.from(start), Buffer.from(invalidBytes)]);
    const result = run('snapshot', fixture(name + '.csv', data));
    assert.equal(result.status, 2, result.stderr);
    assert.equal(result.stdout, '');
    assert.match(result.stderr, /^CSV .+\.csv": invalid UTF-8\n$/);
  }

  const badColumns = [
    ['quote', '交易🧾"编号\n', /unexpected quote at position 4/],
    ['after-quote', '\uFEFF"金额"🧾\n', /unexpected text after a closing quote at position 5/],
    ['valid-prefix-at-limit', '"' + 'x'.repeat(65532) + '"🧾\n', /closing quote at position 65535/],
    ['nul', '中🧾\0文\n', /NUL in the CSV header at position 3/],
    ['blank', 'id,,amount\n', /column names and aliases must not be blank/],
    ['unicode-blank', 'id,\u3000\u00a0\n', /must not be blank \(column 2\)/],
    [
      'duplicate-multiline',
      '"first\nsecond","first\nsecond"\n',
      /"first\\nsecond" \(column 2, first declared in column 1\)$/,
    ],
  ];
  for (const [name, csv, message] of badColumns) {
    const invalid = run('snapshot', fixture(name + '.csv', csv));
    assert.equal(invalid.status, 2, invalid.stderr);
    assert.equal(invalid.stdout, '');
    assert.ok(invalid.stderr.startsWith('CSV '));
    assert.ok(invalid.stderr.includes(name + '.csv":'));
    const diagnostic = invalid.stderr.trimEnd();
    assert.equal(diagnostic.split('\n').length, 1);
    assert.match(diagnostic, message);
  }

  const controls = 'note\u0085\u009b31m\u2028\u2029\u202e尾';
  const escaped = 'note\\u0085\\u009b31m\\u2028\\u2029\\u202e尾';
  const controlCsv = fixture('controls.csv', 'transaction_id,amount,settled_at,' + controls + '\n');
  const textReport = run('check', contractPath, controlCsv);
  assert.equal(textReport.status, 0, textReport.stderr);
  assert.equal(textReport.stdout,
    'Compatible header\nINFO [extra_column] unexpected name "' + escaped + '" at input column [4]\n');
  const jsonReport = run('check', contractPath, controlCsv, '--json');
  assert.equal(jsonReport.status, 0, jsonReport.stderr);
  assert.equal(JSON.parse(jsonReport.stdout).issues[0].name, controls);
  const controlSnapshot = run('snapshot', controlCsv);
  assert.equal(controlSnapshot.status, 0, controlSnapshot.stderr);
  assert.equal(JSON.parse(controlSnapshot.stdout).columns[3].name, controls);
  const repeated = run('snapshot', fixture('duplicate-controls.csv', controls + ',' + controls));
  assert.equal(repeated.status, 2, repeated.stderr);
  assert.ok(repeated.stderr.includes('"' + escaped + '"'));
  assert.doesNotMatch(repeated.stderr, /[\u0085\u009b\u2028\u2029\u202e]/u);

  const fullHeader = '\uFEFF' + 'x'.repeat(65529) + '🧾';
  assert.equal(Buffer.byteLength(fullHeader), 65536);
  const headerAtLimit = run('snapshot', fixture('header-limit.csv', fullHeader + '\r\n'));
  assert.equal(headerAtLimit.status, 0, headerAtLimit.stderr);
  assert.equal(JSON.parse(headerAtLimit.stdout).columns[0].name, fullHeader.slice(1));
  const headerAtEof = run('snapshot', fixture('header-limit-eof.csv', fullHeader));
  assert.equal(headerAtEof.status, 0, headerAtEof.stderr);
  assert.equal(headerAtEof.stdout, headerAtLimit.stdout);
  for (const [name, suffix] of [['text', 'x'], ['quote', '"'], ['nul', '\0']]) {
    const result = run('snapshot', fixture('header-over-limit-' + name + '.csv', fullHeader + suffix + '\n'));
    assert.equal(result.status, 2, result.stderr);
    assert.match(result.stderr, /exceeds 65536 bytes/);
  }
  const quotedNewline = '"' + 'x'.repeat(65535) + '\n"\n';
  const quotedOverLimit = run('snapshot', fixture('quoted-newline-over-limit.csv', quotedNewline));
  assert.equal(quotedOverLimit.status, 2, quotedOverLimit.stderr);
  assert.match(quotedOverLimit.stderr, /exceeds 65536 bytes/);

  // The first read ends inside the emoji and comes after a CRLF inside quotes.
  const longName = 'start\r\n' + 'x'.repeat(4086) + '🧾"end';
  const multiline = fixture('multiline-chunk.csv', Buffer.concat([
    Buffer.from('"' + longName.replaceAll('"', '""') + '",amount\r\n'),
    Buffer.alloc(8192, 0xff),
  ]));
  const multilineResult = run('snapshot', multiline);
  assert.equal(multilineResult.status, 0, multilineResult.stderr);
  assert.deepEqual(JSON.parse(multilineResult.stdout).columns.map(column => column.name), [
    longName, 'amount',
  ]);

  const invalidContractPath = fixture('invalid.json', JSON.stringify({ ...contract, version: 2 }));
  const invalidContract = run('check', invalidContractPath, wideCsv, '--json');
  assert.equal(invalidContract.status, 2);
  assert.equal(invalidContract.stdout, '');
  assert.match(invalidContract.stderr, /^Contract .+invalid\.json": only contract version 1 is supported/);

  const utf8Contract = '\uFEFF' + JSON.stringify({ ...contract, description: '月度对账🧾' });
  const doubledBom = run(
    'check', fixture('double-bom.json', '\uFEFF' + utf8Contract), 'examples/payments-baseline.csv',
  );
  assert.equal(doubledBom.status, 2, doubledBom.stderr);
  assert.equal(doubledBom.stdout, '');
  assert.match(doubledBom.stderr, /^Contract .+double-bom\.json":/);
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
  const huge = '🧾'.repeat(4096);
  const longDuplicate = run('snapshot', fixture('long-duplicate.csv', huge + ',' + huge));
  assert.equal(longDuplicate.status, 2);
  assert.equal(longDuplicate.stdout, '');
  assert.ok(Buffer.byteLength(longDuplicate.stderr) < 4096);
  assert.match(longDuplicate.stderr, /long-duplicate\.csv": .+\[truncated\].+first declared in column 1\)\n$/);
  assert.doesNotMatch(longDuplicate.stderr, /\uFFFD/);
  for (const [name, contents, start, end] of [
    ['long-delimiter', JSON.stringify({ ...contract, delimiter: huge }),
      /unsupported delimiter/, /🧾"$/],
    ['long-alias', JSON.stringify({ ...contract, columns: [
      { ...contract.columns[0], aliases: [huge, huge] },
    ] }), /declared more than once/, /first declared in column 1\)$/],
    ['long-key', '{"' + huge + '":1,"' + huge + '":2}',
      /Duplicate key/i, /at line 1, column \d+$/],
  ]) {
    const result = run('check', fixture(name + '.json', contents), wideCsv, '--json');
    assert.equal(result.status, 2);
    assert.equal(result.stdout, '');
    assert.ok(Buffer.byteLength(result.stderr) < 4096);
    assert.match(result.stderr, start);
    assert.match(result.stderr, /\[truncated\]/);
    assert.match(result.stderr.trimEnd(), end);
    assert.doesNotMatch(result.stderr, /\uFFFD/);
  }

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
