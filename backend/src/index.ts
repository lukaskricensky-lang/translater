import { createApp } from "./app.ts";

const port = Number(process.env.PORT ?? "8787");
const host = process.env.HOST?.trim() || "127.0.0.1";

const created = createApp();

const server = Bun.serve({
  port: Number.isFinite(port) && port > 0 ? port : 8787,
  hostname: host,
  fetch: created.app.fetch,
  idleTimeout: 120,
});

const settings = created.repositories.settings.get();
console.log(
  `[translater-backend] Listening on http://${server.hostname}:${server.port} (provider=${created.providerRegistry.getActiveProviderName(
    settings
  )}, target=${settings.targetLanguage})`
);

function shutdown(): void {
  server.stop(true);
  created.close();
  process.exit(0);
}

process.on("SIGINT", shutdown);
process.on("SIGTERM", shutdown);
