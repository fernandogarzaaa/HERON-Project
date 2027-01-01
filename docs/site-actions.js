import { inspectManifest, resolveSiteBase, fingerprint, agentDigests, comparePinned } from "./inspector.js";

// Site actions: the grounded capabilities agents may call. Each declares its
// effect. Writes are confirmed by the runtime, never by the model.
export function createSiteActions(state, hooks) {
  return [
    {
      name: "get_inspector_state", effect: "read",
      description: "Read the current Agent Sigil page state: last inspected site, score, grade, finding counts, fingerprint, and pinned report count.",
      parameters: { type: "object", properties: {}, additionalProperties: false },
      async run() {
        const r = state.lastReport;
        return r
          ? { inspected: state.lastTarget, score: r.score, grade: r.grade, counts: r.counts, fingerprint: state.lastFingerprint, agents: r.agentCount, pinnedReports: state.pinned.length }
          : { inspected: null, pinnedReports: state.pinned.length, note: "No site inspected yet in this tab." };
      },
    },
    {
      name: "inspect_agent_site", effect: "read",
      description: "Fetch a published agent site's agent-manifest.json and network definition (after visitor consent for that origin) and return deterministic trust findings with evidence.",
      parameters: { type: "object", properties: { url: { type: "string", description: "Agent site URL or peer-network URL, for example https://peer.example/agents/transit" } }, required: ["url"], additionalProperties: false },
      async run({ url }) {
        const report = await inspectUrl(url, hooks);
        state.lastReport = report.result;
        state.lastTarget = url;
        state.lastFingerprint = report.fingerprint;
        state.lastNetwork = report.network;
        hooks.onReport?.(report);
        return {
          target: url, score: report.result.score, grade: report.result.grade,
          counts: report.result.counts, fingerprint: report.fingerprint,
          pinnedDrift: comparePinned(state.pinned, url, report.fingerprint, report.agentDigests),
          findings: report.result.findings,
        };
      },
    },
    {
      name: "pin_trust_report", effect: "irreversible",
      description: "Pin the current inspection report into this browser's local trust registry. The runtime asks the visitor to confirm before this runs. Pinning is the record other checks compare fingerprints against.",
      parameters: { type: "object", properties: {}, additionalProperties: false },
      async run() {
        if (!state.lastReport) return { pinned: false, reason: "No inspection report to pin yet." };
        const entry = {
          target: state.lastTarget, score: state.lastReport.score, grade: state.lastReport.grade,
          fingerprint: state.lastFingerprint, pinnedAt: new Date().toISOString(),
          agentDigests: state.lastNetwork ? await agentDigests(state.lastNetwork) : null,
        };
        state.pinned = [entry, ...state.pinned.filter((p) => p.target !== entry.target)];
        localStorage.setItem("agent-sigil-pinned", JSON.stringify(state.pinned));
        hooks.onPinned?.(state.pinned);
        return { pinned: true, ...entry };
      },
    },
    {
      name: "list_pinned_reports", effect: "read",
      description: "List trust reports pinned in this browser, with target, score, fingerprint, and pin time.",
      parameters: { type: "object", properties: {}, additionalProperties: false },
      async run() { return { pinned: state.pinned }; },
    },
  ];
}

// hooks.checkUrl, when given, must accept every address before it is contacted. Redirects
// are then refused, since they could lead to an address it never saw.
export async function inspectUrl(input, hooks) {
  const options = { credentials: "omit", ...(hooks.checkUrl && { redirect: "error", referrerPolicy: "no-referrer" }) };
  const { base, networkName } = resolveSiteBase(input);
  const origin = new URL(base).origin;
  hooks.checkUrl?.(base);
  if (origin !== location.origin) {
    const ok = await hooks.consent(origin, "fetch its public agent-manifest.json and network definition for inspection");
    if (!ok) throw new Error(`Visitor declined contact with ${origin}. Nothing was fetched.`);
  }
  const manifestRes = await fetch(new URL("agent-manifest.json", base), options);
  if (!manifestRes.ok) throw new Error(`agent-manifest.json at ${base} returned HTTP ${manifestRes.status}.`);
  const manifestText = await manifestRes.text();
  const manifest = JSON.parse(manifestText);
  const entry = (manifest.networks || []).find((n) => n.name === networkName) || manifest.networks?.[0];
  if (!entry?.hocon) throw new Error("Manifest does not point to a network definition (networks[].hocon).");
  const networkUrl = new URL(entry.hocon, base);
  hooks.checkUrl?.(networkUrl.href);
  if (networkUrl.origin !== origin && networkUrl.origin !== location.origin) {
    const ok = await hooks.consent(networkUrl.origin, "fetch the network definition the manifest points to");
    if (!ok) throw new Error(`Visitor declined contact with ${networkUrl.origin}.`);
  }
  const networkRes = await fetch(networkUrl, options);
  if (!networkRes.ok) throw new Error(`Network definition returned HTTP ${networkRes.status}.`);
  const networkText = await networkRes.text();
  const network = JSON.parse(networkText);
  const result = inspectManifest(manifest, network, { networkName });
  const cors = manifestRes.headers.get("access-control-allow-origin");
  result.findings.push(cors
    ? { severity: "pass", code: "manifest.cors", title: "Manifest is readable cross-origin (CORS)", evidence: `Access-Control-Allow-Origin: ${cors}` }
    : { severity: "warn", code: "manifest.cors", title: "No CORS header observed on the manifest response", evidence: "other agent sites may be blocked by the browser when calling this site" });
  result.counts = { pass: 0, warn: 0, fail: 0 };
  for (const f of result.findings) result.counts[f.severity] += 1;
  result.score = Math.max(0, 100 - result.counts.fail * 25 - result.counts.warn * 7);
  return { result, manifest, network, fingerprint: await fingerprint(networkText), agentDigests: await agentDigests(network), base, networkName: entry.name };
}

export async function inspectPasted(manifestText, networkText) {
  const manifest = JSON.parse(manifestText);
  const network = JSON.parse(networkText);
  return { result: inspectManifest(manifest, network), manifest, network, fingerprint: await fingerprint(networkText), agentDigests: await agentDigests(network) };
}
