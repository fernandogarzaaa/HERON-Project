// Checks how the public agent page talks to AI providers, and that no error shows the key.
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { AgentRuntime } from "../../docs/runtime/runtime.js";
import { PROVIDERS, fetchModels, keyProblem, providerByAddress, providerOfKey } from "../../docs/runtime/providers.js";

const ANTHROPIC = "https://api.anthropic.com/v1";
const ROUTER = "https://router.example/v1";
const KEY = "sk-ant-api03-Qx7Rk2Lm9Zt4Vb8Nc1Hd6Wf3Js5Gy0Pa-uE_TqYoAA";
const SECRET = KEY.slice("sk-ant-api03-".length);

// Sends one message through the real runtime and returns what was sent and what came back.
async function send({ baseUrl = ANTHROPIC, model = "claude-haiku-5-5", reply, actions = true } = {}) {
  const sent = [];
  const original = globalThis.fetch;
  globalThis.fetch = async (url, init) => {
    sent.push({ url: String(url), headers: init.headers, body: JSON.parse(init.body) });
    return reply ? reply() : Response.json({ choices: [{ message: { role: "assistant", content: "hi" } }] });
  };
  const runtime = new AgentRuntime({
    manifest: { networks: [{ front_man: "front" }] }, network: { tools: [{ name: "front", instructions: "Help." }] },
    actions: actions ? [{ name: "look", description: "d", effect: "read", parameters: { type: "object", properties: {} }, run: async () => ({}) }] : [],
  });
  try { return { sent, answer: await runtime.run("question", { baseUrl, model, apiKey: KEY }) }; }
  catch (err) { return { sent, error: err.message }; }
  finally { globalThis.fetch = original; }
}
const HEADER = "anthropic-dangerous-direct-browser-access";

test("Anthropic gets the browser header and its key as given", async () => {
  const { sent, answer } = await send({ baseUrl: `${ANTHROPIC}/` });
  assert.equal(answer, "hi");
  assert.equal(sent[0].url, `${ANTHROPIC}/chat/completions`);
  assert.equal(sent[0].headers[HEADER], "true");
  assert.equal(sent[0].headers.Authorization, `Bearer ${KEY}`);
});

test("no other host gets the browser header, even one that looks like Anthropic", async () => {
  for (const baseUrl of [ROUTER, "https://api.anthropic.com.evil.example/v1", "https://evil.example/api.anthropic.com/v1"]) {
    const { sent } = await send({ baseUrl });
    assert.equal(HEADER in sent[0].headers, false, baseUrl);
  }
});

test("no temperature goes to Anthropic, or to a Claude model through a router", async () => {
  for (const [baseUrl, model] of [[ANTHROPIC, "claude-haiku-5-5"], [ROUTER, "anthropic/claude-haiku-5.5"], [ROUTER, "claude-opus-5-6"]]) {
    const { body } = (await send({ baseUrl, model })).sent[0];
    for (const field of ["temperature", "top_p", "top_k"]) assert.equal(field in body, false, `${model} ${field}`);
    assert.equal(body.model, model);
  }
  assert.equal((await send({ baseUrl: ROUTER, model: "alibaba/qwen3.8-flash" })).sent[0].body.temperature, 0.2);
});

test("an agent without tools sends no tool fields", async () => {
  const { body } = (await send({ actions: false })).sent[0];
  assert.deepEqual(Object.keys(body).sort(), ["messages", "model"]);
  assert.equal((await send()).sent[0].body.tool_choice, "auto");
});

test("the provider's own error text is shown", async () => {
  const said = "temperature: may only be set to 1 for claude-haiku-5-5. See https://docs.anthropic.com/en/api/errors";
  for (const reply of [{ error: { message: said } }, [{ error: { message: said } }], { message: said }, { error: said }]) {
    assert.equal((await send({ reply: () => Response.json(reply, { status: 400 }) })).error, `Model router returned HTTP 400. It said: "${said}"`);
  }
  assert.match((await send({ reply: () => new Response("upstream is down", { status: 502 }) })).error, /HTTP 502\. It said: "upstream is down"/);
  assert.match((await send({ reply: () => new Response("", { status: 500 }) })).error, /HTTP 500\. Check the router/);
  assert.match((await send({ reply: () => Response.json({ error: { message: "invalid x-api-key" } }, { status: 401 }) })).error, /"invalid x-api-key"/);
});

test("no form of the key shows in an error", async () => {
  const spaced = SECRET.match(/.{1,7}/g);
  const echoes = {
    whole: KEY, secret: SECRET, bearer: `Bearer ${KEY}`, start: KEY.slice(0, 20), end: `ending in ${KEY.slice(-4)}`, middle: SECRET.slice(9, 15),
    masked: `sk-ant-api03-****************${KEY.slice(-2)}`, dotted: `sk-...${KEY.slice(-3)}`, upper: KEY.toUpperCase(),
    encoded: encodeURIComponent(KEY), base64: btoa(KEY), base64url: btoa(`Bearer ${KEY}`).replaceAll("+", "-").replaceAll("/", "_"), hex: Buffer.from(KEY).toString("hex"),
    wrapped: spaced.join("\n"), invisible: [...KEY].join("\u200b"), header: `{"authorization":"Bearer ${KEY}"}`, url: `https://x.example/?key=${KEY}&a=1`,
  };
  const leaks = (text) => {
    const low = text.toLowerCase(), secret = SECRET.toLowerCase();
    for (let i = 0; i + 4 <= secret.length; i++) if (low.includes(secret.slice(i, i + 4))) return true;
    return [echoes.base64, echoes.base64url, echoes.hex].some((e) => text.includes(e.slice(0, 12))) || /\*{2,}|sk-\.\.\./.test(text);
  };
  for (const [form, echo] of Object.entries(echoes)) {
    const message = `Key ${echo} was refused`;
    const replies = {
      json: () => Response.json({ error: { message } }, { status: 401 }),
      text: () => new Response(message, { status: 401 }),
      ok: () => Response.json({ error: { message } }),
      notJson: () => new Response(message),
      thrown: () => { throw new TypeError(`${message} as a header value`); },
    };
    for (const [how, reply] of Object.entries(replies)) {
      const { error } = await send({ reply });
      assert.ok(error, `${form} ${how}`);
      assert.equal(leaks(error), false, `${form} ${how}: ${error}`);
    }
  }
  // A key cut in two by the length limit stays hidden too.
  for (const pad of [280, 290, 295, 19990]) {
    const { error } = await send({ reply: () => Response.json({ error: { message: `${"x ".repeat(pad / 2)}${KEY}` } }, { status: 401 }) });
    assert.equal(leaks(error), false, String(pad));
  }
});

// Runs one model list request and returns what was asked, and the list or the error.
async function list({ baseUrl, reply, apiKey = KEY }) {
  const asked = [];
  const original = globalThis.fetch;
  globalThis.fetch = async (url, init) => { asked.push({ url: String(url), headers: init.headers }); return reply(); };
  try { return { asked, models: await fetchModels({ baseUrl, apiKey }) }; }
  catch (err) { return { asked, error: err.message }; }
  finally { globalThis.fetch = original; }
}

test("a key names its company only when its opening is that company's alone", () => {
  const owners = { "sk-ant-api03-abc": "anthropic", "sk-or-v1-abc": "openrouter", "sk-proj-abc": "openai", otk_v1_abc: "otari", otk_v1_eu_abc: "otari-eu", AIzaSyAbc: "google", " sk-ant-api03-abc ": "anthropic", "sk-abc": null, hello: null, "": null };
  for (const [key, owner] of Object.entries(owners)) assert.equal(providerOfKey(key), owner, key);
});

test("a key is held back from the wrong company, and from a guess", () => {
  assert.match(keyProblem(KEY, "otari", true), /key for Anthropic.*Nothing was sent/);
  assert.match(keyProblem("sk-abc", "otari", false), /can't tell.*Nothing was sent/);
  assert.equal(keyProblem("sk-abc", "openai", true), null);
  assert.equal(keyProblem(KEY, "anthropic", false), null);
});

test("every menu entry has a secure address and a first model, and the site's default comes first", () => {
  for (const p of PROVIDERS.filter((p) => p.id !== "other")) {
    assert.match(p.baseUrl, /^https:\/\/\S+[^/]$/);
    assert.ok(p.models.length, p.id);
    assert.equal(providerByAddress(`${p.baseUrl}/`).id, p.id);
  }
  const read = (name) => JSON.parse(readFileSync(new URL(`../../docs/${name}`, import.meta.url), "utf8"));
  assert.equal(PROVIDERS[0].baseUrl, read("agent-manifest.json").llm_router.base_url);
  assert.equal(PROVIDERS[0].models[0][0], read("agent_sigil.network.json").llm_config.model_name);
  assert.equal(providerByAddress("https://api.openai.com.evil.example/v1").id, "other");
});

test("refreshing asks only the chosen company, in the way it expects", async () => {
  const reply = () => Response.json({ data: [{ id: "claude-new-9", display_name: "Claude New 9" }] });
  const anthropic = await list({ baseUrl: ANTHROPIC, reply });
  assert.deepEqual(anthropic.models, [["claude-new-9", "Claude New 9"]]);
  assert.deepEqual(anthropic.asked.map((a) => a.url), [`${ANTHROPIC}/models?limit=1000`]);
  assert.equal(anthropic.asked[0].headers["x-api-key"], KEY);
  assert.equal(anthropic.asked[0].headers[HEADER], "true");
  const other = await list({ baseUrl: ROUTER, reply });
  assert.deepEqual(other.asked, [{ url: `${ROUTER}/models`, headers: { Authorization: `Bearer ${KEY}` } }]);
  // OpenRouter's list is public, so the key stays here.
  assert.deepEqual((await list({ baseUrl: "https://openrouter.ai/api/v1", reply })).asked[0].headers, {});
  assert.equal((await list({ baseUrl: "http://router.example/v1", reply })).asked.length, 0);
});

test("the refreshed list keeps only models that can chat with tools here", async () => {
  const ids = async (baseUrl, data) => (await list({ baseUrl, reply: () => Response.json({ data }) })).models.map(([id]) => id);
  const named = (...names) => names.map((id) => ({ id }));
  assert.deepEqual(await ids("https://api.openai.com/v1", named("gpt-6-luna", "gpt-6.1-sol", "gpt-6.3-astra", "gpt-5.4-mini", "gpt-6-sol-pro", "gpt-realtime-2", "text-embedding-3-small", "whisper-1")), ["gpt-5.4-mini", "gpt-6-luna"]);
  assert.deepEqual(await ids("https://generativelanguage.googleapis.com/v1beta/openai", named("models/gemini-3.8-flash", "models/gemini-3-pro-image-preview", "models/gemini-embedding-001")), ["gemini-3.8-flash"]);
  assert.deepEqual(await ids("https://openrouter.ai/api/v1", [{ id: "a/tools", supported_parameters: ["tools"] }, { id: "a/plain", supported_parameters: [] }, { id: "a/tools:batch", supported_parameters: ["tools"] }]), ["a/tools"]);
});

test("a failed refresh says why, without the key", async () => {
  for (const reply of [() => Response.json({ error: { message: `bad key ${KEY}` } }, { status: 401 }), () => { throw new TypeError(`bad header ${KEY}`); }, () => new Response("<html>"), () => Response.json({ data: [] })]) {
    const { error } = await list({ baseUrl: ANTHROPIC, reply });
    assert.match(error, /^api\.anthropic\.com /);
    assert.equal(error.includes(SECRET.slice(0, 6)), false);
  }
});

test("GPT-6 gets tools with reasoning off, and no temperature", async () => {
  const { body } = (await send({ baseUrl: "https://api.openai.com/v1", model: "gpt-6-luna" })).sent[0];
  assert.equal(body.reasoning_effort, "none");
  assert.equal("temperature" in body, false);
  assert.equal("reasoning_effort" in (await send()).sent[0].body, false);
});
