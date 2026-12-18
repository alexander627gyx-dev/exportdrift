import assert from 'node:assert/strict';
import { spawn, spawnSync, execFileSync } from 'node:child_process';
import { resolve } from 'node:path';
import { mkdtempSync, readdirSync, rmdirSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { fileURLToPath } from 'node:url';

const cwd = fileURLToPath(new URL('../', import.meta.url));
const cli = resolve(process.argv[2] || cwd + '_build/js/debug/build/cmd/exportdrift/exportdrift.js');
const options = { cwd, stdio: 'inherit', timeout: 120000 };
if (!process.argv[2]) execFileSync('moon', ['build', '--target', 'js'], options);

// Run the same MoonBit assertions against an actual CLI subprocess.
execFileSync('moon', ['test', '--target', 'js', 'cmd/exportdrift'], {
  ...options,
  env: { ...process.env, EXPORTDRIFT_CLI: cli, EXPORTDRIFT_NODE: process.execPath },
});

// Simulate a runtime without the filesystem loader. Never report schema drift.
const unsupported = spawnSync(process.execPath, [
  '--import', 'data:text/javascript,process.getBuiltinModule=undefined',
  cli, 'check', 'examples/payments-contract.json', 'examples/payments-renamed.csv', '--json',
], { cwd, encoding: 'utf8', timeout: options.timeout });
if (unsupported.error) throw unsupported.error;
assert.equal(unsupported.status, 2, unsupported.stderr);
assert.equal(unsupported.stdout, '');
assert.match(unsupported.stderr.trim(), /^Contract ".*": ExportDrift requires Node\.js 22\.4 or newer$/);

// An unavailable hard link must never trigger a replacing rename.
const staging = mkdtempSync(resolve(tmpdir(), 'exportdrift-link-'));
try {
  const target = resolve(staging, 'new.csv');
  const inject = 'process.getBuiltinModule("node:fs").linkSync=()=>{throw Error("link unavailable")}';
  for (const args of [
    ['normalize', 'examples/payments-contract.json', 'examples/payments-renamed.csv', target],
    ['diff', 'examples/payments-contract.json', 'examples/payments-contract.json', '--out', target],
  ]) {
    const failed = spawnSync(process.execPath, [
      '--import', 'data:text/javascript,' + encodeURIComponent(inject), cli, ...args,
    ], { cwd, encoding: 'utf8', timeout: options.timeout });
    if (failed.error) throw failed.error;
    assert.equal(failed.status, 2, failed.stderr);
    assert.match(failed.stderr, /link unavailable/);
    assert.deepEqual(readdirSync(staging), []);
  }
} finally {
  rmdirSync(staging);
}

// Only the parent process can close the output pipe before a write.
const child = spawn(process.execPath, [
  cli, 'check', 'examples/payments-contract.json', 'examples/payments-renamed.csv', '--json',
], { ...options, stdio: ['ignore', 'pipe', 'pipe'] });
let stderr = '';
child.stderr.setEncoding('utf8').on('data', chunk => { stderr += chunk; });
child.stdout.destroy();
const status = await new Promise((done, fail) => {
  child.once('error', fail);
  child.once('close', done);
});
assert.equal(status, 2, stderr);
assert.match(stderr, /^Cannot write to stdout:/m);
console.log('ExportDrift CLI smoke tests passed.');
