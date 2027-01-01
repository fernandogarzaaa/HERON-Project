// npm ci --ignore-scripts && node --test connect.test.mjs
// Runs the relay in Cloudflare's own runtime on this computer (Miniflare), with sockets for a computer and its phones.
import assert from "node:assert/strict";
import { createHash, randomBytes } from "node:crypto";
import { after, before, test } from "node:test";
import { fileURLToPath } from "node:url";
import { startRelay } from "./local.mjs";

let relay, base;
before(async () => {
  relay = await startRelay({ connectsPerMinute: 10000 });
  base = relay.url.replace("http", "ws");
});
after(() => relay.stop());

const sha = (...parts) => parts.reduce((h, p) => h.update(p), createHash("sha256")).digest();
const newRoom = () => {
  const secret = randomBytes(32);
  return { secret, name: sha("heron-relay-room-v1", secret).toString("base64url") };
};

/** A socket that keeps what it hears. `status` is set when the relay refused it. */
async function dial(path, key) {
  const ws = new WebSocket(`${base}${path}`, { headers: { authorization: `Bearer ${key.toString("base64url")}` } });
  ws.binaryType = "arraybuffer";
  const heard = [];
  const waiting = [];
  const tell = (item) => (waiting.length ? waiting.shift()(item) : heard.push(item));
  ws.addEventListener("message", ({ data }) => tell(typeof data === "string" ? data : Buffer.from(data)));
  ws.addEventListener("close", ({ code }) => tell({ closed: code }));
  const open = await new Promise((done) => {
    ws.addEventListener("open", () => done(true));
    ws.addEventListener("error", () => done(false));
  });
  const next = () => (heard.length ? Promise.resolve(heard.shift()) : new Promise((done) => waiting.push(done)));
  return { open, next, send: (data) => ws.send(data), close: () => ws.close() };
}

/** Why the relay refuses: a client's WebSocket does not say. */
const status = async (path, key) => (await relay.fetch(path, { headers: { upgrade: "websocket", authorization: `Bearer ${key.toString("base64url")}` } })).status;

async function host(room, ...phones) {
  const mac = await dial(`/v1/host/${room.name}`, room.secret);
  assert.ok(mac.open);
  mac.allow = async (...keys) => {
    mac.send(JSON.stringify({ type: "phones", keys: keys.map((k) => sha(k).toString("hex")) }));
    mac.send("ping");
    assert.equal(await mac.next(), "pong");
  };
  await mac.allow(...phones);
  return mac;
}

async function join(room, mac, key) {
  const phone = await dial(`/v1/phone/${room.name}`, key);
  assert.ok(phone.open);
  const { type, id } = JSON.parse(await mac.next());
  assert.equal(type, "open");
  const side = await dial(`/v1/host/${room.name}/${id}`, room.secret);
  assert.ok(side.open);
  assert.equal(await phone.next(), '{"type":"ready"}');
  return { phone, side, id };
}

test("a phone and its computer are joined, both ways, and end together", async () => {
  const [room, key] = [newRoom(), randomBytes(32)];
  const mac = await host(room, key);
  const { phone, side } = await join(room, mac, key);
  const bytes = randomBytes(32 * 1024);
  phone.send(bytes);
  assert.deepEqual(await side.next(), bytes);
  side.send(bytes.subarray(0, 5));
  side.send('{"type":"got","bytes":32768}');
  assert.deepEqual(await phone.next(), bytes.subarray(0, 5));
  assert.equal(await phone.next(), '{"type":"got","bytes":32768}');
  phone.close();
  assert.deepEqual(await side.next(), { closed: 4002 });
  const again = await join(room, mac, key);
  again.side.close();
  assert.deepEqual(await again.phone.next(), { closed: 4002 });
});

test("two phones at once never hear each other", async () => {
  const [room, a, b] = [newRoom(), randomBytes(32), randomBytes(32)];
  const mac = await host(room, a, b);
  const [one, two] = [await join(room, mac, a), await join(room, mac, b)];
  one.phone.send("for one");
  two.phone.send("for two");
  assert.equal(await one.side.next(), "for one");
  assert.equal(await two.side.next(), "for two");
});

test("only the room's computer can open it, and only a phone it named can knock", async () => {
  const [room, key] = [newRoom(), randomBytes(32)];
  const other = newRoom();
  assert.equal(await status(`/v1/phone/${room.name}`, key), 404, "no computer yet");
  assert.equal(await status(`/v1/host/${room.name}`, other.secret), 401);
  assert.equal(await status(`/v1/host/${room.name}/${"0".repeat(32)}`, other.secret), 401);
  const silent = await dial(`/v1/host/${room.name}`, room.secret);
  assert.equal(await status(`/v1/phone/${room.name}`, key), 404, "a computer that has not said who may come in is still away");
  silent.close();
  const mac = await host(room, key);
  assert.equal(await status(`/v1/phone/${room.name}`, randomBytes(32)), 401);
  assert.equal(await status(`/v1/host/${room.name}/${"0".repeat(32)}`, room.secret), 404);
  assert.equal((await relay.fetch(`/v1/phone/${room.name}`, {})).status, 426);
  assert.equal((await relay.fetch(`/v1/phone/${room.name}`, { headers: { upgrade: "websocket" } })).status, 401);
  const { id } = await join(room, mac, key);
  assert.equal(await status(`/v1/host/${room.name}/${id}`, room.secret), 409, "one phone, one connection to the computer");
});

test("a removed phone is cut off at once and the others stay", async () => {
  const [room, a, b] = [newRoom(), randomBytes(32), randomBytes(32)];
  const mac = await host(room, a, b);
  const [one, two] = [await join(room, mac, a), await join(room, mac, b)];
  await mac.allow(b);
  assert.deepEqual(await one.phone.next(), { closed: 4001 });
  assert.deepEqual(await one.side.next(), { closed: 4001 });
  assert.equal(await status(`/v1/phone/${room.name}`, a), 401);
  two.phone.send("still here");
  assert.equal(await two.side.next(), "still here");
});

test("a computer that comes back takes its room, and open connections go on", async () => {
  const [room, key] = [newRoom(), randomBytes(32)];
  const old = await host(room, key);
  const { phone, side } = await join(room, old, key);
  const mac = await host(room, key);
  assert.deepEqual(await old.next(), { closed: 4000 });
  phone.send("x");
  assert.equal(await side.next(), "x");
  await join(room, mac, key);
});

test("the relay passes on nothing too large, too early, or from a phone with too many connections", async () => {
  const [room, key] = [newRoom(), randomBytes(32)];
  const mac = await host(room, key);
  const { phone, side } = await join(room, mac, key);
  phone.send(randomBytes(64 * 1024 + 1));
  assert.deepEqual(await phone.next(), { closed: 4003 });
  assert.deepEqual(await side.next(), { closed: 4002 });
  const early = await dial(`/v1/phone/${room.name}`, key);
  early.send("before ready");
  assert.deepEqual(await early.next(), { closed: 4003 });
  const phones = await Promise.all(Array.from({ length: 12 }, () => dial(`/v1/phone/${room.name}`, key)));
  assert.ok(phones.every((p) => p.open));
  assert.equal(await status(`/v1/phone/${room.name}`, key), 429);
});

test("a computer that used its share of the day is told, cut off and refused, and others are not", async () => {
  const small = await startRelay({ connectsPerMinute: 10000, bindings: { DAY_MESSAGES: 45 } });
  const usual = base;
  base = small.url.replace("http", "ws");
  try {
    const [room, key] = [newRoom(), randomBytes(32)];
    const mac = await host(room, key);
    const { phone, side } = await join(room, mac, key);
    for (let i = 0; i < 5; i++) {
      phone.send(`${i}`);
      assert.equal(await side.next(), `${i}`);
    }
    assert.equal(await mac.next(), '{"type":"full"}');
    assert.deepEqual([await phone.next(), await side.next()], [{ closed: 4005 }, { closed: 4005 }]);
    const ask = (path, secret) => small.fetch(path, { headers: { upgrade: "websocket", authorization: `Bearer ${secret.toString("base64url")}` } });
    const no = await ask(`/v1/phone/${room.name}`, key);
    assert.deepEqual([no.status, no.headers.get("x-heron-relay"), (await no.json()).error], [503, "full", "The relay is full for today."]);
    // Connecting again does not begin a new day.
    const again = await dial(`/v1/host/${room.name}`, room.secret);
    again.send(JSON.stringify({ type: "phones", keys: [sha(key).toString("hex")] }));
    assert.equal(await again.next(), '{"type":"full"}');
    assert.equal((await ask(`/v1/phone/${room.name}`, key)).status, 503);
    const [other, theirs] = [newRoom(), randomBytes(32)];
    await join(other, await host(other, theirs), theirs);
  } finally {
    base = usual;
    await small.stop();
  }
});

for (const [left, limit, joined] of [["exactly one connection", 40, 0], ["less than one connection", 60, 1]]) {
  test(`a phone that knocks with ${left} left of the day is refused, and the computer only hears that it is full`, async () => {
    const small = await startRelay({ connectsPerMinute: 10000, bindings: { DAY_MESSAGES: limit } });
    const usual = base;
    base = small.url.replace("http", "ws");
    try {
      const [room, key] = [newRoom(), randomBytes(32)];
      const mac = await host(room, key);
      const earlier = joined ? await join(room, mac, key) : null;
      const no = await small.fetch(`/v1/phone/${room.name}`, { headers: { upgrade: "websocket", authorization: `Bearer ${key.toString("base64url")}` } });
      assert.deepEqual([no.status, no.headers.get("x-heron-relay")], [503, "full"]);
      assert.equal(await mac.next(), '{"type":"full"}');
      mac.send("ping");
      assert.equal(await mac.next(), "pong");
      if (earlier) assert.deepEqual([await earlier.phone.next(), await earlier.side.next()], [{ closed: 4005 }, { closed: 4005 }]);
    } finally {
      base = usual;
      await small.stop();
    }
  });
}

test("a computer that says something else is shown out", async () => {
  for (const bad of ["{", '{"type":"phones","keys":["x"]}', JSON.stringify({ type: "phones", keys: Array(12).fill("0".repeat(64)) })]) {
    const room = newRoom();
    const mac = await dial(`/v1/host/${room.name}`, room.secret);
    mac.send(bad);
    assert.deepEqual(await mac.next(), { closed: 4003 });
  }
});

test("the settings that go to Cloudflare name what the code uses", async () => {
  const { readFile } = await import("node:fs/promises");
  const text = await readFile(fileURLToPath(new URL("wrangler.jsonc", import.meta.url)), "utf8");
  for (const name of ['"ROOMS"', '"Room"', '"CONNECT_LIMIT"', '"PUSH_LIMIT"', '"REGISTER_LIMIT"']) assert.ok(text.includes(name), name);
});
