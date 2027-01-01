// Answers other agent sites over nsdeploy-actions-v1. A calling site loads this page in a
// hidden frame for reads, or in a window for anything that must ask the visitor first.
// Everything a caller sends is data: it is checked against the action's input rules, shown
// as plain text, and never run or followed.
import { ACTIONS } from "./bridge-actions.js";

const PROTOCOL = "nsdeploy-actions-v1";
const $ = (id) => document.getElementById(id);

// The input rules in use are small: an object with required, known, bounded strings.
export function checkInput(schema, args) {
  if (!args || typeof args !== "object" || Array.isArray(args)) throw new Error("Arguments must be an object.");
  for (const key of Object.keys(args)) if (!Object.hasOwn(schema.properties, key)) throw new Error(`Unexpected argument: ${key.slice(0, 40)}.`);
  const clean = {};
  for (const [key, rule] of Object.entries(schema.properties)) {
    const value = Object.hasOwn(args, key) ? args[key] : undefined;
    if (value === undefined && !schema.required?.includes(key)) continue;
    if (typeof value !== "string" || value.length < rule.minLength || value.length > rule.maxLength) throw new Error(`Invalid argument: ${key}.`);
    clean[key] = value;
  }
  return clean;
}

// Handles one message from a caller. `inOwnWindow` is true only in a top-level window.
export function createResponder({ caller, inOwnWindow, askVisitor }) {
  const seen = new Set();
  let busy = false;
  return async (data) => {
    const id = data?.id;
    if (!Number.isSafeInteger(id)) return null;
    try {
      if (data.type === "catalog") {
        return { id, ok: true, value: ACTIONS.map(({ name, description, inputSchema, effect }) => ({ name, description, inputSchema, effect, availability: "bridge", slyData: { reads: [], writes: [] } })) };
      }
      if (data.type !== "execute" || busy) throw new Error("Invalid request, or another one is still running.");
      const action = ACTIONS.find((a) => a.name === data.name);
      if (!action) throw new Error("Heron does not share that action.");
      if (action.effect !== "read" && !inOwnWindow) throw new Error("This action must run in Heron's own window, where the visitor is asked first.");
      const { requestId } = data;
      if (typeof requestId !== "string" || !requestId || requestId.length > 200 || seen.has(requestId)) throw new Error("Invalid or repeated request ID.");
      const args = checkInput(action.inputSchema, data.args);
      seen.add(requestId);
      busy = true;
      try {
        return { id, ok: true, value: await action.execute(args, { ask: (question) => askVisitor({ ...question, caller }) }) };
      } finally { busy = false; }
    } catch (err) {
      return { id, ok: false, error: String(err.message || err).slice(0, 300) };
    }
  };
}

function askInWindow({ caller, origin, purpose, target }) {
  return new Promise((resolve) => {
    $("title").textContent = `Let Agent Sigil contact ${new URL(origin).host}?`;
    $("text").replaceChildren(...[
      `${caller} asked Heron's public trust inspector to check ${target}`,
      `If you allow it, this window contacts ${origin} to ${purpose}. The result goes back to ${caller}.`,
      "Nothing has been sent yet. Your AI key and pinned reports are not shared with either site.",
    ].map((line) => Object.assign(document.createElement("p"), { textContent: line })));
    $("choice").hidden = false;
    const done = (answer) => {
      $("choice").hidden = true;
      $("text").textContent = answer ? "Checking…" : "Declined. You can close this window.";
      resolve(answer);
    };
    $("allow").onclick = () => done(true);
    $("decline").onclick = () => done(false);
  });
}

function serve() {
  const inOwnWindow = window.top === window && !!window.opener;
  const peer = window.opener || (window.parent !== window ? window.parent : null);
  if (!peer) return;
  let connected = false;
  const ready = () => peer.postMessage({ protocol: PROTOCOL, type: "ready" }, "*"); // Says only that the page is up.
  const interval = setInterval(ready, 250);
  window.addEventListener("message", (event) => {
    if (connected || event.source !== peer || event.origin === "null" || event.data?.protocol !== PROTOCOL || event.data.type !== "connect" || event.ports.length !== 1) return;
    connected = true;
    clearInterval(interval);
    const port = event.ports[0];
    const respond = createResponder({ caller: event.origin, inOwnWindow, askVisitor: askInWindow });
    port.onmessage = async ({ data }) => {
      const answer = await respond(data);
      if (answer) port.postMessage(answer);
    };
  });
  ready();
}
if (typeof window !== "undefined") serve();
