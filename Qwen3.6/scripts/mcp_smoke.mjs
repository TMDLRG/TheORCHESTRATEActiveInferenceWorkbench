#!/usr/bin/env node
// MCP-over-SSE smoke test (#182). Exit 0 = PASS, 2 = server answered wrongly,
// 1 = could not connect / timeout / bad arguments.
//
// Usage: node mcp_smoke.mjs [--expect-tool NAME ...]
//   MCP_HOST (default 127.0.0.1), MCP_PORT (default 7711), MCP_PATH (default /sse),
//   MCP_KEY (optional bearer token), MCP_TIMEOUT_MS (default 10000)
//
// It performs `initialize` AND `tools/list` and checks that each response echoes
// the request id and carries a result (the earlier shell test only checked
// `initialize`, so a server with a broken `tools/list` passed). SSE frames are
// parsed per spec: CRLF, LF or CR line endings, multi-line `data:` fields.
import http from "node:http";

const host = process.env.MCP_HOST ?? "127.0.0.1";
const port = Number(process.env.MCP_PORT ?? 7711);
const path = process.env.MCP_PATH ?? "/sse";
const key = process.env.MCP_KEY ?? "";
const timeoutMs = Number(process.env.MCP_TIMEOUT_MS ?? 10000);
const expectTools = [];
for (let i = 2; i < process.argv.length; i++) {
  if (process.argv[i] === "--expect-tool") expectTools.push(process.argv[++i]);
}

const headers = key ? { Authorization: `Bearer ${key}` } : {};

/** Incremental SSE parser: feed text, get {event, data} frames. */
export function createSseParser(onFrame) {
  let buf = "";
  let carry = "";
  return (chunk) => {
    // A "\r" at the very end of a chunk may be the first half of "\r\n" split by
    // TCP; hold it back until the next chunk (found against the real MCP server:
    // converting it early produced a bogus blank line and a corrupt endpoint).
    let incoming = carry + chunk;
    carry = incoming.endsWith("\r") ? "\r" : "";
    if (carry) incoming = incoming.slice(0, -1);
    // A frame ends at a blank line; normalise all three line-ending styles first.
    buf += incoming;
    buf = buf.replace(/\r\n|\r/g, "\n");
    let idx;
    while ((idx = buf.indexOf("\n\n")) !== -1) {
      const raw = buf.slice(0, idx);
      buf = buf.slice(idx + 2);
      let event = "message";
      const data = [];
      for (const line of raw.split("\n")) {
        if (line.startsWith(":") || line === "") continue;
        const c = line.indexOf(":");
        const field = c === -1 ? line : line.slice(0, c);
        let value = c === -1 ? "" : line.slice(c + 1);
        if (value.startsWith(" ")) value = value.slice(1);
        if (field === "event") event = value;
        else if (field === "data") data.push(value);
      }
      onFrame({ event, data: data.join("\n") });
    }
  };
}

function fail(code, msg) {
  console.error(msg);
  process.exit(code);
}

const pending = new Map();
let endpoint = null;
let resolveEndpoint;
const endpointReady = new Promise((r) => (resolveEndpoint = r));

const req = http.request({ host, port, path, method: "GET", headers: { ...headers, Accept: "text/event-stream" }, timeout: timeoutMs }, (res) => {
  if (res.statusCode !== 200) fail(1, `SSE status ${res.statusCode}`);
  res.setEncoding("utf8");
  res.on("data", createSseParser(({ event, data }) => {
    if (event === "endpoint") { endpoint = data; resolveEndpoint(); }
    else if (event === "message") {
      try {
        const msg = JSON.parse(data);
        const waiter = pending.get(msg.id);
        if (waiter) { pending.delete(msg.id); waiter(msg); }
      } catch { /* ignore non-JSON frames */ }
    }
  }));
});
req.on("timeout", () => fail(1, `connect timeout after ${timeoutMs}ms`));
req.on("error", (e) => fail(1, `connect error: ${e.message}`));
req.end();

function post(body) {
  return new Promise((resolve, reject) => {
    const payload = JSON.stringify(body);
    const p = http.request({ host, port, path: endpoint, method: "POST", headers: { ...headers, "Content-Type": "application/json", "Content-Length": Buffer.byteLength(payload) } }, (res) => {
      res.resume();
      res.on("end", () => (res.statusCode >= 200 && res.statusCode < 300 ? resolve() : reject(new Error(`POST ${res.statusCode}`))));
    });
    p.on("error", reject);
    p.end(payload);
  });
}

async function call(id, method, params) {
  const answer = new Promise((resolve, reject) => {
    pending.set(id, resolve);
    setTimeout(() => reject(new Error(`no response to ${method} (id ${id}) within ${timeoutMs}ms`)), timeoutMs).unref();
  });
  await post({ jsonrpc: "2.0", id, method, params });
  return answer;
}

(async () => {
  await Promise.race([endpointReady, new Promise((_, rej) => setTimeout(() => rej(new Error("no endpoint event")), timeoutMs).unref())]);
  const init = await call(1, "initialize", { protocolVersion: "2024-11-05", capabilities: {}, clientInfo: { name: "smoke", version: "1.0" } });
  if (init.id !== 1 || !init.result) fail(2, `FAIL initialize: ${JSON.stringify(init)}`);
  await post({ jsonrpc: "2.0", method: "notifications/initialized" }).catch(() => {});
  const list = await call(2, "tools/list", {});
  if (list.id !== 2 || !list.result || !Array.isArray(list.result.tools)) fail(2, `FAIL tools/list: ${JSON.stringify(list)}`);
  const names = list.result.tools.map((t) => t.name);
  for (const want of expectTools) if (!names.includes(want)) fail(2, `FAIL: tool ${want} missing (have ${names.join(", ")})`);
  console.log(`PASS: initialize + tools/list ok (${names.length} tools: ${names.join(", ")})`);
  process.exit(0);
})().catch((e) => fail(1, `ERR: ${e.message}`));
