// The AI model settings: provider and model menus, the key, and the refresh button.
import { PROVIDERS, providerById, providerByAddress, providerOfKey, keyProblem, fetchModels } from "./runtime/providers.js";

const SETTINGS = "agent-sigil-settings", LISTS = "agent-sigil-models";
const $ = (id) => document.getElementById(id);
const load = (name) => { try { return JSON.parse(localStorage.getItem(name) || "{}") || {}; } catch { return {}; } };

export function createModelMenu() {
  const provider = $("provider"), model = $("model"), router = $("router"), typed = $("model-name"), key = $("key"), refresh = $("refresh-models");
  let picked = false; // A person, not the page, chose the provider.
  let lists = load(LISTS);
  const say = (text) => { $("settings-status").textContent = text; };
  const address = () => router.value.trim().replace(/\/+$/, "");
  const option = ([id, label]) => Object.assign(document.createElement("option"), { value: id, textContent: label });
  provider.replaceChildren(...PROVIDERS.map((p) => option([p.id, p.label])));

  function showModels(wanted) {
    const builtIn = providerById(provider.value).models;
    const fetched = Object.hasOwn(lists, address()) ? lists[address()] : null;
    const models = fetched || builtIn;
    model.replaceChildren(...models.map(option));
    if (!models.length) model.append(option(["", "Refresh the list, or type a name below"]));
    const has = (id) => models.some(([m]) => m === id);
    if (wanted && !has(wanted)) model.append(option([wanted, wanted]));
    model.value = wanted || builtIn.map(([m]) => m).find(has) || models[0]?.[0] || "";
  }
  function choose(id, wanted) {
    provider.value = id;
    if (id !== "other") router.value = providerById(id).baseUrl;
    else { if (providerByAddress(router.value).id !== "other") router.value = ""; $("advanced").open = true; }
    typed.value = "";
    showModels(wanted);
  }

  const saved = load(SETTINGS);
  if (saved.baseUrl) {
    router.value = saved.baseUrl;
    picked = true;
    choose(providerByAddress(saved.baseUrl).id, saved.model);
  } else choose("otari");
  if (saved.apiKey) key.value = saved.apiKey;

  provider.addEventListener("change", () => { picked = true; choose(provider.value); say((key.value.trim() && keyProblem(key.value, provider.value, picked)) || ""); });
  router.addEventListener("input", () => { picked = true; provider.value = providerByAddress(router.value).id; showModels(); });
  key.addEventListener("input", () => {
    const owner = providerOfKey(key.value);
    if (owner && owner !== provider.value && provider.value !== "other") { choose(owner); say(`Recognized a key for ${providerById(owner).label}.`); }
  });
  refresh.addEventListener("click", async () => {
    const from = address(), apiKey = key.value.trim(), chosen = providerById(provider.value);
    if (!from) return say("Type the provider's address first.");
    if (!chosen.publicList) {
      if (!apiKey && chosen.id !== "other") return say(`Paste your ${chosen.label} key first. ${chosen.label} only shows its models to a key.`);
      const problem = apiKey && keyProblem(apiKey, chosen.id, picked);
      if (problem) return say(problem);
    }
    refresh.disabled = true;
    say("Getting the model list…");
    try {
      const models = await fetchModels({ baseUrl: from, apiKey });
      lists = { ...lists, [from]: models };
      try { localStorage.setItem(LISTS, JSON.stringify(lists)); } catch { /* Kept until the page closes. */ }
      if (address() !== from) return; // Another provider was picked meanwhile.
      const before = model.value, gone = before && !models.some(([m]) => m === before);
      showModels(gone ? undefined : before);
      say(`${models.length} ${models.length === 1 ? "model" : "models"} listed.${gone ? ` ${before} isn't offered now, so ${model.value} is selected.` : ""}`);
    } catch (err) {
      if (address() === from) say(`The list wasn't updated. ${err.message}`);
    } finally { refresh.disabled = false; }
  });

  const current = () => ({ baseUrl: address(), model: typed.value.trim() || model.value, apiKey: key.value.trim() });
  const problem = () => {
    const s = current();
    if (!s.apiKey) return null;
    return keyProblem(s.apiKey, provider.value, picked) || (!s.baseUrl ? "Type the provider's address first." : !s.model ? "Pick a model first." : null);
  };
  return {
    current, problem,
    save() { localStorage.setItem(SETTINGS, JSON.stringify(current())); say(""); },
    clear() { localStorage.removeItem(SETTINGS); localStorage.removeItem(LISTS); lists = {}; key.value = ""; picked = false; choose("otari"); say("Key deleted from this browser."); },
  };
}
