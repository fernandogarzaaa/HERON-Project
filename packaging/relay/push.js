// The notifications half of Heron's relay: it hands a sealed message to Apple.
//
// Apple accepts pushes for the iPhone app only from the holder of its push key, and that key cannot
// ship inside a Mac app. So the key lives here, and every Heron sends through this.
//
// It keeps no list of phones and no messages. When a phone registers, its push token comes
// back encrypted under ADDRESS_KEY, and the phone gives that "address" to its own Heron. The message
// is sealed by Heron and opened on the phone; neither this relay nor Apple can read it. What the relay
// does learn is that some Heron sent something to some phone, when, and how long it was.

import { Refused, fromBase64, reply, sender, toBase64Url, within } from "./common.js";

const MAX_BODY = 8 * 1024;
/** Leaves room in Apple's 4,096 bytes for the rest of the payload. */
const MAX_BOX = 2800;
/** What a push token is for. Apple gives the phone a separate one for each. */
const KINDS = {
  alert: { type: "alert", suffix: "" },
  activity: { type: "liveactivity", suffix: ".push-type.liveactivity" },
  call: { type: "voip", suffix: ".voip" },
};
/** Apple wants the signed token changed at most every 20 minutes and at least every 60. */
const TOKEN_SECS = 40 * 60;
/** An address ends after this long. The phone registers each time it is opened, so it has a newer one by then. */
const ADDRESS_SECS = 60 * 24 * 3600;
const AAD = new TextEncoder().encode("heron-push-address-v1");

async function readJson(request) {
  const reader = request.body?.getReader();
  if (!reader) throw new Refused(400, "Send a JSON object.");
  const parts = [];
  let size = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    size += value.length;
    if (size > MAX_BODY) {
      await reader.cancel();
      throw new Refused(413, "That is too large.");
    }
    parts.push(value);
  }
  let body;
  try {
    body = JSON.parse(await new Blob(parts).text());
  } catch {
    body = null;
  }
  if (body === null || typeof body !== "object" || Array.isArray(body)) throw new Refused(400, "Send a JSON object.");
  return body;
}

const now = () => Math.floor(Date.now() / 1000);

const addressKey = (env) => {
  const raw = fromBase64(env.ADDRESS_KEY);
  if (raw.length !== 32) throw new Error("ADDRESS_KEY is not 32 bytes");
  return crypto.subtle.importKey("raw", raw, "AES-GCM", false, ["encrypt", "decrypt"]);
};

async function sealAddress(env, phone) {
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const sealed = await crypto.subtle.encrypt({ name: "AES-GCM", iv, additionalData: AAD }, await addressKey(env), new TextEncoder().encode(JSON.stringify(phone)));
  const out = new Uint8Array(12 + sealed.byteLength);
  out.set(iv);
  out.set(new Uint8Array(sealed), 12);
  return toBase64Url(out);
}

async function openAddress(env, address) {
  const key = await addressKey(env);
  let phone;
  try {
    const bytes = fromBase64(address);
    const plain = await crypto.subtle.decrypt({ name: "AES-GCM", iv: bytes.subarray(0, 12), additionalData: AAD }, key, bytes.subarray(12));
    phone = JSON.parse(new TextDecoder().decode(plain));
  } catch {
    throw new Refused(400, "This is not an address from this relay. Register the phone again.");
  }
  if (!(now() - phone.at < ADDRESS_SECS)) throw new Refused(410, "This address is too old. Open Heron on the phone for a new one.");
  return phone;
}

let signed = null;

/** The token that proves to Apple who is sending: a JWT signed with the push key. */
async function providerToken(env) {
  const issued = Math.floor(Date.now() / 1000 / TOKEN_SECS) * TOKEN_SECS;
  if (signed?.issued === issued && signed.keyId === env.APNS_KEY_ID) return signed.token;
  const pem = env.APNS_KEY.replace(/-----[A-Z ]+-----/g, "").replace(/\s/g, "");
  const key = await crypto.subtle.importKey("pkcs8", fromBase64(pem), { name: "ECDSA", namedCurve: "P-256" }, false, ["sign"]);
  const part = (value) => toBase64Url(new TextEncoder().encode(JSON.stringify(value)));
  const text = `${part({ alg: "ES256", kid: env.APNS_KEY_ID })}.${part({ iss: env.APNS_TEAM_ID, iat: issued })}`;
  const signature = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, new TextEncoder().encode(text));
  signed = { issued, keyId: env.APNS_KEY_ID, token: `${text}.${toBase64Url(new Uint8Array(signature))}` };
  return signed.token;
}

export async function register(request, env) {
  await within(env.REGISTER_LIMIT, sender(request));
  const { token, kind = "alert", sandbox = false, phone } = await readJson(request);
  // Apple says not to assume a length, so this only bounds it.
  if (typeof token !== "string" || !/^(?:[0-9a-f]{2}){16,200}$/i.test(token)) throw new Refused(400, "token must be the phone's push token in hex.");
  if (typeof sandbox !== "boolean") throw new Refused(400, "sandbox must be true or false.");
  if (!Object.hasOwn(KINDS, kind)) throw new Refused(400, `kind must be one of ${Object.keys(KINDS).join(", ")}.`);
  const asked = { token: token.toLowerCase(), kind, sandbox };
  await within(env.APPLE_LIMIT, "register");
  if (kind === "alert") {
    // An empty notification that shows nothing: Apple takes it only for a real phone with this app.
    await toApple(env, asked, { "apns-push-type": "background", "apns-priority": "5", "apns-expiration": "0" }, { aps: { "content-available": 1 } });
  } else {
    // Apple has no harmless way to ask about these two, so a phone it knows vouches for them.
    if (typeof phone !== "string") throw new Refused(400, "phone must be this phone's address for alerts.");
    const known = await openAddress(env, phone);
    if (known.kind !== "alert" || known.sandbox !== sandbox) throw new Refused(400, "phone must be this phone's address for alerts.");
    await within(env.REGISTER_LIMIT, known.token);
  }
  return reply(200, { address: await sealAddress(env, { ...asked, at: now() }) });
}

const isTime = (value) => Number.isSafeInteger(value) && value >= 0;

/** What the phone receives. The words here are the only readable ones; the rest is in the box. */
function payload(kind, box, { event = "update", timestamp, stale, dismiss }) {
  const heron = { v: 1, box };
  if (kind === "call") return { heron };
  if (kind === "alert") return { aps: { alert: { title: "Heron", body: "Open Heron to see what's new." }, "mutable-content": 1, sound: "default" }, heron };
  if (event !== "update" && event !== "end") throw new Refused(400, "event must be update or end.");
  if (!isTime(timestamp)) throw new Refused(400, "timestamp must be a time in seconds.");
  if (stale !== undefined && !isTime(stale)) throw new Refused(400, "stale must be a time in seconds.");
  if (dismiss !== undefined && !(event === "end" && isTime(dismiss))) throw new Refused(400, "dismiss must be a time in seconds, and goes with event end.");
  return { aps: { timestamp, event, "content-state": heron, ...(stale !== undefined && { "stale-date": stale }), ...(dismiss !== undefined && { "dismissal-date": dismiss }) } };
}

export async function push(request, env) {
  const body = await readJson(request);
  const { address, box, urgent = false, collapse, expires } = body;
  if (typeof address !== "string") throw new Refused(400, "address is missing.");
  if (typeof box !== "string" || box.length > MAX_BOX || !/^[A-Za-z0-9+/]{38,}={0,2}$/.test(box)) throw new Refused(400, `box must be base64, at most ${MAX_BOX} characters.`);
  if (typeof urgent !== "boolean") throw new Refused(400, "urgent must be true or false.");
  if (collapse !== undefined && (typeof collapse !== "string" || !/^[A-Za-z0-9._-]{1,64}$/.test(collapse))) throw new Refused(400, "collapse must be 1 to 64 letters, digits, dots, dashes or underscores.");
  if (expires !== undefined && !isTime(expires)) throw new Refused(400, "expires must be a time in seconds.");
  await within(env.SENDER_LIMIT, sender(request));
  const phone = await openAddress(env, address);
  const message = payload(phone.kind, box, body);
  // By phone, not by address: registering again must not reset the count.
  await within(env.PUSH_LIMIT, phone.token);

  const headers = {
    "apns-push-type": KINDS[phone.kind].type,
    "apns-priority": urgent || phone.kind === "call" ? "10" : "5",
  };
  if (collapse !== undefined) headers["apns-collapse-id"] = collapse;
  if (expires !== undefined) headers["apns-expiration"] = String(expires);
  await toApple(env, phone, headers, message);
  return reply(200, { sent: true });
}

/** Hand one message to Apple. Returns when Apple took it, and says why not otherwise. */
async function toApple(env, phone, extra, message) {
  const headers = { authorization: `bearer ${await providerToken(env)}`, "apns-topic": env.APNS_TOPIC + KINDS[phone.kind].suffix, ...extra };
  const host = phone.sandbox ? "api.sandbox.push.apple.com" : "api.push.apple.com";
  let answer;
  try {
    answer = await fetch(`https://${host}/3/device/${phone.token}`, { method: "POST", headers, body: JSON.stringify(message) });
  } catch {
    throw new Refused(502, "Apple could not be reached. Try again.");
  }
  if (answer.ok) return;
  const { reason = "" } = await answer.json().catch(() => ({}));
  if (answer.status === 410 || reason === "BadDeviceToken" || reason === "DeviceTokenNotForTopic") throw new Refused(410, "This phone no longer takes notifications here. Forget the address.");
  if (answer.status === 429 && reason === "TooManyRequests") throw new Refused(429, "Too many notifications for this phone. Try again later.");
  // Ours to fix (a wrong key, topic or team). The reason names no phone.
  console.error(`apple refused a push: ${answer.status} ${reason}`);
  throw new Refused(502, "Apple did not take the notification. Try again later.");
}
