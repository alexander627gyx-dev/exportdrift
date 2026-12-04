import { spawnSync } from 'node:child_process';

const command = spawnSync('moonc', ['-v'], { encoding: 'utf8' });
if (command.error) throw command.error;
const output = [command.stdout, command.stderr].join('\n').trim();
console.log(output);
const version = output.match(/\bv?(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?/);
if (command.status !== 0 || !version) {
  throw Error('Could not determine the installed MoonBit compiler version.');
}
const [, major, minor, patch, prerelease] = version;
const supported = Number(major) > 1 ||
  (Number(major) === 1 && (Number(minor) > 0 || Number(patch) > 0 ||
    !prerelease || /^rc[.-]?[1-9]\d*(?:[.-].*)?$/.test(prerelease)));
if (!supported) throw Error('ExportDrift requires moonc 1.0.0-rc1 or newer.');
