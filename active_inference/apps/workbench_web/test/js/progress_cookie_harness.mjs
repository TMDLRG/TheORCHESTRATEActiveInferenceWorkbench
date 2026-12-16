// Runs the real priv/static/assets/app.js with a cookie jar that behaves like a
// browser's: a cookie whose name + value pass 4,096 bytes is dropped, silently.
//
// Input, env PROGRESS_INPUT: {"cookie": "<stored suite_progress value>", "marks": [detail]}
// Output: {"cookie": "<value the browser now holds>", "synced": <what ProgressSync sends>}
import { readFileSync } from "node:fs";
import vm from "node:vm";

const source = readFileSync(new URL("../../priv/static/assets/app.js", import.meta.url), "utf8");
const { cookie, marks } = JSON.parse(process.env.PROGRESS_INPUT);

const jar = new Map(cookie ? [["suite_progress", cookie]] : []);
const listeners = {};
let hooks;

const document = {
  readyState: "loading",
  addEventListener() {},
  querySelector: () => ({ getAttribute: () => "csrf" }),
  get cookie() {
    return [...jar].map(([name, value]) => `${name}=${value}`).join("; ");
  },
  set cookie(text) {
    const pair = text.split(";")[0];
    const at = pair.indexOf("=");
    const name = pair.slice(0, at);
    const value = pair.slice(at + 1);
    if (Buffer.byteLength(name) + Buffer.byteLength(value) <= 4096) jar.set(name, value);
  },
};

const window = {
  addEventListener: (type, fn) => (listeners[type] ??= []).push(fn),
  Phoenix: { Socket: class {} },
  LiveView: {
    LiveSocket: class {
      constructor(_path, _socket, opts) {
        hooks = opts.hooks;
      }
      connect() {}
    },
  },
};

vm.runInNewContext(source, { window, document });

for (const detail of marks) for (const fn of listeners["phx:progress_mark"]) fn({ detail });

let synced;
hooks.ProgressSync.mounted.call({ pushEvent: (_event, payload) => (synced = payload.progress) });

process.stdout.write(JSON.stringify({ cookie: jar.get("suite_progress") ?? "", synced }));
