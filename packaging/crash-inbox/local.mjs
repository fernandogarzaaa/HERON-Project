// The inbox on this computer, in Cloudflare's own runtime, for tests and for trying it out:
//   npm ci --ignore-scripts && node local.mjs 8789
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { Miniflare, convertV4MiniflareOptions } from "miniflare";

const here = (name) => fileURLToPath(new URL(name, import.meta.url));

export async function startInbox({ port = 0, perMinute = 10 } = {}) {
  const mf = new Miniflare(convertV4MiniflareOptions({
    host: "127.0.0.1",
    port,
    modules: [{ type: "ESModule", path: here("worker.js") }],
    modulesRoot: here("."),
    compatibilityDate: "2026-12-01",
    d1Databases: ["DB"],
    ratelimits: { SENDER_LIMIT: { namespace_id: "4201", simple: { limit: perMinute, period: 60 } } },
  }));
  const url = (await mf.ready).origin;
  const db = await mf.getD1Database("DB");
  const sql = readFileSync(here("migrations/0001_reports.sql"), "utf8").replace(/^--.*$/gm, "");
  for (const statement of sql.split(";").map((s) => s.trim()).filter(Boolean)) await db.prepare(statement).run();
  return { url, db, fetch: (path, init) => mf.dispatchFetch(`${url}${path}`, init), stop: () => mf.dispose() };
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const inbox = await startInbox({ port: Number(process.argv[2] ?? 8789) });
  console.log(inbox.url);
}
