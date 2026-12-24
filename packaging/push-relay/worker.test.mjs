// node --test packaging/push-relay/worker.test.mjs
import assert from "node:assert/strict";
import { beforeEach, test } from "node:test";
import relay from "./worker.js";

const TOKEN = "ab".repeat(32);
const BOX = Buffer.alloc(60, 7).toString("base64");
const pair = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"]);
const pkcs8 = Buffer.from(await crypto.subtle.exportKey("pkcs8", pair.privateKey)).toString("base64");

let env, sent, answer, limited;
beforeEach(() => {
  sent = [];
  limited = [];
  answer = () => new Response(null, { status: 200 });
  const limiter = (name) => ({ limit: async ({ key }) => (limited.push([name, key]), { success: true }) });
  env = {
    APNS_KEY: `-----BEGIN PRIVATE KEY-----\n${pkcs8.match(/.{1,64}/g).join("\n")}\n-----END PRIVATE KEY-----\n`,
    APNS_KEY_ID: "KEY1234567",
    APNS_TEAM_ID: "TEAM123456",
    APNS_TOPIC: "app.heron.phone",
    ADDRESS_KEY: Buffer.alloc(32, 1).toString("base64"),
    REGISTER_LIMIT: limiter("register"),
    PUSH_LIMIT: limiter("push"),
  };
  globalThis.fetch = async (url, init) => (sent.push({ url, ...init }), answer());
});

const call = async (path, body, init = {}) => {
  const response = await relay.fetch(new Request(`https://relay.test${path}`, { method: "POST", body: typeof body === "string" ? body : JSON.stringify(body), ...init }), env);
  return { status: response.status, ...(await response.json()) };
};
const address = async (extra = {}) => (await call("/v1/register", { token: TOKEN, ...extra })).address;

test("a registered phone gets the sealed message, and nothing readable goes to Apple", async () => {
  const to = await address();
  assert.ok(!to.includes(TOKEN) && !Buffer.from(to, "base64url").includes(TOKEN));
  assert.deepEqual(await call("/v1/push", { address: to, box: BOX, urgent: true, collapse: "job-1", expires: 1798200000 }), { status: 200, sent: true });
  const [push] = sent;
  assert.equal(push.url, `https://api.push.apple.com/3/device/${TOKEN}`);
  assert.equal(push.headers["apns-topic"], "app.heron.phone");
  assert.equal(push.headers["apns-push-type"], "alert");
  assert.equal(push.headers["apns-priority"], "10");
  assert.equal(push.headers["apns-collapse-id"], "job-1");
  assert.equal(push.headers["apns-expiration"], "1798200000");
  const payload = JSON.parse(push.body);
  assert.equal(payload.aps["mutable-content"], 1);
  assert.deepEqual(payload.heron, { v: 1, box: BOX });
});

test("Apple can check the signature", async () => {
  await call("/v1/push", { address: await address(), box: BOX });
  const [head, claims, signature] = sent[0].headers.authorization.replace("bearer ", "").split(".");
  assert.deepEqual(JSON.parse(Buffer.from(head, "base64url")), { alg: "ES256", kid: "KEY1234567" });
  const { iss, iat } = JSON.parse(Buffer.from(claims, "base64url"));
  assert.equal(iss, "TEAM123456");
  const age = Date.now() / 1000 - iat;
  assert.ok(age >= 0 && age < 3600, `issued ${age} seconds ago`);
  assert.ok(await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, pair.publicKey, Buffer.from(signature, "base64url"), new TextEncoder().encode(`${head}.${claims}`)));
});

test("a phone on a development build goes to Apple's sandbox, at normal priority", async () => {
  await call("/v1/push", { address: await address({ sandbox: true }), box: BOX });
  assert.equal(new URL(sent[0].url).host, "api.sandbox.push.apple.com");
  assert.equal(sent[0].headers["apns-priority"], "5");
});

test("a Live Activity and a call go to their own topics, with only the box inside", async () => {
  const live = await address({ kind: "activity" });
  const ok = await call("/v1/push", { address: live, box: BOX, event: "end", timestamp: 1798200000, stale: 1798200600 });
  assert.equal(ok.status, 200);
  assert.equal(sent[0].headers["apns-topic"], "app.heron.phone.push-type.liveactivity");
  assert.equal(sent[0].headers["apns-push-type"], "liveactivity");
  assert.deepEqual(JSON.parse(sent[0].body), { aps: { timestamp: 1798200000, event: "end", "content-state": { v: 1, box: BOX }, "stale-date": 1798200600 } });
  for (const bad of [{}, { timestamp: "now" }, { timestamp: 1, event: "start" }, { timestamp: 1, stale: -1 }]) assert.equal((await call("/v1/push", { address: live, box: BOX, ...bad })).status, 400, JSON.stringify(bad));

  assert.equal((await call("/v1/push", { address: await address({ kind: "call" }), box: BOX })).status, 200);
  assert.equal(sent[1].headers["apns-topic"], "app.heron.phone.voip");
  assert.equal(sent[1].headers["apns-push-type"], "voip");
  assert.equal(sent[1].headers["apns-priority"], "10");
  assert.deepEqual(JSON.parse(sent[1].body), { heron: { v: 1, box: BOX } });
  assert.equal((await call("/v1/register", { token: TOKEN, kind: "toString" })).status, 400);
});

test("the largest message fits Apple's 4,096 bytes", async () => {
  assert.equal((await call("/v1/push", { address: await address(), box: "A".repeat(2800) })).status, 200);
  assert.ok(Buffer.byteLength(sent[0].body) <= 4096);
  assert.equal((await call("/v1/push", { address: await address(), box: "A".repeat(2804) })).status, 400);
});

test("an address that was changed, made up or sealed with another key is refused", async () => {
  const to = await address();
  const changed = (to[20] === "A" ? "B" : "A");
  for (const bad of [to.slice(0, 20) + changed + to.slice(21), "nonsense", "", "%%%"]) assert.equal((await call("/v1/push", { address: bad, box: BOX })).status, 400, bad);
  env.ADDRESS_KEY = Buffer.alloc(32, 2).toString("base64");
  assert.equal((await call("/v1/push", { address: to, box: BOX })).status, 400);
  assert.equal(sent.length, 0);
});

test("a readable message, or any other bad field, is refused before Apple hears of it", async () => {
  const to = await address();
  for (const bad of [{ box: "Your bank called about the loan, please ring back" }, { box: "" }, { box: BOX, urgent: "yes" }, { box: BOX, collapse: "a b" }, { box: BOX, collapse: "x".repeat(65) }, { box: BOX, expires: -1 }, { box: BOX, expires: 1.5 }]) {
    assert.equal((await call("/v1/push", { address: to, ...bad })).status, 400, JSON.stringify(bad));
  }
  for (const token of ["../../evil", "abc", "", 5, null, "ab".repeat(201)]) assert.equal((await call("/v1/register", { token })).status, 400, String(token));
  assert.equal(sent.length, 0);
});

test("a phone that is gone says so, and our own faults do not", async () => {
  const to = await address();
  const says = async (status, reason) => {
    answer = () => new Response(JSON.stringify({ reason }), { status });
    return (await call("/v1/push", { address: to, box: BOX })).status;
  };
  assert.equal(await says(410, "Unregistered"), 410);
  assert.equal(await says(400, "BadDeviceToken"), 410);
  assert.equal(await says(429, "TooManyRequests"), 429);
  const logged = [];
  const error = console.error;
  console.error = (line) => logged.push(line);
  assert.equal(await says(403, "InvalidProviderToken"), 502);
  assert.equal(await says(429, "TooManyProviderTokenUpdates"), 502);
  answer = () => { throw new TypeError("no network"); };
  assert.equal((await call("/v1/push", { address: to, box: BOX })).status, 502);
  console.error = error;
  assert.ok(logged.length === 2 && !logged.join().includes(TOKEN));
});

test("limits count a phone, however often it registers", async () => {
  await call("/v1/push", { address: await address(), box: BOX });
  await call("/v1/push", { address: await address(), box: BOX });
  assert.deepEqual(limited.filter(([name]) => name === "push").map(([, key]) => key), [TOKEN, TOKEN]);
  env.PUSH_LIMIT = env.REGISTER_LIMIT = { limit: async () => ({ success: false }) };
  assert.equal((await call("/v1/register", { token: TOKEN })).status, 429);
  assert.equal(sent.length, 2);
});

test("other paths, methods and bodies", async () => {
  assert.equal((await call("/", {})).status, 404);
  assert.equal((await call("/v1/push", undefined, { method: "GET", body: undefined })).status, 405);
  assert.equal((await call("/healthz", undefined, { method: "GET", body: undefined })).status, 200);
  assert.equal((await call("/v1/push", "[]")).status, 400);
  assert.equal((await call("/v1/push", "{")).status, 400);
  assert.equal((await call("/v1/push", "x".repeat(9000))).status, 413);
});
