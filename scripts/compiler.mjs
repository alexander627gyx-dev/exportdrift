// Accept an entire compiler version line, never a version embedded in a warning.
const line = /^(?:moonc(?:[ \t]+version:?)?[ \t]+)?v?(\S+)(?:[ \t]+\([^()]+\))?$/;
const version = /^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(?:-([\w.-]+))?(?:\+([\w.-]+))?$/;
const valid = part => /^[a-zA-Z0-9-]+$/.test(part);

export function supported({ status, stdout, stderr }) {
  if (status !== 0) return false;
  let release;
  for (const text of (stdout + '\n' + stderr).split(/\r?\n/)) {
    const trimmed = text.trim();
    const token = line.exec(trimmed)?.[1];
    const match = token && version.exec(token);
    if (!match) {
      // A malformed compiler version must not be masked by another tool's version.
      if (/^moonc\s+(?:version:?\s+)?v?\d/.test(trimmed)) return false;
      continue;
    }
    const [, major, minor, patch, pre, build] = match;
    if (build && !build.split('.').every(valid)) return false;
    if (pre && pre.split('.').some(part => !valid(part) || /^0\d+$/.test(part))) return false;
    const current = token.split('+')[0];
    if (release && release !== current) return false;
    release = current;
    if (major === '0') return false;
    if (major === '1' && minor === '0' && patch === '0' && pre) {
      // Compare the candidate number numerically, so rc10 follows rc3.
      const candidate = /^rc[.-]?([1-9]\d*)(?:[.-].+)?$/.exec(pre);
      if (!candidate || Number(candidate[1]) < 3) return false;
    }
  }
  return Boolean(release);
}
