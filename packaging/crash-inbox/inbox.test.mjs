// npm ci --ignore-scripts && node --test inbox.test.mjs
import assert from "node:assert/strict";
import { after, before, beforeEach, test } from "node:test";
import { startInbox } from "./local.mjs";
import worker from "./worker.js";

const REPORT = {
  what: "panic", heron_version: "0.4.2", build: "release", os: "macos", os_version: "27.1", cpu: "aarch64", when: "2026-12-24 13:00 UTC",
  running_for: "less than an hour", thread: "main", place: "src/agent.rs:10:5", message: "index out of bounds", functions: ["heron::agent::run"],
};
let inbox;
before(async () => { inbox = await startInbox({ perMinute: 1000 }); });
after(() => inbox.stop());
beforeEach(() => inbox.db.prepare("DELETE FROM reports").run());

const send = async (body, init = {}) => {
  const answer = await inbox.fetch("/v1/report", { method: "POST", body: typeof body === "string" ? body : JSON.stringify(body), ...init });
  return { status: answer.status, ...(await answer.json()) };
};
const rows = async () => (await inbox.db.prepare("SELECT * FROM reports").all()).results;

test("a report is kept word for word, once, with nothing about who sent it", async () => {
  const text = `${JSON.stringify(REPORT, null, 2)}\n`;
  assert.deepEqual(await send(text, { headers: { "cf-connecting-ip": "203.0.113.7", "user-agent": "someone" } }), { status: 200, received: true });
  assert.equal((await send(text)).status, 200);
  const kept = await rows();
  assert.equal(kept.length, 1);
  assert.equal(kept[0].text, text);
  assert.deepEqual(Object.keys(kept[0]), ["id", "day", "what", "heron_version", "place", "text"]);
  assert.ok(!JSON.stringify(kept).includes("203.0.113.7") && !JSON.stringify(kept).includes("someone"));
  assert.match(kept[0].day, /^\d{4}-\d{2}-\d{2}$/);
});

test("anything that is not a crash report is refused and not kept", async () => {
  const { when, ...incomplete } = REPORT;
  const wrong = ["", "hello", "[]", "null", incomplete, { ...REPORT, note: "x" }, { ...REPORT, constructor: "x" }, { ...REPORT, what: "spam" }, { ...REPORT, when: "13:37" }, { ...REPORT, number: "9" },
    { ...REPORT, place: "x".repeat(301) }, { ...REPORT, functions: Array(41).fill("a") }, { ...REPORT, functions: [{}] }];
  for (const body of wrong) assert.equal((await send(body)).status, 400, JSON.stringify(body).slice(0, 80));
  assert.equal((await send("x".repeat(17 * 1024))).status, 413);
  assert.deepEqual(await rows(), []);
});

test("no address gives a report back", async () => {
  await send(REPORT);
  for (const [path, init, status] of [["/v1/report", {}, 405], ["/", {}, 404], ["/v1/reports", {}, 404], ["/v1/report/1", { method: "DELETE" }, 404]]) {
    const answer = await inbox.fetch(path, init);
    assert.equal(answer.status, status, path);
    assert.ok(!(await answer.text()).includes("src/agent.rs"));
  }
});

test("a day has room for 500 different reports", async () => {
  const today = new Date().toISOString().slice(0, 10);
  await inbox.db.prepare("WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 499) INSERT INTO reports SELECT 'r' || i, ?1, 'panic', '0', NULL, '{}' FROM n").bind(today).run();
  assert.equal((await send(REPORT)).status, 200);
  assert.equal((await send({ ...REPORT, place: "src/other.rs:1:1" })).status, 503);
  assert.equal((await send(REPORT)).status, 200, "one that is there already is not refused");
  assert.equal((await rows()).length, 500);
});

test("reports are deleted after 90 days", async () => {
  const now = Date.parse("2026-12-24T04:17:00Z");
  for (const [id, age] of [["old", 91], ["kept", 90], ["new", 0]]) {
    await inbox.db.prepare("INSERT INTO reports VALUES (?1, ?2, 'panic', '0', NULL, '{}')").bind(id, new Date(now - age * 86_400_000).toISOString().slice(0, 10)).run();
  }
  await worker.scheduled({ scheduledTime: now }, { DB: inbox.db });
  assert.deepEqual((await rows()).map((r) => r.id).sort(), ["kept", "new"]);
});

test("one connection cannot flood it", async () => {
  const slow = await startInbox({ perMinute: 2 });
  try {
    const from = (ip) => slow.fetch("/v1/report", { method: "POST", body: JSON.stringify(REPORT), headers: { "cf-connecting-ip": ip } }).then((a) => a.status);
    const answers = [await from("203.0.113.7"), await from("203.0.113.7"), await from("203.0.113.7")];
    assert.deepEqual(answers, [200, 200, 429]);
  } finally {
    await slow.stop();
  }
});
