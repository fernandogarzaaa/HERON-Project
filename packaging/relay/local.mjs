// The relay on this computer, in Cloudflare's own runtime, for tests and for trying it out:
//   npm ci --ignore-scripts && node local.mjs 8788
import { fileURLToPath } from "node:url";
import { Miniflare, convertV4MiniflareOptions } from "miniflare";

const here = (name) => fileURLToPath(new URL(name, import.meta.url));

export async function startRelay({ port = 0, connectsPerMinute = 300, bindings = {} } = {}) {
  const mf = new Miniflare(convertV4MiniflareOptions({
    host: "127.0.0.1",
    port,
    modules: ["worker.js", "connect.js", "push.js", "common.js"].map((name) => ({ type: "ESModule", path: here(name) })),
    modulesRoot: here("."),
    bindings,
    compatibilityDate: "2026-12-01",
    durableObjects: { ROOMS: { className: "Room", useSQLite: true } },
    ratelimits: { CONNECT_LIMIT: { namespace_id: "4103", simple: { limit: connectsPerMinute, period: 60 } } },
  }));
  const url = (await mf.ready).origin;
  return { url, fetch: (path, init) => mf.dispatchFetch(`${url}${path}`, init), stop: () => mf.dispose() };
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const relay = await startRelay({ port: Number(process.argv[2] ?? 8788) });
  console.log(relay.url);
}
