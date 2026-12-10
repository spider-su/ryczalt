// Static assets remain asset-first; only the two fixed event paths invoke this handler first.
const origin = "https://ryczalt.smart-box.workers.dev";
const app = "ryczalt";
const paths = new Map([["/beta-event/group", "group"], ["/beta-event/play", "play"]]);

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (!url.pathname.startsWith("/beta-event/")) return env.ASSETS.fetch(request);
    const headers = { "Cache-Control": "no-store" };
    const event = paths.get(url.pathname);
    if (!event || url.search) return new Response(null, {status: 404, headers});
    if (request.method !== "POST") return new Response(null, {status: 405, headers});
    const suppliedOrigin = request.headers.get("Origin");
    const sameOrigin = suppliedOrigin === origin ||
      ((suppliedOrigin === "null" || suppliedOrigin === null) && request.headers.get("Sec-Fetch-Site") === "same-origin");
    if (!sameOrigin || request.body !== null) {
      return new Response(null, {status: 403, headers});
    }
    // No IP, referrer, payload, identifier, cookie or calculator value is stored.
    try {
      env.BETA_EVENTS.writeDataPoint({indexes: [app], blobs: [event], doubles: [1]});
    } catch {
      return new Response(null, {status: 503, headers});
    }
    return new Response(null, {status: 204, headers});
  }
};
