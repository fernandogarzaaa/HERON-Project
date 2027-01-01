// The AI providers in the settings menus. Every one lets a browser call it directly, and
// every listed model can use tools. The refresh button replaces a list with the provider's own.
import { errorText, scrubKey, isAnthropic } from "./provider.js";

export const PROVIDERS = [
  { id: "otari", label: "Otari", baseUrl: "https://api.otari.ai/api/v1", models: [["alibaba/qwen3.8-flash", "Qwen 3.8 Flash"]] },
  { id: "otari-eu", label: "Otari (Europe)", baseUrl: "https://eu.api.otari.ai/api/v1", models: [["alibaba/qwen3.8-flash", "Qwen 3.8 Flash"]] },
  { id: "anthropic", label: "Anthropic (Claude)", baseUrl: "https://api.anthropic.com/v1", models: [["claude-haiku-5-5", "Claude Haiku 5.5"], ["claude-sonnet-5-6", "Claude Sonnet 5.6"], ["claude-opus-5-6", "Claude Opus 5.6"]] },
  { id: "openai", label: "OpenAI (GPT)", baseUrl: "https://api.openai.com/v1", models: [["gpt-6-luna", "GPT-6 Luna"], ["gpt-6-sol", "GPT-6 Sol"], ["gpt-5.4-mini", "GPT-5.4 Mini"]] },
  { id: "google", label: "Google (Gemini)", baseUrl: "https://generativelanguage.googleapis.com/v1beta/openai", models: [["gemini-3.8-flash", "Gemini 3.8 Flash"]] },
  { id: "openrouter", label: "OpenRouter", baseUrl: "https://openrouter.ai/api/v1", publicList: true, models: [["qwen/qwen3.8-flash", "Qwen 3.8 Flash"], ["anthropic/claude-haiku-5.5", "Claude Haiku 5.5"], ["openai/gpt-6-luna", "GPT-6 Luna"], ["google/gemini-4-hydrogen", "Gemini 4 Hydrogen"]] },
  { id: "other", label: "Other (type its address)", baseUrl: "", models: [] },
];
export const providerById = (id) => PROVIDERS.find((p) => p.id === id);
const tidy = (url) => String(url || "").trim().replace(/\/+$/, "");
export const providerByAddress = (url) => PROVIDERS.find((p) => p.baseUrl && p.baseUrl === tidy(url)) || providerById("other");

// Only the key's opening is read, on this page. A key is never tried out at a provider.
// A plain "sk-" is used by several companies, so it names none.
const OPENINGS = [[/^sk-ant-/, "anthropic"], [/^sk-or-/, "openrouter"], [/^otk_v\d+_eu_/, "otari-eu"], [/^otk_/, "otari"], [/^sk-(proj|svcacct|admin)-/, "openai"], [/^AIza/, "google"]];
export const providerOfKey = (key) => OPENINGS.find(([opening]) => opening.test(String(key || "").trim()))?.[1] || null;

// Why this key must not go to this provider yet, or null. `picked` means a person chose it.
export function keyProblem(key, providerId, picked) {
  const owner = providerOfKey(key);
  if (owner && owner !== providerId && providerId !== "other") return `This looks like a key for ${providerById(owner).label}, but ${providerById(providerId).label} is selected. Nothing was sent. Pick the matching provider, or paste another key.`;
  if (!owner && !picked) return "I can't tell which company this key is from. Nothing was sent. Pick the provider from the menu, then try again.";
  return null;
}

// OpenAI and Google list everything they have. Leave out what can't chat with tools at this
// address. OpenAI documents tools for GPT-6.1 and later only at a different one.
const NOT_CHAT = /audio|realtime|image|transcribe|tts|search|instruct|codex|cyber|-pro\b|-chat|astra|embedding|veo|imagen|lyria|live|aqa|robotics|computer-use|banana|moderation|whisper|guard/i;
function usable(providerId, m) {
  if (Array.isArray(m.supported_parameters)) return m.supported_parameters.includes("tools") && !/:batch$/.test(m.id);
  if (providerId === "openai") return /^gpt-[4-9]/.test(m.id) && !NOT_CHAT.test(m.id) && !/^gpt-6\.[1-9]/.test(m.id);
  if (providerId === "google") return /^gemini-/.test(m.id) && !NOT_CHAT.test(m.id);
  return !/embedding|moderation|whisper/i.test(m.id);
}

// Asks the chosen provider, and only that one, for its models: [[id, label]].
export async function fetchModels({ baseUrl, apiKey }) {
  const base = tidy(baseUrl), key = String(apiKey || "").trim(), provider = providerByAddress(base);
  const host = new URL(base).hostname;
  if (!/^https:/.test(base) && !["localhost", "127.0.0.1"].includes(host)) throw new Error("The provider's address must start with https.");
  const headers = provider.publicList ? {}
    : isAnthropic(base) ? { "x-api-key": key, "anthropic-version": "2023-06-01", "anthropic-dangerous-direct-browser-access": "true" }
    : key ? { Authorization: `Bearer ${key}` } : {};
  let res, raw;
  try {
    res = await fetch(`${base}/models${isAnthropic(base) ? "?limit=1000" : ""}`, { headers, credentials: "omit", signal: AbortSignal.timeout(20000) });
    raw = await res.text();
  } catch (err) { throw new Error(`${host} could not be reached: ${scrubKey(err.message || err, key)}`); }
  if (!res.ok) throw new Error(`${host} returned HTTP ${res.status}. It said: "${errorText(raw, key)}"`);
  let list;
  try { const data = JSON.parse(raw); list = data.data || data.models || data; } catch { /* Reported below. */ }
  if (!Array.isArray(list)) throw new Error(`${host} did not send a list of models.`);
  const models = list.filter((m) => typeof m?.id === "string").map((m) => ({ ...m, id: m.id.replace(/^models\//, "") }))
    .filter((m) => m.id.length <= 200 && usable(provider.id, m))
    .map((m) => [m.id, String(m.display_name || m.name || m.id).slice(0, 120)]);
  if (!models.length) throw new Error(`${host} listed no models that can chat here.`);
  return [...new Map(models)].sort((a, b) => a[1].localeCompare(b[1], "en", { numeric: true }));
}
