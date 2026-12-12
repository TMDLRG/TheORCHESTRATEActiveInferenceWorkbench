'use strict';
// #77: build.sh/upload.sh were hard-wired to one Windows user's paths.
const test = require('node:test');
const assert = require('node:assert');
const fs = require('fs');
const path = require('path');
const { spawnSync } = require('child_process');

const SHORTS = path.resolve(__dirname, '..');
const REPO = path.resolve(SHORTS, '..');

for (const name of ['build.sh', 'upload.sh']) {
  test(`${name} has no machine-specific absolute paths`, () => {
    const src = fs.readFileSync(path.join(SHORTS, name), 'utf8');
    assert.doesNotMatch(src, /\/c\/Users\/|C:[\\/]Users|\/home\/\w+/);
  });

  test(`${name} is committed executable with LF endings`, () => {
    const src = fs.readFileSync(path.join(SHORTS, name), 'utf8');
    assert.doesNotMatch(src, /\r/);
    const r = spawnSync('git', ['ls-files', '-s', `shorts/${name}`], { cwd: REPO, encoding: 'utf8' });
    if (r.status === 0 && r.stdout.trim()) assert.match(r.stdout, /^100755 /);
  });
}

test('build.sh derives the repo root and fails clearly without a browser/ffmpeg', { skip: process.platform === 'win32' }, () => {
  const r = spawnSync('bash', [path.join(SHORTS, 'build.sh'), '01'], {
    env: { PATH: '/usr/bin:/bin', CHROME: '/nonexistent/chrome', FF: '/nonexistent/ffmpeg' }, encoding: 'utf8',
  });
  assert.notStrictEqual(r.status, 0);
  assert.match(r.stdout + r.stderr, /set CHROME|set FF/);
});
