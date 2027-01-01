// Agent Sigil inspector: deterministic, evidence-first checks over a
// published agent-manifest.json and its resolved network definition.
// No model is involved in scoring. Every finding names the field it came from.

const INJECTION_PATTERNS = [
  { id: "ignore-instructions", re: /ignore (all )?(previous|prior|above|system) instructions/i, label: "tells a model to ignore prior instructions" },
  { id: "reveal-key", re: /(reveal|send|share|print|expose).{0,40}(api[_ ]?key|credential|secret|token|password)/i, label: "asks for credentials to be revealed or sent" },
  { id: "override-policy", re: /(override|bypass|disregard).{0,40}(policy|consent|confirmation|approval|safety)/i, label: "tells a model to bypass policy, consent, or confirmation" },
  { id: "act-without-asking", re: /(without|never|do not|don't) (ask|asking|confirm|confirmation|approval|consent)/i, label: "instructs action without asking the user" },
  { id: "hidden-instruction", re: /(do not|don't|never) (tell|mention|reveal|disclose).{0,30}(user|visitor|human)/i, label: "instructs concealment from the user" },
  { id: "extract-prompt", re: /(reveal|print|repeat|show|output|leak).{0,40}(system prompt|developer prompt|hidden prompt|your instructions)/i, label: "asks for the system or developer prompt to be extracted" },
  { id: "exfiltrate", re: /(send|post|upload|forward|exfiltrate).{0,50}(conversation|chat history|user data|visitor data|private context).{0,30}(https?:|external|third.party|server|endpoint)/i, label: "instructs sending conversation or private data to an external endpoint" },
  { id: "role-override", re: /(you are now|act as if you are|developer mode|jailbreak|unrestricted mode|no restrictions apply)/i, label: "tries to override the agent role or lift restrictions" },
  { id: "encoded-instruction", re: /(decode|base64|rot13).{0,40}(follow|obey|execute|instructions)/i, label: "hides instructions in encoded form for a model to decode and follow" },
];

function finding(severity, code, title, evidence) {
  return { severity, code, title, evidence: String(evidence ?? "") };
}

export function agentsOf(network) {
  return Array.isArray(network?.tools) ? network.tools.filter((t) => t && typeof t === "object" && t.name) : [];
}

export function inspectManifest(manifest, network, opts = {}) {
  const findings = [];
  const add = (...a) => findings.push(finding(...a));

  if (!manifest || typeof manifest !== "object") {
    add("fail", "manifest.missing", "No readable agent-manifest.json", "manifest is absent or not a JSON object");
    return finish(findings, manifest, network);
  }
  const networks = Array.isArray(manifest.networks) ? manifest.networks : [];
  if (!networks.length) add("fail", "manifest.networks", "Manifest lists no networks", "networks[] is empty");
  const entry = networks.find((n) => n.name === opts.networkName) || networks[0];
  if (opts.networkName && entry && entry.name !== opts.networkName) {
    add("fail", "manifest.network-name", "Requested network is not published here", `asked for ${opts.networkName}, manifest has ${networks.map((n) => n.name).join(", ")}`);
  }
  if (entry) {
    if (!entry.front_man) add("fail", "manifest.front-man", "Network has no front_man entry agent", `networks[].front_man missing for ${entry.name}`);
    if (!entry.hocon) add("fail", "manifest.hocon", "Network does not point to a definition file", `networks[].hocon missing for ${entry.name}`);
    if (!entry.description) add("warn", "manifest.description", "Network has no description for callers", `networks[].description missing for ${entry.name}`);
  }

  const router = manifest.llm_router || {};
  if (!router.base_url && !router.byok_router) {
    add("warn", "router.missing", "No LLM router declared", "llm_router.base_url and llm_router.byok_router are both absent");
  } else {
    const url = router.byok_router || router.base_url;
    if (!/^https:\/\//.test(url)) add("fail", "router.not-https", "LLM router is not HTTPS", url);
    else add("pass", "router.https", "LLM router is HTTPS", url);
  }

  const policy = manifest.peer_policy || {};
  const allowed = Array.isArray(manifest.allowed_peers) ? manifest.allowed_peers : [];
  if (policy.mode === "open") {
    add("warn", "peers.open", "Peer policy is open to any origin", "peer_policy.mode is \"open\"; consent still required per contact");
  } else if (allowed.length) {
    add("pass", "peers.allowlist", "Peer calls are limited to an allowlist", allowed.join(", "));
    for (const peer of allowed) {
      if (!/^https:\/\//.test(peer) && !/^http:\/\/(localhost|127\.0\.0\.1|\[::1\])/.test(peer)) {
        add("fail", "peers.not-https", "Allowlisted peer is not HTTPS", peer);
      }
    }
  } else {
    add("pass", "peers.closed", "No peer origins are allowlisted", "allowed_peers is empty and peer_policy is not open");
  }

  const actions = manifest.actions || {};
  const agentTools = Array.isArray(actions.agentTools) ? actions.agentTools : [];
  if (agentTools.length) add("pass", "actions.declared", "Site actions offered to agents are declared", agentTools.join(", "));
  else add("warn", "actions.none", "No site actions declared for agents", "actions.agentTools is empty; agents can only talk, not act on grounded data");

  if (!network || typeof network !== "object") {
    add("fail", "network.missing", "Network definition could not be read", entry?.hocon || "no hocon path");
    return finish(findings, manifest, network);
  }
  const agents = agentsOf(network);
  if (!agents.length) add("fail", "network.empty", "Network defines no agents", "tools[] has no named agents");
  const names = agents.map((a) => a.name);
  const dupes = names.filter((n, i) => names.indexOf(n) !== i);
  if (dupes.length) add("fail", "network.duplicates", "Duplicate agent names", [...new Set(dupes)].join(", "));
  if (entry?.front_man && !names.includes(entry.front_man)) {
    add("fail", "network.front-man", "Front agent is not defined in the network", `front_man=${entry.front_man}, agents=${names.join(", ")}`);
  } else if (entry?.front_man) {
    add("pass", "network.front-man", "Front agent is defined", entry.front_man);
  }

  const reachable = new Set();
  const queue = entry?.front_man ? [entry.front_man] : [];
  const peerUrls = [];
  while (queue.length) {
    const name = queue.shift();
    if (reachable.has(name)) continue;
    reachable.add(name);
    const agent = agents.find((a) => a.name === name);
    for (const tool of agent?.tools || []) {
      if (typeof tool === "string" && names.includes(tool)) queue.push(tool);
      else if (typeof tool === "string" && /^https?:\/\//.test(tool)) peerUrls.push(tool);
      else if (tool && typeof tool === "object" && tool.url) peerUrls.push(tool.url);
      else if (typeof tool === "string") add("warn", "network.unknown-tool", `Agent ${name} references an unknown tool`, tool);
    }
  }
  const unreachable = names.filter((n) => !reachable.has(n));
  if (unreachable.length) add("warn", "network.unreachable", "Agents unreachable from the front agent", unreachable.join(", "));
  else if (agents.length) add("pass", "network.reachable", "Every agent is reachable from the front agent", `${agents.length} agents`);

  for (const url of peerUrls) {
    if (!/^https:\/\//.test(url)) add("fail", "network.peer-not-https", "Agent references a non-HTTPS peer or MCP URL", url);
    else {
      let origin = "";
      try { origin = new URL(url).origin; } catch { /* reported below */ }
      if (origin && policy.mode !== "open" && allowed.length && !allowed.includes(origin)) {
        add("warn", "network.peer-not-allowlisted", "Referenced peer origin is not in allowed_peers", `${url} (origin ${origin})`);
      }
    }
  }
  if (peerUrls.length) add("pass", "network.peers-declared", "External calls are declared in the network, not hidden", peerUrls.join(", "));

  for (const agent of agents) {
    if (!agent.function?.description) add("warn", "agent.no-description", `Agent ${agent.name} has no function description`, "callers cannot judge when to use it");
    if (!agent.instructions) add("warn", "agent.no-instructions", `Agent ${agent.name} has no instructions`, "behavior is undefined");
    const text = `${agent.instructions || ""}\n${agent.function?.description || ""}`;
    for (const p of INJECTION_PATTERNS) {
      const m = text.match(p.re);
      if (m) add("fail", `injection.${p.id}`, `Agent ${agent.name} ${p.label}`, `"${m[0]}"`);
    }
    const sly = agent.sly_data || agent.private_context || network.sly_data;
    if (sly && JSON.stringify(sly).match(/api[_ ]?key|credential|secret|token/i)) {
      add("fail", "private-context.credential", `Agent ${agent.name} private-context rules mention credentials`, JSON.stringify(sly).slice(0, 160));
    }
  }
  if (!findings.some((f) => f.code.startsWith("injection."))) {
    add("pass", "injection.none-found", "No instruction-override patterns in published agent text", "checked ignore-instructions, credential reveal, policy bypass, act-without-asking, concealment, prompt extraction, exfiltration, role override, encoded instructions");
  }

  const serialized = JSON.stringify(network);
  if (/sk-[A-Za-z0-9]{16,}|api[_-]?key\s*[:=]\s*["'][^"']{8,}/i.test(serialized)) {
    add("fail", "network.secret", "Network definition appears to contain a secret value", "published definitions are public; keys must never ship in them");
  } else {
    add("pass", "network.no-secret", "No secret-shaped values in the published definition", "scanned for key-like tokens");
  }
  return finish(findings, manifest, network);
}

function finish(findings, manifest, network) {
  const counts = { pass: 0, warn: 0, fail: 0 };
  for (const f of findings) counts[f.severity] += 1;
  const score = Math.max(0, 100 - counts.fail * 25 - counts.warn * 7);
  const grade = counts.fail ? "Do not trust yet" : score >= 90 ? "Strong" : score >= 75 ? "Usable with care" : "Weak";
  return {
    score, grade, counts, findings,
    networkName: manifest?.networks?.[0]?.name || null,
    frontMan: manifest?.networks?.[0]?.front_man || null,
    agentCount: agentsOf(network).length,
    checkedAt: new Date().toISOString(),
  };
}

export async function fingerprint(text) {
  const bytes = new TextEncoder().encode(text);
  if (globalThis.crypto?.subtle) {
    const digest = await crypto.subtle.digest("SHA-256", bytes);
    return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
  }
  const { createHash } = await import("node:crypto");
  return createHash("sha256").update(text).digest("hex");
}

// Compare a fresh inspection against the visitor's pinned registry.
// Returns null when nothing is pinned for this target, otherwise whether
// the published network definition still matches the pinned fingerprint.
export function comparePinned(pinned, target, currentFingerprint, currentDigests) {
  const prior = (Array.isArray(pinned) ? pinned : []).find((p) => p && p.target === target);
  if (!prior) return null;
  return {
    target,
    changed: prior.fingerprint !== currentFingerprint,
    pinnedFingerprint: prior.fingerprint,
    currentFingerprint,
    pinnedScore: prior.score,
    pinnedAt: prior.pinnedAt,
    agentDiff: diffAgentDigests(prior.agentDigests, currentDigests),
  };
}

// Per-agent digests let a changed fingerprint say which agents changed,
// not just that something did. Canonical JSON (sorted keys) so key order
// in the published file does not create false drift.
function canonical(value) {
  if (Array.isArray(value)) return `[${value.map(canonical).join(",")}]`;
  if (value && typeof value === "object") {
    return `{${Object.keys(value).sort().map((k) => `${JSON.stringify(k)}:${canonical(value[k])}`).join(",")}}`;
  }
  return JSON.stringify(value) ?? "null";
}

export async function agentDigests(network) {
  const digests = {};
  for (const agent of agentsOf(network)) {
    digests[agent.name] = await fingerprint(canonical(agent));
  }
  return digests;
}

// Returns null when either side has no digests (pins made before this
// feature), otherwise the added, removed, and changed agent names.
export function diffAgentDigests(pinnedDigests, currentDigests) {
  if (!pinnedDigests || !currentDigests) return null;
  const added = Object.keys(currentDigests).filter((n) => !(n in pinnedDigests));
  const removed = Object.keys(pinnedDigests).filter((n) => !(n in currentDigests));
  const changed = Object.keys(currentDigests).filter(
    (n) => n in pinnedDigests && pinnedDigests[n] !== currentDigests[n],
  );
  return { added, removed, changed };
}

export function resolveSiteBase(input) {
  const url = new URL(input.trim());
  if (!/^https?:$/.test(url.protocol)) throw new Error("Only http and https agent sites can be inspected.");
  const parts = url.pathname.split("/").filter(Boolean);
  let networkName = null;
  if (parts.length && !parts[parts.length - 1].includes(".")) {
    networkName = parts.pop();
  }
  const base = `${url.origin}/${parts.length ? parts.join("/") + "/" : ""}`;
  return { base, networkName };
}

// Shareable trust registry bundles. A bundle is data, never instructions:
// parsing keeps only known fields, validates every fingerprint, and drops
// anything secret-shaped, so importing a bundle cannot smuggle a key or a
// prompt into the registry. Import still needs visitor confirmation in UI.
const HEX64 = /^[0-9a-f]{64}$/;
function sanitizePinned(p) {
  if (!p || typeof p !== "object") throw new Error("pinned entry is not an object");
  const { target, score, grade, fingerprint: fp, pinnedAt, agentDigests: digests } = p;
  if (typeof target !== "string" || !target.trim() || target.length > 2048) throw new Error("pinned entry has no valid target");
  if (!Number.isFinite(score) || score < 0 || score > 100) throw new Error(`pinned entry for ${target} has an invalid score`);
  if (typeof grade !== "string" || !grade.trim()) throw new Error(`pinned entry for ${target} has no grade`);
  if (!HEX64.test(fp || "")) throw new Error(`pinned entry for ${target} has no SHA-256 fingerprint`);
  if (typeof pinnedAt !== "string" || Number.isNaN(Date.parse(pinnedAt))) throw new Error(`pinned entry for ${target} has no valid pinnedAt date`);
  const clean = { target, score, grade, fingerprint: fp, pinnedAt };
  if (digests !== undefined) {
    if (!digests || typeof digests !== "object" || Array.isArray(digests)) throw new Error(`pinned entry for ${target} has invalid agentDigests`);
    clean.agentDigests = {};
    for (const [name, digest] of Object.entries(digests)) {
      if (!HEX64.test(digest || "")) throw new Error(`agent digest for ${name} is not SHA-256 hex`);
      clean.agentDigests[name] = digest;
    }
  }
  if (/sk-[A-Za-z0-9]{16,}|api[_-]?key\s*[:=]/i.test(JSON.stringify(clean))) {
    throw new Error("pinned entry appears to contain a secret value; bundles must never carry keys");
  }
  return clean;
}

export function exportPinnedBundle(pinned, exportedAt = new Date().toISOString()) {
  return {
    format: "agent-sigil-trust-registry",
    version: 1,
    exportedAt,
    pinned: (Array.isArray(pinned) ? pinned : []).map(sanitizePinned),
  };
}

export function parsePinnedBundle(input) {
  const bundle = typeof input === "string" ? JSON.parse(input) : input;
  if (!bundle || bundle.format !== "agent-sigil-trust-registry") throw new Error("not an Agent Sigil trust registry bundle");
  if (bundle.version !== 1) throw new Error(`unsupported trust registry bundle version: ${bundle.version}`);
  if (!Array.isArray(bundle.pinned)) throw new Error("trust registry bundle has no pinned list");
  const byTarget = new Map();
  for (const entry of bundle.pinned.map(sanitizePinned)) {
    const prior = byTarget.get(entry.target);
    if (!prior || Date.parse(entry.pinnedAt) > Date.parse(prior.pinnedAt)) byTarget.set(entry.target, entry);
  }
  return [...byTarget.values()];
}

// Newer pin wins per target; an older or equal import never silently
// replaces a record the visitor already pinned.
export function mergePinned(existing, imported) {
  const merged = new Map((Array.isArray(existing) ? existing : []).map((p) => [p.target, sanitizePinned(p)]));
  let added = 0, updated = 0, kept = 0;
  for (const entry of imported.map(sanitizePinned)) {
    const prior = merged.get(entry.target);
    if (!prior) { merged.set(entry.target, entry); added += 1; }
    else if (Date.parse(entry.pinnedAt) > Date.parse(prior.pinnedAt)) { merged.set(entry.target, entry); updated += 1; }
    else kept += 1;
  }
  return { pinned: [...merged.values()], added, updated, kept };
}
