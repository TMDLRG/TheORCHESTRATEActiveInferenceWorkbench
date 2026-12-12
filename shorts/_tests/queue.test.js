'use strict';
// Regression tests for GitHub issues #77 / #144 / #39 (shorts pipeline).
// Run: node --test shorts/_tests/
const test = require('node:test');
const assert = require('node:assert');
const fs = require('fs');
const http = require('http');
const path = require('path');
const { tmpRoot, write, run } = require('./helpers');


function seedQueue(root, entries) {
  write(root, 'shorts/queue.json', JSON.stringify(entries, null, 2));
}
function readQueue(root) {
  return JSON.parse(fs.readFileSync(path.join(root, 'shorts/queue.json'), 'utf8'));
}
const scheduled = (n, extra) => Object.assign({
  n, file_path: `/app/content/media/shorts/${n}/short-${n}.mp4`, title: `t${n}`, description: 'd',
  tags: [], privacy: 'public', category_id: '27', status: 'scheduled',
  schedule_id: `sid-${n}`, scheduled_time: '2026-04-24T21:48:00Z',
}, extra || {});

test('build_queue.js keeps queue.json entries and scheduled/uploaded status', () => {
  const root = tmpRoot();
  const seed = [];
  for (let n = 28; n <= 111; n++) seed.push(scheduled(n));
  seed[0].status = 'live'; seed[0].video_id = 'abc123'; seed[0].url = 'https://www.youtube.com/shorts/abc123';
  seedQueue(root, seed);
  const r = run('build_queue.js', [], root);
  assert.strictEqual(r.status, 0, r.stderr);
  const q = readQueue(root);
  assert.strictEqual(q.length, 84, 'entries 101-111 must not be truncated away');
  assert.strictEqual(q.filter(e => e.status === 'scheduled').length, 83);
  assert.strictEqual(q[0].status, 'live');
  assert.strictEqual(q[0].video_id, 'abc123');
  assert.strictEqual(q[1].schedule_id, 'sid-29');
});

test('build_queue.js is idempotent and adds missing entries as pending', () => {
  const root = tmpRoot();
  seedQueue(root, [scheduled(28)]);
  assert.strictEqual(run('build_queue.js', [], root).status, 0);
  const first = fs.readFileSync(path.join(root, 'shorts/queue.json'), 'utf8');
  assert.strictEqual(run('build_queue.js', [], root).status, 0);
  assert.strictEqual(fs.readFileSync(path.join(root, 'shorts/queue.json'), 'utf8'), first);
  const q = readQueue(root);
  assert.strictEqual(q.find(e => e.n === 28).status, 'scheduled');
  assert.strictEqual(q.find(e => e.n === 29).status, 'pending');
  assert.strictEqual(new Set(q.map(e => e.n)).size, q.length);
});

test('build_queue.js prior-parts block is relative to the short and only uses known ids', () => {
  const root = tmpRoot();
  const seed = [scheduled(28, { status: 'live', video_id: 'vidAAA' })];
  seedQueue(root, seed);
  assert.strictEqual(run('build_queue.js', [], root).status, 0);
  const q = readQueue(root);
  const d29 = q.find(e => e.n === 29).description;
  assert.match(d29, /Part 28: https:\/\/www\.youtube\.com\/shorts\/vidAAA/);
  assert.doesNotMatch(d29, /Part 29:/);
  const d100 = q.find(e => e.n === 100).description;
  assert.match(d100, /Part 28: .*vidAAA/); // still the nearest known ids, never fabricated
});

function fakeApi() {
  const hits = [];
  const srv = http.createServer((req, res) => {
    let b = ''; req.on('data', c => b += c);
    req.on('end', () => {
      hits.push(JSON.parse(b || '{}'));
      res.setHeader('content-type', 'application/json');
      res.end(JSON.stringify({ success: true, id: 'new-' + hits.length }));
    });
  });
  return new Promise(res => srv.listen(0, '127.0.0.1', () => res({ srv, hits, port: srv.address().port })));
}
function runAsync(script, cwd, env) {
  const { spawn } = require('child_process');
  const { SHORTS } = require('./helpers');
  return new Promise((resolve) => {
    const p = spawn(process.execPath, [path.join(SHORTS, script)], { cwd, env: Object.assign({}, process.env, env) });
    let out = ''; p.stdout.on('data', d => out += d); p.stderr.on('data', d => out += d);
    p.on('close', code => resolve({ code, out }));
  });
}

test('schedule_101_111.js is idempotent: no duplicates, no re-scheduling', async () => {
  const api = await fakeApi();
  try {
    const root = tmpRoot();
    const seed = [];
    for (let n = 28; n <= 111; n++) seed.push(scheduled(n));
    seedQueue(root, seed);
    const env = { SHORTS_API_PORT: String(api.port) };
    const r1 = await runAsync('schedule_101_111.js', root, env);
    assert.strictEqual(r1.code, 0, r1.out);
    const r2 = await runAsync('schedule_101_111.js', root, env);
    assert.strictEqual(r2.code, 0, r2.out);
    const q = readQueue(root);
    assert.strictEqual(q.length, 84);
    assert.strictEqual(new Set(q.map(e => e.n)).size, 84);
    assert.strictEqual(q.filter(e => e.status !== 'scheduled').length, 0);
    assert.strictEqual(api.hits.length, 0, 'already-scheduled shorts must not be re-posted');
    assert.strictEqual(q.find(e => e.n === 101).schedule_id, 'sid-101');
  } finally { api.srv.close(); }
});

test('schedule_101_111.js adds only the missing ids and schedules only those', async () => {
  const api = await fakeApi();
  try {
    const root = tmpRoot();
    const seed = [];
    for (let n = 28; n <= 105; n++) seed.push(scheduled(n));
    seedQueue(root, seed);
    const r = await runAsync('schedule_101_111.js', root, { SHORTS_API_PORT: String(api.port) });
    assert.strictEqual(r.code, 0, r.out);
    const q = readQueue(root);
    assert.strictEqual(q.length, 84);
    assert.strictEqual(api.hits.length, 6); // 106..111
    assert.strictEqual(q.find(e => e.n === 106).status, 'scheduled');
    assert.strictEqual(q.find(e => e.n === 101).schedule_id, 'sid-101');
  } finally { api.srv.close(); }
});

