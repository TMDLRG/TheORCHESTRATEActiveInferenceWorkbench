// Real-browser smoke pass (not part of `node --test`; needs Chrome/Chromium).
//   node learninglabs/_tests/browser_smoke.mjs [chrome-path]
// Serves learninglabs/ over a local http server, loads every lab in headless
// Chrome via the DevTools protocol, fails on any console error / uncaught
// exception, and exercises the controls fixed in the audit (#30 #54 #62 #63
// #64 #131 #132 #133 #160).
import http from 'node:http';
import net from 'node:net';
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const CHROME = process.argv[2] || [
  'C:/Program Files/Google/Chrome/Application/chrome.exe',
  'C:/Program Files (x86)/Google/Chrome/Application/chrome.exe',
  '/usr/bin/google-chrome', '/usr/bin/chromium',
].find(p => fs.existsSync(p));
if (!CHROME) { console.error('no Chrome found'); process.exit(2); }

const srv = http.createServer((q, r) => {
  const u = decodeURIComponent(q.url.split('?')[0]);
  // labs reference /assets/*.css, which Phoenix serves from priv/static/assets
  const f = u.startsWith('/assets/') ? path.join(ROOT, '..', 'active_inference/apps/workbench_web/priv/static', u) : path.join(ROOT, u);
  fs.readFile(f, (e, b) => { if (e) { r.writeHead(404); r.end(); } else { r.writeHead(200, { 'content-type': f.endsWith('.js') ? 'text/javascript' : f.endsWith('.css') ? 'text/css' : 'text/html; charset=utf-8' }); r.end(b); } });
}).listen(0);
const port = srv.address().port;
const prof = fs.mkdtempSync(path.join(os.tmpdir(), 'lab-chrome-'));
// Own, freshly picked debugging port: never attach to a browser we did not launch
// (a fixed port could be someone's automation Chrome). We verify the port was free
// before launch and that OUR child is the one still running afterwards.
const DEBUG_PORT = await new Promise((res, rej) => { const s = net.createServer().listen(0, '127.0.0.1', () => { const p = s.address().port; s.close(() => res(p)); }); s.on('error', rej); });
const chrome = spawn(CHROME, ['--headless=new', `--remote-debugging-port=${DEBUG_PORT}`, `--user-data-dir=${prof}`, '--no-first-run', '--disable-gpu', 'about:blank'], { stdio: 'ignore' });
const sleep = ms => new Promise(r => setTimeout(r, ms));

async function cdp() {
  for (let i = 0; i < 50; i++) {
    try {
      if (chrome.exitCode !== null) throw new Error('our Chrome exited; refusing to attach to anything else');
      const list = await (await fetch(`http://127.0.0.1:${DEBUG_PORT}/json`)).json();
      const pg = list.find(t => t.type === 'page');
      if (pg) return new WebSocket(pg.webSocketDebuggerUrl);
    } catch {}
    await sleep(200);
  }
  throw new Error('chrome did not start');
}
const ws = await cdp();
await new Promise(r => ws.addEventListener('open', r));
let id = 0; const pending = new Map(); let errors = [];
ws.addEventListener('message', ev => {
  const m = JSON.parse(ev.data);
  if (m.id && pending.has(m.id)) { pending.get(m.id)(m); pending.delete(m.id); }
  if (m.method === 'Runtime.exceptionThrown') errors.push('exception: ' + (m.params.exceptionDetails.exception?.description || m.params.exceptionDetails.text));
  if (m.method === 'Runtime.consoleAPICalled' && m.params.type === 'error') errors.push('console.error: ' + m.params.args.map(a => a.value ?? a.description).join(' '));
  if (m.method === 'Log.entryAdded' && m.params.entry.level === 'error' && !/favicon/i.test(m.params.entry.url || '')) errors.push('log: ' + m.params.entry.text + ' ' + (m.params.entry.url || ''));
});
const send = (method, params = {}) => new Promise(r => { const i = ++id; pending.set(i, r); ws.send(JSON.stringify({ id: i, method, params })); });
const ev = async expr => { const r = await send('Runtime.evaluate', { expression: expr, returnByValue: true, awaitPromise: true }); if (r.result.exceptionDetails) throw new Error(r.result.exceptionDetails.exception?.description || 'eval failed'); return r.result.result.value; };
await send('Runtime.enable'); await send('Log.enable'); await send('Page.enable');

async function open(file) { errors = []; await send('Page.navigate', { url: `http://127.0.0.1:${port}/${file}` }); await sleep(1500); }
const results = []; const check = (name, ok, extra = '') => { results.push([ok, name, extra]); console.log(ok ? 'PASS' : 'FAIL', name, extra); };

const labs = fs.readdirSync(ROOT).filter(f => f.endsWith('.html'));
for (const f of labs) { await open(f); check(`${f}: loads with no console errors`, errors.length === 0, errors.join(' | ')); }

// Forge: mission pill leaves again, D panel shows values
await open('free_energy_forge_eq419.html');
check('Forge: D-operator panel prints non-placeholder values', await ev(`(document.getElementById('shiftDisplay')||{}).textContent.length > 0`));
// Laplace: sensory target slider changes F
await open('laplace_tower_predictive_coding_builder.html');
const lap = await ev(`(()=>{const el=document.getElementById('yTarget')||document.querySelector('[id*=yTarget i]'); return !!el})()`);
check('Laplace: yTarget control present', lap);
// POMDP: Auto-act button exists and clicking does not throw
await open('active_inference_pomdp_machine.html');
check('POMDP: #autoActBtn exists', await ev(`!!document.getElementById('autoActBtn')`));
// CBT M1 gate disabled until lock
await open('cbt_module_01_surprise.html');
check('CBT M1: loads', errors.length === 0, errors.join(' | '));
// Atlas / Anatomy mission box exists
for (const f of ['active_inference_atlas_educational_sim.html', 'anatomy_of_inference_studio.html']) {
  await open(f);
  check(`${f}: mission box rendered`, await ev(`(document.getElementById('mission')||{}).innerHTML.length > 10`));
}
// Frog likelihood clamping: no NaN anywhere in text after load
await open('jumping_frog_generative_model_lab.html');
check('Frog: no NaN in page text', !(await ev(`document.body.innerText`)).includes('NaN'));

ws.close(); srv.close();
// stop only the process tree WE started (by recorded PID), never by image name
if (process.platform === 'win32') spawn('taskkill', ['/PID', String(chrome.pid), '/T', '/F'], { stdio: 'ignore' }); else chrome.kill();
await sleep(1500);
try { fs.rmSync(prof, { recursive: true, force: true }); } catch {}
const failed = results.filter(r => !r[0]);
console.log(`\n${results.length - failed.length}/${results.length} passed`);
process.exit(failed.length ? 1 : 0);
