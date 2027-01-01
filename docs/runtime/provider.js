// How the page talks to the AI provider the visitor picked, and what it shows when that
// provider says no. The visitor's key never appears in an error, whole or in part.
const HIDDEN = "[hidden]";
const MAX_SHOWN = 300;
const PIECE = 4; // Providers often echo a key's last four characters.

export function isAnthropic(base, model = "") {
  try { if (new URL(base).hostname === "api.anthropic.com") return true; } catch { /* Not an address: judge by the model. */ }
  return /(^|[/.~])(anthropic|claude)\b/i.test(model);
}

export function requestHeaders(base, apiKey) {
  const headers = { "Content-Type": "application/json", Authorization: `Bearer ${apiKey}` };
  // Without this header Anthropic's reply can't be read by a browser.
  if (new URL(base).hostname === "api.anthropic.com") headers["anthropic-dangerous-direct-browser-access"] = "true";
  return headers;
}

export function requestBody(base, { model, messages, tools }) {
  const body = { model, messages };
  // Providers refuse an empty tool list, or a tool choice with no tools.
  if (tools.length) Object.assign(body, { tools, tool_choice: "auto" });
  const openAi = new URL(base).hostname === "api.openai.com";
  // At this address GPT-6 uses tools only with its reasoning turned off.
  if (openAi && tools.length && /^gpt-6/.test(model)) body.reasoning_effort = "none";
  // Newer Claude models answer 400 to a temperature below 1, and OpenAI's newer ones limit it.
  if (!openAi && !isAnthropic(base, model)) body.temperature = 0.2;
  return body;
}

// Hides the key and anything that could be part of it. Hiding a harmless word is fine.
export function scrubKey(text, apiKey) {
  const key = String(apiKey || "").trim();
  // The opening of a key names the provider and is the same for everyone.
  const secret = key.replace(/^(sk-ant-[a-z]+\d*-|sk-or-v\d+-|sk-(proj|svcacct|admin)-|sk-|otk_v\d+_(eu_)?|otk_|AIza)/, "").toLowerCase();
  const pieces = new Set();
  for (let i = 0; i + PIECE <= secret.length; i++) pieces.add(secret.slice(i, i + PIECE));
  const holdsPiece = (word) => {
    const low = word.toLowerCase();
    for (let i = 0; i + PIECE <= low.length; i++) if (pieces.has(low.slice(i, i + PIECE))) return true;
    return false;
  };
  let clean = String(text).replace(/\p{Cf}/gu, "").replace(/\s+/g, " ");
  if (key) clean = clean.split(key).join(HIDDEN);
  return clean
    .replace(/\bBearer\s+\S+/gi, `Bearer ${HIDDEN}`)
    .replace(/[^\s"'`<>()[\]{},;]+/g, (word) => {
      const masked = /\*{2,}|[•●]|[\w-](\.{2,}|…)\w/.test(word); // sk-...AbCd
      const keyShaped = /(sk|pk|otk|gsk|xai)[-_][-\w]{8,}|AIza[-\w]{8,}/i.test(word);
      const opaque = /(?=[\w+/=%-]*\d)(?=[\w+/=%-]*[a-z])[\w+/=%-]{40,}/i.test(word); // Encoded copies.
      return masked || keyShaped || opaque || holdsPiece(word) ? HIDDEN : word;
    });
}

// The provider's own words, from the usual error shapes or the raw text.
export function errorText(raw, apiKey) {
  let said = raw;
  try {
    const data = JSON.parse(raw);
    const first = Array.isArray(data) ? data[0] : data;
    said = first?.error?.message ?? first?.message ?? first?.detail ?? (typeof first?.error === "string" ? first.error : raw);
    if (typeof said !== "string") said = JSON.stringify(said);
  } catch { /* Not JSON: show the text. */ }
  const clean = scrubKey(said.slice(0, 20000), apiKey).trim();
  return clean.length > MAX_SHOWN ? `${clean.slice(0, MAX_SHOWN)}…` : clean;
}

export async function callProvider({ baseUrl, apiKey, model }, messages, tools) {
  let res, raw;
  try {
    res = await fetch(`${baseUrl}/chat/completions`, {
      method: "POST",
      headers: requestHeaders(baseUrl, apiKey),
      body: JSON.stringify(requestBody(baseUrl, { model, messages, tools })),
    });
    raw = await res.text();
  } catch (err) {
    // Some browsers quote the header, and so the key, when a key can't be sent.
    throw new Error(`The AI provider could not be reached: ${scrubKey(err.message || err, apiKey)}`);
  }
  if (!res.ok) {
    const said = errorText(raw, apiKey);
    throw new Error(`Model router returned HTTP ${res.status}. ${said ? `It said: "${said}"` : "Check the router, model, and key."}`);
  }
  let data;
  try { data = JSON.parse(raw); } catch { throw new Error("Model router returned a reply that is not JSON."); }
  const message = data.choices?.[0]?.message;
  if (message) return message;
  const said = data.error ? errorText(raw, apiKey) : "";
  throw new Error(`Model router returned no message.${said ? ` It said: "${said}"` : ""}`);
}
