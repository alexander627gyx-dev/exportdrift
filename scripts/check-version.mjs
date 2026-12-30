import { spawnSync } from 'node:child_process';
import { supported } from './compiler.mjs';

const [major, minor] = process.versions.node.split('.').map(Number);
if (major < 22 || (major === 22 && minor < 4) || typeof process.getBuiltinModule !== 'function') {
  console.error('ExportDrift requires Node.js 22.4 or newer. Found ' + process.version);
  process.exit(2);
}

const result = spawnSync('moonc', ['-v'], { encoding: 'utf8' });
if (result.error) throw result.error;
console.log([result.stdout, result.stderr].join('\n').trim());
if (!supported(result)) {
  console.error('ExportDrift requires moonc >= 1.0.0-rc3');
  process.exitCode = 1;
}
