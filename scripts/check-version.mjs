import { spawnSync } from 'node:child_process';

const command = spawnSync('moonc', ['-v'], { encoding: 'utf8' });
if (command.error) throw command.error;
const output = [command.stdout, command.stderr].join('\n').trim();
console.log(output);

// moonc prints a version token, optionally followed by a build description.
// Inspect whole lines so a warning or malformed suffix cannot supply a version.
const compilerLine = /^(?:moonc(?:[ \t]+version:?)?[ \t]+)?v?(\S+)(?:[ \t]+\([^()]+\))?$/;
const versionNumber = '0|[1-9]\\d*';
const identifiers = '[0-9A-Za-z-]+(?:\\.[0-9A-Za-z-]+)*';
const versionToken = new RegExp(
  '^(?<release>(?<major>' + versionNumber + ')\\.(?<minor>' + versionNumber +
  ')\\.(?<patch>' + versionNumber + ')(?:-(?<prerelease>' + identifiers + '))?)' +
  '(?:\\+' + identifiers + ')?$',
);
const versions = [];
for (const line of output.split(/\r?\n/)) {
  const token = compilerLine.exec(line.trim())?.[1];
  if (!token) continue;
  const candidate = versionToken.exec(token)?.groups;
  if (!candidate || candidate.prerelease?.split('.').some(part => /^0\d+$/.test(part))) continue;
  versions.push(candidate);
}
const [version] = versions;
if (command.status !== 0 || !version || versions.some(candidate => candidate.release !== version.release)) {
  throw Error('Could not determine the installed MoonBit compiler version.');
}
const { major, minor, patch, prerelease } = version;
const supported = Number(major) > 1 ||
  (Number(major) === 1 && (Number(minor) > 0 || Number(patch) > 0 ||
    !prerelease || /^rc[.-]?[1-9]\d*(?:[.-].*)?$/.test(prerelease)));
if (!supported) throw Error('ExportDrift requires moonc 1.0.0-rc1 or newer.');
