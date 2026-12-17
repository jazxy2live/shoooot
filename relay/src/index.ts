import { Channel, error } from "./channel";

export { Channel };

const ROUTE = /^\/v1\/channels\/([0-9a-f]{32})(\/.*)?$/;

export default {
  async fetch(request, env): Promise<Response> {
    const url = new URL(request.url);
    if (url.pathname === "/health") return Response.json({ ok: true, service: "shoooot" });

    const match = ROUTE.exec(url.pathname);
    if (!match) return error(404, "not_found");
    const channel = match[1]!;

    const creating = request.method === "PUT" && !match[2];
    const { success } = creating
      ? await env.CREATE_LIMIT.limit({ key: request.headers.get("CF-Connecting-IP") ?? "local" })
      : await env.CHANNEL_LIMIT.limit({ key: channel });
    if (!success) return error(429, "slow_down");

    return env.CHANNELS.get(env.CHANNELS.idFromName(channel)).fetch(request);
  },
} satisfies ExportedHandler<Env>;
