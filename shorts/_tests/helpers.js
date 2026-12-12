'use strict';
// Shared helpers: run the shorts scripts black-box from a throw-away cwd.
const fs = require('fs');
const os = require('os');
const path = require('path');
const { spawnSync } = require('child_process');

const REPO = path.resolve(__dirname, '..', '..');
const SHORTS = path.join(REPO, 'shorts');

function tmpRoot() {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), 'shorts-test-'));
  fs.mkdirSync(path.join(root, 'shorts'), { recursive: true });
  return root;
}
function write(root, rel, content) {
  const p = path.join(root, rel);
  fs.mkdirSync(path.dirname(p), { recursive: true });
  fs.writeFileSync(p, content);
}
function run(script, args, cwd, env) {
  return spawnSync(process.execPath, [path.join(SHORTS, script), ...(args || [])], {
    cwd, encoding: 'utf8', env: Object.assign({}, process.env, env || {}), timeout: 30000,
  });
}
module.exports = { REPO, SHORTS, tmpRoot, write, run };
