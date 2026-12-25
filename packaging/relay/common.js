// What both halves of the relay use.

export class Refused extends Error {
  constructor(status, message, headers = {}) {
    super(message);
    [this.status, this.headers] = [status, headers];
  }
}

/** What a phone and a computer are told when nothing more is carried until the next day (UTC) begins. */
export const FULL = "The relay is full for today.";
export const IS_FULL = { "x-heron-relay": "full" };

export const reply = (status, body, headers = {}) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json", "cache-control": "no-store", ...headers } });

export const toBase64Url = (bytes) => btoa(String.fromCharCode(...bytes)).replaceAll("+", "-").replaceAll("/", "_").replaceAll("=", "");

export function fromBase64(text) {
  const plain = atob(text.replaceAll("-", "+").replaceAll("_", "/"));
  return Uint8Array.from(plain, (c) => c.charCodeAt(0));
}

/** On every 429 that is over in a minute. Cloudflare's own, at the end of the day's free share, has it not. */
export const A_MINUTE = { "retry-after": "60" };

/** Who asks, for counting. One IPv6 connection has a whole /64 of addresses, so those count as one. */
export function sender(request) {
  const ip = request.headers.get("cf-connecting-ip") ?? "unknown";
  if (!ip.includes(":")) return ip;
  const [head, tail = ""] = ip.toLowerCase().split("::");
  const [front, back] = [head, tail].map((part) => (part ? part.split(":") : []));
  const zeros = ip.includes("::") ? Array(Math.max(0, 8 - front.length - back.length)).fill("0") : [];
  return [...front, ...zeros, ...back].slice(0, 4).map((part) => part.replace(/^0+(?=.)/, "")).join(":");
}

export async function within(limiter, key) {
  if (!(await limiter.limit({ key })).success) throw new Refused(429, "Too many requests. Try again in a minute.", A_MINUTE);
}
