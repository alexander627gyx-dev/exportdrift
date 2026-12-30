import assert from 'node:assert/strict';
import test from 'node:test';
import { supported } from './compiler.mjs';

for (const [stdout, expected, stderr = '', status = 0] of [
  ['v1.0.0-rc1+abcdef (2026-11-26)', false],
  ['warning: cache unavailable', false, 'v1.0.0-rc2+abc123'],
  ['v1.0.0', true],
  ['v1.0.0-rc.1', false],
  ['1.0.0-rc-2', false],
  ['1.0.0-rc2.9', false],
  ['1.0.0-beta9', false],
  ['v1.0.0-rc3+59b6157b9 (2026-12-22)', true],
  ['moonc version: v1.0.0-rc3', true],
  ['v1.0.0-rc.3', true],
  ['warning: cache unavailable', true, 'v1.0.0-rc3+abc123'],
  ['1.0.0-rc4', true],
  ['1.0.0-rc10', true],
  ['1.0.1', true],
  ['1.2.0', true],
  ['2.0.0', true],
  ['1.0.0-rc03', false],
  ['1.0.0-rc3dirty', false],
  ['moonc v1.0.0-rc3+\nv1.0.0', false],
  ['v1.0.0-rc3', false, 'v1.0.0'],
  ['v1.0.0-rc3', false, '', 1],
  ['', false],
  ['moonc version 0.9.9 (build (local))\nv1.0.0', false],
  ['moonc v1.0.0-rc1+\nv1.1.0', false],
  ['moonc version: v1.0.0-rc2 (2026-12-04)', false],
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
