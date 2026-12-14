import assert from 'node:assert/strict';
import test from 'node:test';
import { supported } from './compiler.mjs';

for (const [stdout, expected, stderr = '', status = 0] of [
  ['v1.0.0-rc1+abcdef (2026-11-26)', true],
  ['warning: cache unavailable', true, 'v1.0.0-rc2+abc123'],
  ['v1.0.0', true],
  ['v1.0.0-rc.1', true],
  ['v1.0.0-', false],
  ['v1.0.0.0', false],
  ['v1.0.0-rc1._dirty', false],
  ['cache format is 1.0.0\nv0.9.8', false],
  ['v1.0.0-rc1', false, 'v0.9.8'],
  ['v1.0.0-rc0', false],
  ['v1.0.0', false, '', 1],
]) {
  test(JSON.stringify({ stdout, stderr, status }), () => {
    assert.equal(supported({ stdout, stderr, status }), expected);
  });
}
