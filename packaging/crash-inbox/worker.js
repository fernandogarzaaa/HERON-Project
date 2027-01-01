// Where Heron's crash reports go when someone presses Send: a Cloudflare Worker with one table.
//
// It takes a report, and nothing else. No address here gives a report back: the owner reads them in
// Cloudflare's own dashboard or with wrangler (README.md). It keeps nothing about who sent one.

const MAX_BYTES = 16 * 1024;
/** The most new reports in one day, so that nobody can fill the free database. */
const MOST_A_DAY = 500;
const KEEP_DAYS = 90;

// The fields of `Report` in src/crash_reports.rs. Anything else is refused.
const words = (most) => (v) => typeof v === "string" && v.length <= most;
const one = (...choices) => (v) => choices.includes(v);
const REQUIRED = {
  what: one("panic", "signal", "exit_code"),
  heron_version: words(40),
  build: one("release", "debug"),
  os: words(40),
  os_version: words(40),
  cpu: words(40),
  when: (v) => typeof v === "string" && /^\d{4}-\d{2}-\d{2} \d{2}:00 UTC$/.test(v),
};
const OPTIONAL = {
  running_for: words(40),
  thread: words(40),
  place: words(300),
  message: words(MAX_BYTES),
  functions: (v) => Array.isArray(v) && v.length <= 40 && v.every(words(MAX_BYTES)),
  functions_note: words(300),
  number: Number.isInteger,
};

class Refused extends Error {
  constructor(status, message) {
    super(message);
    this.status = status;
  }
}

const reply = (status, body) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json", "cache-control": "no-store" } });

const day = (time) => new Date(time).toISOString().slice(0, 10);

/** The body as text. Reading stops at the limit, whatever the sender said its length was. */
async function read(request) {
  const chunks = [];
  let size = 0;
  for await (const chunk of request.body ?? []) {
    size += chunk.byteLength;
    if (size > MAX_BYTES) throw new Refused(413, "The report is too long.");
    chunks.push(chunk);
  }
  return new Blob(chunks).text();
}

export function parse(text) {
  let report;
  try {
    report = JSON.parse(text);
  } catch {
    throw new Refused(400, "That is not a crash report.");
  }
  const fields = report && typeof report === "object" && !Array.isArray(report) ? Object.entries(report) : [];
  const known = ([name, value]) => {
    const check = Object.hasOwn(REQUIRED, name) ? REQUIRED[name] : Object.hasOwn(OPTIONAL, name) && OPTIONAL[name];
    return check && check(value);
  };
  if (!fields.every(known) || !Object.keys(REQUIRED).every((name) => fields.some(([n]) => n === name))) throw new Refused(400, "That is not a crash report.");
  return report;
}

async function take(request, env) {
  // The address is only counted for a minute, never written down.
  const from = request.headers.get("cf-connecting-ip") ?? "unknown";
  if (!(await env.SENDER_LIMIT.limit({ key: from })).success) throw new Refused(429, "Too many reports. Try again in a minute.");
  const text = await read(request);
  const report = parse(text);
  const hash = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  const id = [...new Uint8Array(hash)].map((b) => b.toString(16).padStart(2, "0")).join("");
  const today = day(Date.now());
  const { meta } = await env.DB.prepare(
    "INSERT OR IGNORE INTO reports (id, day, what, heron_version, place, text) SELECT ?1, ?2, ?3, ?4, ?5, ?6 WHERE (SELECT COUNT(*) FROM reports WHERE day = ?2) < ?7",
  ).bind(id, today, report.what, report.heron_version, report.place ?? null, text, MOST_A_DAY).run();
  if (meta.changes === 0 && !(await env.DB.prepare("SELECT 1 FROM reports WHERE id = ?1").bind(id).first())) {
    throw new Refused(503, "The inbox is full for today. Try again tomorrow.");
  }
  return reply(200, { received: true });
}

export default {
  async fetch(request, env) {
    try {
      if (new URL(request.url).pathname !== "/v1/report") return reply(404, { error: "Nothing here." });
      if (request.method !== "POST") return reply(405, { error: "Use POST." });
      return await take(request, env);
    } catch (error) {
      if (error instanceof Refused) return reply(error.status, { error: error.message });
      // The name only: the message could repeat a part of the report.
      console.error(`crash inbox error: ${error?.name}`);
      return reply(500, { error: "The inbox failed. Try again later." });
    }
  },

  async scheduled(event, env) {
    await env.DB.prepare("DELETE FROM reports WHERE day < ?1").bind(day(event.scheduledTime - KEEP_DAYS * 86_400_000)).run();
  },
};
