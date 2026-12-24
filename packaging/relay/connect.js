// The connecting half of Heron's relay: it carries a phone's connection to its owner's computer.
//
// The computer keeps one WebSocket open to its room. When a phone knocks, the computer opens a second
// WebSocket for that phone, and from then on the two are joined: what one sends, the other gets. What
// goes through is the phone app's own HTTPS, which ends at the computer and accepts one certificate
// only, so this relay cannot read it or answer in the computer's place.
//
// A room's name is the SHA-256 of a secret only its computer has, so nobody else can open it, and
// nothing about it has to be saved here. The computer says which phones may knock, by the SHA-256 of
// each one's key.

import { Refused, fromBase64, toBase64Url, within } from "./common.js";

/** The largest message passed on. Both sides send at most half of it. */
const MAX_MESSAGE = 64 * 1024;
/** What one joined connection may carry, so the relay is no use for moving files in bulk. */
const MAX_BYTES = 1024 ** 3;
/** An iPhone opens a few connections at a time. */
const MAX_PER_PHONE = 12;
/** Ten paired phones, and a code that waits to be scanned. */
const MAX_PHONES = 11;
const ROOM = new TextEncoder().encode("heron-relay-room-v1");
/** Why the relay closed a connection. */
const CLOSED = { replaced: [4000, "Another connection took this place."], removed: [4001, "This phone was removed."], gone: [4002, "The other side is gone."], wrong: [4003, "That message is not allowed."], full: [4004, "This connection has carried its share. Open a new one."] };

const sha256 = async (...parts) => new Uint8Array(await crypto.subtle.digest("SHA-256", await new Blob(parts).arrayBuffer()));
const hex = (bytes) => [...bytes].map((b) => b.toString(16).padStart(2, "0")).join("");

/** The 32 bytes in the authorization header. */
function secret(request) {
  const given = /^Bearer ([A-Za-z0-9_-]{43})$/.exec(request.headers.get("authorization") ?? "");
  if (!given) throw new Refused(401, "The key is missing.");
  return fromBase64(given[1]);
}

/** Checks who knocks, before a room is woken for it. */
export async function connect(request, env, { side, room, id = "" }) {
  if (request.headers.get("upgrade")?.toLowerCase() !== "websocket") throw new Refused(426, "Connect with a WebSocket.");
  await within(env.CONNECT_LIMIT, request.headers.get("cf-connecting-ip") ?? "unknown");
  if (side === "phone" && id) throw new Refused(404, "Nothing here.");
  const key = secret(request);
  if (side === "host" && toBase64Url(await sha256(ROOM, key)) !== room) throw new Refused(401, "This is not your room.");
  const headers = { upgrade: "websocket", side, id, key: side === "phone" ? hex(await sha256(key)) : "" };
  const answer = await env.ROOMS.get(env.ROOMS.idFromName(room)).fetch("https://room/", { headers });
  if (answer.status !== 101) throw new Refused(answer.status, await answer.text());
  return answer;
}

/** One computer and the phones that are talking to it. Its state lives with its sockets, so it can sleep. */
export class Room {
  constructor(ctx) {
    this.ctx = ctx;
    // Answered without waking the room.
    ctx.setWebSocketAutoResponse(new WebSocketRequestResponsePair("ping", "pong"));
  }

  open(tag) {
    return this.ctx.getWebSockets(tag).filter((ws) => ws.readyState === WebSocket.OPEN);
  }

  async fetch(request) {
    const [side, id, key] = ["side", "id", "key"].map((name) => request.headers.get(name) ?? "");
    if (side === "phone") return this.knock(key);
    if (id) return this.answer(id);
    const before = this.open("host");
    const joined = this.accept(["host"], { side: "host", phones: null });
    for (const ws of before) ws.close(...CLOSED.replaced);
    return joined;
  }

  accept(tags, state) {
    const { 0: client, 1: server } = new WebSocketPair();
    this.ctx.acceptWebSocket(server, tags);
    server.serializeAttachment(state);
    return new Response(null, { status: 101, webSocket: client });
  }

  knock(key) {
    const [host] = this.open("host");
    const phones = host?.deserializeAttachment().phones;
    // Until the computer has said who may come in, it counts as away: "removed" would be wrong.
    if (!phones) return new Response("This computer is not connected.", { status: 404 });
    if (!phones.includes(key)) return new Response("This phone is not paired with this computer.", { status: 401 });
    if (this.open(`key:${key}`).length >= MAX_PER_PHONE) return new Response("Too many connections from this phone.", { status: 429 });
    const id = hex(crypto.getRandomValues(new Uint8Array(16)));
    const joined = this.accept([`phone:${id}`, `key:${key}`], { side: "phone", id, key, bytes: 0 });
    host.send(JSON.stringify({ type: "open", id }));
    return joined;
  }

  answer(id) {
    const [phone] = this.open(`phone:${id}`);
    if (!phone) return new Response("That phone is gone.", { status: 404 });
    if (this.open(`mac:${id}`).length) return new Response("That phone is already connected.", { status: 409 });
    const joined = this.accept([`mac:${id}`], { side: "mac", id, bytes: 0 });
    phone.send(JSON.stringify({ type: "ready" }));
    return joined;
  }

  other({ side, id }) {
    return this.open(side === "phone" ? `mac:${id}` : `phone:${id}`)[0];
  }

  webSocketMessage(ws, message) {
    const state = ws.deserializeAttachment();
    const size = typeof message === "string" ? message.length : message.byteLength;
    if (size > MAX_MESSAGE) return this.end(ws, CLOSED.wrong);
    if (state.side === "host") return this.setPhones(ws, message);
    const other = this.other(state);
    // A phone waits for "ready", so nothing is held here for a computer that has not come yet.
    if (!other) return this.end(ws, state.side === "phone" ? CLOSED.wrong : CLOSED.gone);
    state.bytes += size;
    if (state.bytes > MAX_BYTES) return this.end(ws, CLOSED.full);
    ws.serializeAttachment(state);
    other.send(message);
  }

  /** `{"type": "phones", "keys": [...]}`: who may knock from now on. A phone that is not named is cut off. */
  setPhones(host, message) {
    let keys;
    try {
      const said = JSON.parse(message);
      keys = said.type === "phones" ? said.keys : null;
    } catch {
      keys = null;
    }
    if (!Array.isArray(keys) || keys.length > MAX_PHONES || !keys.every((k) => typeof k === "string" && /^[0-9a-f]{64}$/.test(k))) return host.close(...CLOSED.wrong);
    host.serializeAttachment({ side: "host", phones: keys });
    for (const ws of this.open()) {
      const { side, key } = ws.deserializeAttachment();
      if (side === "phone" && !keys.includes(key)) this.end(ws, CLOSED.removed);
    }
  }

  /** Close a connection and the one it is joined to. */
  end(ws, why) {
    const other = this.other(ws.deserializeAttachment());
    ws.close(...why);
    other?.close(...(why === CLOSED.removed ? why : CLOSED.gone));
  }

  webSocketClose(ws) {
    const state = ws.deserializeAttachment();
    if (state.side !== "host") this.other(state)?.close(...CLOSED.gone);
  }

  webSocketError(ws) {
    this.webSocketClose(ws);
  }
}
