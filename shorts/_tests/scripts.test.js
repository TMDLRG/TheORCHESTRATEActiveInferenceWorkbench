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

// #77 leftover: make_slides.sh and shorts/upload_batch.md still hard-coded one user's
// folder, and LINKEDIN_PLAN.md said the MP4s were in the repository.
const tracked = (pattern) => {
  const r = spawnSync('git', ['ls-files', pattern], { cwd: REPO, encoding: 'utf8' });
  return r.status === 0 ? r.stdout.split('\n').filter(Boolean) : [];
};

test('no shorts/blog-assets script or shorts doc hard-codes a user folder', () => {
  const files = [...tracked('shorts/*.sh'), ...tracked('blog-assets/*.sh'), ...tracked('shorts/*.md')];
  assert.ok(files.length >= 5, `found ${files.length} files`);
  const offenders = files.filter((f) => /\/c\/Users\/|C:[\\/]Users[\\/]|\/home\/\w+\//.test(fs.readFileSync(path.join(REPO, f), 'utf8')));
  assert.deepStrictEqual(offenders, []);
});

test('the LinkedIn docs do not say the MP4s are in the repository', () => {
  assert.deepStrictEqual(tracked('*.mp4'), []);
  for (const f of ['shorts/LINKEDIN_PLAN.md', 'shorts/LINKEDIN_PROMPT.md']) {
    const src = fs.readFileSync(path.join(REPO, f), 'utf8');
    assert.doesNotMatch(src, /sitting in the repo|in the repo\. Nothing to generate/i, f);
  }
  assert.match(fs.readFileSync(path.join(REPO, 'shorts/LINKEDIN_PLAN.md'), 'utf8'), /NOT in this repository/);
});
