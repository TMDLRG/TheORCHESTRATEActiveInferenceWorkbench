'use strict';
// Shared queue.json helpers. The queue is the publishing state (status,
// schedule ids, video ids), so generators may only ADD entries and refresh
// metadata of entries that have not been scheduled yet -- never truncate or
// reset anything that already carries upload state.
const fs = require('fs');

const ADVANCED = new Set(['scheduled', 'uploading', 'live', 'uploaded', 'failed']);

function loadQueue(p) {
  if (!fs.existsSync(p)) return [];
  const q = JSON.parse(fs.readFileSync(p, 'utf-8'));
  if (!Array.isArray(q)) throw new Error(`${p} is not a JSON array`);
  return q;
}

// Collapse duplicate ids, keeping the entry with the most progressed status
// (ties: the first one seen), and sort by n.
function dedupe(queue) {
  const byN = new Map();
  for (const e of queue) {
    const cur = byN.get(e.n);
    if (!cur || (!ADVANCED.has(cur.status) && ADVANCED.has(e.status))) byN.set(e.n, e);
  }
  return [...byN.values()].sort((a, b) => a.n - b.n);
}

// Merge generated entries into an existing queue. Existing entries win:
// status/schedule_id/scheduled_time/video_id/url are preserved verbatim; only
// still-pending entries get their title/description/tags refreshed.
function mergeQueue(existing, generated) {
  const out = dedupe(existing);
  const idx = new Map(out.map(e => [e.n, e]));
  for (const g of generated) {
    const cur = idx.get(g.n);
    if (!cur) {
      const e = Object.assign({}, g);
      out.push(e); idx.set(e.n, e);
    } else if (!ADVANCED.has(cur.status)) {
      for (const k of ['file_path', 'title', 'description', 'tags', 'privacy', 'category_id']) cur[k] = g[k];
    }
  }
  return out.sort((a, b) => a.n - b.n);
}

function saveQueue(p, queue) {
  fs.writeFileSync(p, JSON.stringify(queue, null, 2));
}

module.exports = { loadQueue, saveQueue, dedupe, mergeQueue, ADVANCED };
