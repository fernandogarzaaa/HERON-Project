// Heron's relay: a Cloudflare Worker with two jobs that need a fixed place on the internet.
//
// - connect.js carries a phone's connection to its owner's computer.
// - push.js hands notifications to Apple.
//
// It can read neither, and it keeps neither. Requests and answers are described in README.md.

import { connect } from "./connect.js";
import { Refused, reply } from "./common.js";
import { push, register } from "./push.js";

export { Room } from "./connect.js";

export default {
  async fetch(request, env) {
    const { pathname } = new URL(request.url);
    try {
      if (pathname === "/healthz" && request.method === "GET") return reply(200, { ok: true });
      const way = /^\/v1\/(host|phone)\/([A-Za-z0-9_-]{43})(?:\/([0-9a-f]{32}))?$/.exec(pathname);
      if (way) return await connect(request, env, { side: way[1], room: way[2], id: way[3] });
      const route = { "/v1/register": register, "/v1/push": push }[pathname];
      if (!route) return reply(404, { error: "Nothing here." });
      if (request.method !== "POST") return reply(405, { error: "Use POST." });
      return await route(request, env);
    } catch (error) {
      if (error instanceof Refused) return reply(error.status, { error: error.message }, error.headers);
      console.error(`relay error: ${error?.name}: ${error?.message}`);
      return reply(500, { error: "The relay failed. Try again later." });
    }
  },
};
