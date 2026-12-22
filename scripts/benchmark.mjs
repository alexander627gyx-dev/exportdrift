import { spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));
const args = process.argv.slice(2);
let cli = resolve(root, '_build/js/release/build/cmd/exportdrift/exportdrift.js');
let rows = 200000;
let files = 200;

for (let i = 0; i < args.length; i++) {
  if (args[i] === '--cli' && args[i + 1]) cli = resolve(args[++i]);
  else if (args[i] === '--rows' && args[i + 1]) rows = Number(args[++i]);
  else if (args[i] === '--files' && args[i + 1]) files = Number(args[++i]);
  else if (!args[i].startsWith('-')) cli = resolve(args[i]);
}
if (!Number.isInteger(rows) || rows <= 0 || !Number.isInteger(files) || files <= 0) {
  throw Error('Expected positive integer --rows and --files.');
}

const contract = resolve(root, 'examples/payments-contract.json');
const tmp = mkdtempSync(join(tmpdir(), 'exportdrift-bench-'));

function runTimed(label, cliArgs, expectedStatus) {
  const t0 = performance.now();
  const r = spawnSync(process.execPath, [cli, ...cliArgs], {
    encoding: 'utf8',
    maxBuffer: 16 * 1024 * 1024,
  });
  const ms = performance.now() - t0;
  if (r.error) throw r.error;
  if (r.status !== expectedStatus) {
    throw Error(`${label}: expected exit ${expectedStatus}, got ${r.status}: ${r.stderr}`);
  }
  return { ms, stdout: r.stdout };
}

function measureRssMiB(cliArgs, expectedStatus) {
  const rssFile = join(tmp, 'rss.txt');
  const hook = 'process.on("exit",()=>{try{process.getBuiltinModule("node:fs").writeFileSync(process.env.RSS_OUT,String(process.resourceUsage().maxRSS))}catch{}})';
  const r = spawnSync(process.execPath, [
    '--import', 'data:text/javascript,' + encodeURIComponent(hook), cli, ...cliArgs,
  ], {
    encoding: 'utf8',
    maxBuffer: 16 * 1024 * 1024,
    env: { ...process.env, RSS_OUT: rssFile },
  });
  if (r.status !== expectedStatus) return null;
  const kb = Number(readFileSync(rssFile, 'utf8').trim());
  return Number.isFinite(kb) && kb > 0 ? +(kb / 1024).toFixed(2) : null;
}

function verifyCsv(path, expectedHeader, expectedLines) {
  const data = readFileSync(path, 'utf8');
  const firstEnd = data.indexOf('\n');
  const firstLine = (firstEnd >= 0 ? data.slice(0, firstEnd) : data).replace(/\r$/, '');
  if (firstLine !== expectedHeader) throw Error(`Header mismatch: ${firstLine}`);
  let lines = 0;
  for (let i = 0; i < data.length; i++) if (data.charCodeAt(i) === 10) lines++;
  if (lines !== expectedLines) throw Error(`Line count mismatch: ${lines} != ${expectedLines}`);
  return Buffer.byteLength(data, 'utf8');
}

try {
  // 1. Directory batch + scan benchmark
  const dir = join(tmp, 'dir');
  mkdirSync(dir);
  for (let i = 0; i < files; i++) {
    const sub = join(dir, `region-${i % 10}`);
    mkdirSync(sub, { recursive: true });
    const p = join(sub, `f-${i}.csv`);
    if (i === 1) writeFileSync(p, 'transaction_id,settled_at\n1,2026-12-01\n', 'utf8');
    else if (i === 2) writeFileSync(p, '"transaction_id,amount\n1,2\n', 'utf8');
    else writeFileSync(p, '"Amount, CNY",交易编号,入账日期\n42.50,pay-1,2026-12-01\n', 'utf8');
  }
  const scanRes = runTimed('scan', ['scan', contract, dir, '--failures-only', '--json'], 2);
  const batchRes = runTimed('batch', ['batch', contract, dir, '--strict', '--json'], 1);

  // 2. Streaming normalize --out + positional reorder benchmark
  const inp = join(tmp, 'input.csv');
  const chunks = ['\uFEFF"Amount, CNY",交易编号,入账日期,Currency\r\n'];
  for (let i = 1; i <= rows; i++) {
    chunks.push(`"${(i % 1000).toFixed(2)}",pay-${i},2026-12-01,CNY\r\n`);
  }
  writeFileSync(inp, chunks.join(''), 'utf8');
  const inBytes = statSync(inp).size;

  const outNorm = join(tmp, 'norm.csv');
  const outReord = join(tmp, 'reord.csv');
  const normArgs = ['normalize', contract, inp, '--out', outNorm, '--extra', 'drop', '--delimiter', 'semicolon', '--default=note=DEFAULT', '--json'];
  const nRes = runTimed('normalize', normArgs, 0);
  const nOutBytes = verifyCsv(outNorm, 'transaction_id;amount;settled_at;note', rows + 1);
  const nRss = measureRssMiB(['normalize', contract, inp, '--out', join(tmp, 'norm-rss.csv'), '--extra', 'drop', '--delimiter', 'semicolon', '--default=note=DEFAULT', '--json'], 0);

  const rRes = runTimed('reorder', ['normalize', contract, inp, outReord], 0);
  const rOutBytes = verifyCsv(outReord, 'transaction_id,amount,settled_at,Currency', rows + 1);
  const rRss = measureRssMiB(['normalize', contract, inp, join(tmp, 'reord-rss.csv')], 0);

  console.log(JSON.stringify({
    files,
    rows,
    input_mib: +(inBytes / 1048576).toFixed(2),
    scan_ms: +scanRes.ms.toFixed(1),
    scan_files_per_sec: Math.round(files / (scanRes.ms / 1000)),
    batch_strict_ms: +batchRes.ms.toFixed(1),
    batch_files_per_sec: Math.round(files / (batchRes.ms / 1000)),
    normalize_ms: +nRes.ms.toFixed(1),
    normalize_rows_per_sec: Math.round(rows / (nRes.ms / 1000)),
    normalize_out_mib: +(nOutBytes / 1048576).toFixed(2),
    normalize_peak_rss_mib: nRss,
    reorder_ms: +rRes.ms.toFixed(1),
    reorder_rows_per_sec: Math.round(rows / (rRes.ms / 1000)),
    reorder_out_mib: +(rOutBytes / 1048576).toFixed(2),
    reorder_peak_rss_mib: rRss,
  }, null, 2));
} finally {
  rmSync(tmp, { recursive: true, force: true });
}
