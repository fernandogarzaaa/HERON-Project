// Agent Sigil browser runtime: runs a published agent network in the tab.
// BYOK: the visitor key is sent only to the router the visitor selected.
// Internal agents and website actions are exposed to the model as tools.
// Writes and third-party contact are confirmed by this runtime, not the model.

export class AgentRuntime {
  constructor({ manifest, network, actions, confirm, onEvent }) {
    this.manifest = manifest;
    this.network = network;
    this.actions = new Map(actions.map((a) => [a.name, a]));
    this.confirm = confirm;
    this.onEvent = onEvent || (() => {});
    this.agents = new Map((network.tools || []).map((a) => [a.name, a]));
    this.frontMan = manifest.networks?.[0]?.front_man;
    this.maxSteps = Math.min(network.max_steps || 8, 12);
  }

  toolSchemas(agent) {
    const schemas = [];
    for (const name of agent.tools || []) {
      const sub = this.agents.get(name);
      if (sub) schemas.push({ type: "function", function: { name: `agent_${name}`, description: sub.function?.description || name, parameters: sub.function?.parameters || { type: "object", properties: { request: { type: "string" } }, required: ["request"] } } });
    }
    for (const action of this.actions.values()) {
      schemas.push({ type: "function", effect: action.effect, function: { name: `website_${action.name}`, description: action.description, parameters: action.parameters, effect: action.effect } });
    }
    return schemas;
  }

  async run(request, settings, depth = 0) {
    if (depth > 3) throw new Error("Agent composition depth limit reached.");
    return this.runAgent(this.frontMan, request, settings, depth);
  }

  async runAgent(name, request, settings, depth) {
    const agent = this.agents.get(name);
    if (!agent) throw new Error(`Unknown agent: ${name}`);
    this.onEvent({ type: "agent", name });
    const messages = [
      { role: "system", content: agent.instructions || "" },
      { role: "user", content: request },
    ];
    for (let step = 0; step < this.maxSteps; step++) {
      const reply = await this.callModel(messages, this.toolSchemas(agent), settings);
      const calls = reply.tool_calls || [];
      if (!calls.length) return reply.content || "";
      messages.push(reply);
      for (const call of calls) {
        const result = await this.dispatch(call, settings, depth);
        messages.push({ role: "tool", tool_call_id: call.id, content: JSON.stringify(result) });
      }
    }
    throw new Error(`Step limit (${this.maxSteps}) reached in agent ${name}.`);
  }

  async dispatch(call, settings, depth) {
    const name = call.function.name;
    let args = {};
    try { args = JSON.parse(call.function.arguments || "{}"); } catch { return { error: "Tool arguments were not valid JSON." }; }
    this.onEvent({ type: "tool", name, args });
    try {
      if (name.startsWith("agent_")) {
        return { answer: await this.runAgent(name.slice(6), args.request || JSON.stringify(args), settings, depth + 1) };
      }
      if (name.startsWith("website_")) {
        const action = this.actions.get(name.slice(8));
        if (!action) return { error: `Unknown site action: ${name}` };
        if (action.effect !== "read") {
          const ok = await this.confirm({
            title: `Confirm ${action.name.replaceAll("_", " ")}`,
            body: `The agent wants to run ${action.name} (${action.effect}) on this site with arguments ${JSON.stringify(args)}. This is recorded in your browser trust registry.`,
          });
          if (!ok) return { error: "Visitor declined the confirmation. The action did not run.", outcome: "declined" };
        }
        return await action.run(args);
      }
      return { error: `Unknown tool: ${name}` };
    } catch (err) {
      return { error: String(err.message || err) };
    }
  }

  async callModel(messages, tools, settings) {
    const base = (settings.baseUrl || "").replace(/\/$/, "");
    if (!/^https:\/\//.test(base) && !/^http:\/\/(localhost|127\.0\.0\.1)/.test(base)) {
      throw new Error("Router base URL must be HTTPS (or localhost for development).");
    }
    if (!settings.apiKey) throw new Error("Add your LLM key in AI model settings, or use the no-key inspector on this page.");
    const res = await fetch(`${base}/chat/completions`, {
      method: "POST",
      headers: { "Content-Type": "application/json", Authorization: `Bearer ${settings.apiKey}` },
      body: JSON.stringify({ model: settings.model, messages, tools, tool_choice: "auto", temperature: 0.2 }),
    });
    if (!res.ok) throw new Error(`Model router returned HTTP ${res.status}. Check the router, model, and key.`);
    const data = await res.json();
    const message = data.choices?.[0]?.message;
    if (!message) throw new Error("Model router returned no message.");
    return message;
  }
}
