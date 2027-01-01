import { createSiteActions, inspectUrl, inspectPasted } from "./site-actions.js";
import { comparePinned, exportPinnedBundle, parsePinnedBundle, mergePinned } from "./inspector.js";
import { AgentRuntime } from "./runtime/runtime.js";

const $ = (id) => document.getElementById(id);
const state = {
  lastReport: null, lastTarget: null, lastFingerprint: null, lastNetwork: null,
  pinned: JSON.parse(localStorage.getItem("agent-sigil-pinned") || "[]"),
};

function confirmDialog(title, body) {
  return new Promise((resolve) => {
    $("confirm-title").textContent = title;
    $("confirm-body").textContent = body;
    const dialog = $("confirm-dialog");
    let settled = false;
    const done = (v) => { if (settled) return; settled = true; if (dialog.open) dialog.close(); resolve(v); };
    $("confirm-yes").onclick = () => done(true);
    $("confirm-no").onclick = () => done(false);
    dialog.oncancel = () => done(false);
    // A previous card's close event can arrive late, after this card has opened. That isn't a no.
    dialog.onclose = () => { if (!dialog.open) done(false); };
    dialog.showModal();
  });
}

const hooks = {
  consent: (origin, purpose) => confirmDialog("Contact another agent site?", `Agent Sigil wants to contact ${origin} to ${purpose}. Your LLM key is never sent there.`),
  onReport: (report) => renderReport(report),
  onPinned: () => renderPinned(),
};
const actions = createSiteActions(state, hooks);
const actionByName = Object.fromEntries(actions.map((a) => [a.name, a]));

function esc(s) { return String(s).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c])); }

function renderReport({ result, fingerprint, agentDigests }) {
  const drift = comparePinned(state.pinned, state.lastTarget, fingerprint, agentDigests);
  const diff = drift?.agentDiff;
  const diffHtml = diff && (diff.added.length || diff.removed.length || diff.changed.length)
    ? `<br>Agents changed since pinned: ${esc([...diff.changed.map((n) => `${n} (changed)`), ...diff.added.map((n) => `${n} (added)`), ...diff.removed.map((n) => `${n} (removed)`)].join(", "))}`
    : "";
  const driftHtml = !drift ? "" : drift.changed
    ? `<div class="finding fail"><strong>CHANGED SINCE PINNED</strong> This network definition no longer matches the fingerprint you pinned (${drift.pinnedScore}/100 on ${esc(drift.pinnedAt)}). Review the findings before trusting it again.${diffHtml}<br><code>pinned ${esc(drift.pinnedFingerprint)}</code><br><code>current ${esc(drift.currentFingerprint)}</code></div>`
    : `<div class="finding pass"><strong>UNCHANGED</strong> Matches the fingerprint you pinned on ${esc(drift.pinnedAt)}.</div>`;
  $("report").innerHTML = `
    ${driftHtml}
    <p><span class="score">${result.score}/100</span> <strong>${esc(result.grade)}</strong>
    (${result.counts.pass} pass, ${result.counts.warn} warn, ${result.counts.fail} fail, ${result.agentCount} agents)</p>
    <p>SHA-256 fingerprint: <code>${esc(fingerprint)}</code></p>
    ${result.findings.map((f) => `<div class="finding ${f.severity}"><strong>${esc(f.severity.toUpperCase())}</strong> ${esc(f.title)}<br><code>${esc(f.code)}</code> ${esc(f.evidence)}</div>`).join("")}`;
  $("pin").disabled = false;
  $("export").disabled = false;
}
function renderPinned() {
  $("pinned").innerHTML = state.pinned.length
    ? state.pinned.map((p) => `<li><strong>${esc(p.target)}</strong> ${p.score}/100 ${esc(p.grade)}<br><code>${esc(p.fingerprint)}</code> pinned ${esc(p.pinnedAt)}</li>`).join("")
    : "<li>Nothing pinned yet.</li>";
}
renderPinned();

async function runInspect(url) {
  $("report").textContent = `Inspecting ${url} ...`;
  try {
    const report = await inspectUrl(url, hooks);
    state.lastReport = report.result; state.lastTarget = url; state.lastFingerprint = report.fingerprint; state.lastNetwork = report.network;
    renderReport(report);
    return report;
  } catch (err) {
    $("report").textContent = `Inspection failed: ${err.message} If the site blocks cross-origin reads, paste its JSON below.`;
    throw err;
  }
}

$("inspect-form").addEventListener("submit", (e) => { e.preventDefault(); runInspect($("target").value).catch(() => {}); });
$("inspect-self").addEventListener("click", () => runInspect(new URL("agent_sigil", location.href).href).catch(() => {}));
$("inspect-demo-good").addEventListener("click", () => runInspect(new URL("demo/harbor-transit/harbor_transit", location.href).href).catch(() => {}));
$("inspect-demo-bad").addEventListener("click", () => runInspect(new URL("demo/shady-deals/shady_deals", location.href).href).catch(() => {}));
$("inspect-paste").addEventListener("click", async () => {
  try {
    const report = await inspectPasted($("paste-manifest").value, $("paste-network").value);
    state.lastReport = report.result; state.lastTarget = "pasted-json"; state.lastFingerprint = report.fingerprint; state.lastNetwork = report.network;
    renderReport(report);
  } catch (err) { $("report").textContent = `Pasted JSON could not be inspected: ${err.message}`; }
});
$("pin").addEventListener("click", async () => {
  const ok = await confirmDialog("Pin this trust report?", `Pin ${state.lastTarget} at ${state.lastReport.score}/100 with fingerprint ${state.lastFingerprint} into this browser's trust registry? Future inspections compare against this record.`);
  if (ok) await actionByName.pin_trust_report.run({});
});
$("export").addEventListener("click", () => {
  const blob = new Blob([JSON.stringify({ target: state.lastTarget, fingerprint: state.lastFingerprint, ...state.lastReport }, null, 2)], { type: "application/json" });
  const a = Object.assign(document.createElement("a"), { href: URL.createObjectURL(blob), download: "agent-sigil-report.json" });
  a.click(); URL.revokeObjectURL(a.href);
});

$("export-registry").addEventListener("click", () => {
  const blob = new Blob([JSON.stringify(exportPinnedBundle(state.pinned), null, 2)], { type: "application/json" });
  const a = Object.assign(document.createElement("a"), { href: URL.createObjectURL(blob), download: "agent-sigil-trust-registry.json" });
  a.click(); URL.revokeObjectURL(a.href);
});
$("import-registry").addEventListener("change", async (e) => {
  const file = e.target.files?.[0];
  e.target.value = "";
  if (!file) return;
  try {
    const imported = parsePinnedBundle(await file.text());
    const targets = imported.map((p) => `${p.target} (${p.score}/100)`).join(", ") || "none";
    const ok = await confirmDialog("Import this trust registry?", `Import ${imported.length} pinned report(s): ${targets}. A newer imported pin replaces an older one for the same target. Nothing in the bundle runs or contacts any site.`);
    if (!ok) return;
    const result = mergePinned(state.pinned, imported);
    state.pinned = result.pinned;
    localStorage.setItem("agent-sigil-pinned", JSON.stringify(state.pinned));
    renderPinned();
    $("report").textContent = `Trust registry imported: ${result.added} added, ${result.updated} updated, ${result.kept} kept as already pinned.`;
  } catch (err) {
    $("report").textContent = `Trust registry import failed: ${err.message}`;
  }
});

// Settings: key stays in this browser, sent only to the chosen router.
const saved = JSON.parse(localStorage.getItem("agent-sigil-settings") || "{}");
if (saved.baseUrl) $("router").value = saved.baseUrl;
if (saved.model) $("model").value = saved.model;
if (saved.apiKey) $("key").value = saved.apiKey;
$("save-settings").addEventListener("click", () => {
  localStorage.setItem("agent-sigil-settings", JSON.stringify({ baseUrl: $("router").value, model: $("model").value, apiKey: $("key").value }));
  addMsg("agent", "Settings saved in this browser. Ask me to inspect a site, explain findings, or pin a report.");
});
$("clear-settings").addEventListener("click", () => { localStorage.removeItem("agent-sigil-settings"); $("key").value = ""; });

function addMsg(who, text) {
  const div = document.createElement("div");
  div.className = `msg ${who}`; div.textContent = text;
  $("chat").append(div);
}

let runtime = null;
async function getRuntime() {
  if (runtime) return runtime;
  const [manifest, network] = await Promise.all([
    fetch("./agent-manifest.json").then((r) => r.json()),
    fetch("./agent_sigil.network.json").then((r) => r.json()),
  ]);
  runtime = new AgentRuntime({
    manifest, network, actions,
    confirm: ({ title, body }) => confirmDialog(title, body),
    onEvent: (e) => { $("trace").textContent = e.type === "agent" ? `Agent: ${e.name}` : `Tool: ${e.name}`; },
  });
  return runtime;
}

// No-key path: same grounded actions, deterministic routing, clearly labelled.
async function noKeyAnswer(text) {
  const url = text.match(/https?:\/\/\S+/)?.[0];
  if (/\bask\b.*\b(agent customs|factgate)\b/i.test(text)) {
    return "No partner was contacted. A partner's agents answer on your AI model, so add a key in AI model settings first. Without a key I can still inspect a partner's published files: paste its address above.";
  }
  if (/pin/i.test(text) && state.lastReport) {
    const ok = await confirmDialog("Pin this trust report?", `Pin ${state.lastTarget} at ${state.lastReport.score}/100 into this browser's trust registry?`);
    if (!ok) return "Pinning cancelled. Nothing was recorded.";
    const r = await actionByName.pin_trust_report.run({});
    return `Pinned ${r.target} at ${r.score}/100. Fingerprint ${r.fingerprint}.`;
  }
  if (/pinned|registry/i.test(text)) {
    const r = await actionByName.list_pinned_reports.run({});
    return r.pinned.length ? r.pinned.map((p) => `${p.target}: ${p.score}/100, fingerprint ${p.fingerprint}`).join("\n") : "No reports pinned yet. Inspect a site first, then pin it.";
  }
  const target = url || new URL("agent_sigil", location.href).href;
  const report = await runInspect(target);
  const fails = report.result.findings.filter((f) => f.severity === "fail");
  const warns = report.result.findings.filter((f) => f.severity === "warn");
  return [
    `No-key mode (add a key in AI model settings for the full agent network).`,
    `Inspected ${target}: ${report.result.score}/100, ${report.result.grade}.`,
    fails.length ? `Failures: ${fails.map((f) => f.title).join("; ")}.` : "No failures.",
    warns.length ? `Warnings: ${warns.map((f) => f.title).join("; ")}.` : "No warnings.",
    `Fingerprint ${report.fingerprint}. Say "pin it" to record this report after confirmation.`,
  ].join("\n");
}

// Shareable deep links: ?inspect=self | demo-clean | demo-untrusted
// Same-origin targets only, so no consent dialog is bypassed.
const deepLink = new URLSearchParams(location.search).get("inspect");
const deepTargets = {
  self: "agent_sigil",
  "demo-clean": "demo/harbor-transit/harbor_transit",
  "demo-untrusted": "demo/shady-deals/shady_deals",
};
if (deepTargets[deepLink]) {
  runInspect(new URL(deepTargets[deepLink], location.href).href).catch(() => {});
}

$("chat-form").addEventListener("submit", async (e) => {
  e.preventDefault();
  const text = $("chat-input").value.trim();
  if (!text) return;
  $("chat-input").value = "";
  addMsg("user", text);
  try {
    const settings = { baseUrl: $("router").value, model: $("model").value, apiKey: $("key").value };
    if (!settings.apiKey) { addMsg("agent", await noKeyAnswer(text)); return; }
    const rt = await getRuntime();
    addMsg("agent", await rt.run(text, settings));
  } catch (err) {
    addMsg("agent", `That did not complete: ${err.message}`);
  }
});
