import { afterEach, beforeEach, describe, expect, test } from "bun:test";
import { mkdtempSync, rmSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { createApp, type CreatedApp } from "../src/app.ts";

const PUBLIC_DIR = path.resolve(import.meta.dir, "../public");

/** Returns the inner HTML of the `<section>` whose id is `id`, honouring nested sections. */
function extractSection(html: string, id: string): string {
  const openMatch = new RegExp(`<section\\b[^>]*\\bid="${id}"[^>]*>`, "i").exec(html);
  if (!openMatch) throw new Error(`Section #${id} not found`);

  const start = openMatch.index + openMatch[0].length;
  const tagPattern = /<(\/?)section\b[^>]*>/gi;
  tagPattern.lastIndex = start;

  let depth = 1;
  let match: RegExpExecArray | null;
  while ((match = tagPattern.exec(html)) !== null) {
    depth += match[1] === "/" ? -1 : 1;
    if (depth === 0) return html.slice(start, match.index);
  }
  throw new Error(`Section #${id} is not closed`);
}

describe("PWA companion static shell", () => {
  let tmpDir: string;
  let created: CreatedApp;
  let server: ReturnType<typeof Bun.serve> | null = null;

  /** Fetches over a real socket: Bun derives Content-Type from the file when it serialises the response. */
  async function fetchOverWire(assetPath: string): Promise<Response> {
    server ??= Bun.serve({ port: 0, hostname: "127.0.0.1", fetch: created.app.fetch });
    return fetch(`http://127.0.0.1:${server.port}${assetPath}`);
  }

  beforeEach(() => {
    tmpDir = mkdtempSync(path.join(os.tmpdir(), "translater-pwa-test-"));
    created = createApp({
      dbPath: path.join(tmpDir, "translater.db"),
      secretsPath: path.join(tmpDir, "secrets.json"),
      envGeminiApiKey: null,
      envProvider: "mock",
      publicDir: PUBLIC_DIR,
    });
  });

  afterEach(() => {
    server?.stop(true);
    server = null;
    created.close();
    rmSync(tmpDir, { recursive: true, force: true });
  });

  test("GET / serves the HTML app shell with iOS standalone metadata", async () => {
    const res = await fetchOverWire("/");
    expect(res.status).toBe(200);
    expect(res.headers.get("content-type") ?? "").toContain("text/html");

    const html = await res.text();
    expect(html).toContain('id="app"');
    expect(html).toContain('id="view-translate"');
    expect(html).toContain('id="view-history"');
    expect(html).toContain('id="view-saved"');
    expect(html).toContain('id="view-settings"');
    expect(html).toContain('id="onboarding"');
    expect(html).toContain('name="apple-mobile-web-app-capable"');
    expect(html).toContain('name="apple-mobile-web-app-status-bar-style"');
    expect(html).toContain("viewport-fit=cover");
    expect(html).toContain('rel="manifest"');
    expect(html).toContain('href="/styles.css"');
    expect(html).toContain('src="/app.js"');
  });

  test("active translate view has no <select> or language picker controls", async () => {
    const html = await (await created.app.request("/")).text();
    const translateView = extractSection(html, "view-translate");

    expect(translateView.length).toBeGreaterThan(0);
    expect(translateView).not.toMatch(/<select\b/i);
    expect(translateView).not.toMatch(/<datalist\b/i);
    expect(translateView).not.toMatch(/language-picker|lang-picker|data-lang-picker/i);
    expect(translateView).not.toMatch(/name="(?:sourceLang|targetLang|targetLanguage)"/i);
  });

  test("language pickers exist only in onboarding and settings", async () => {
    const html = await (await created.app.request("/")).text();
    expect(extractSection(html, "onboarding")).toContain("data-lang-picker");
    expect(extractSection(html, "view-settings")).toContain("data-lang-picker");
  });

  test("GET /manifest.json returns a valid standalone web app manifest", async () => {
    const res = await fetchOverWire("/manifest.json");
    expect(res.status).toBe(200);
    expect(res.headers.get("content-type") ?? "").toContain("json");

    const manifest = JSON.parse(await res.text()) as Record<string, unknown>;
    expect(manifest.name).toBe("Translater");
    expect(manifest.short_name).toBe("Translater");
    expect(manifest.start_url).toBe("/");
    expect(manifest.display).toBe("standalone");
    expect(Array.isArray(manifest.icons)).toBe(true);
  });

  test.each([
    ["/styles.css", "text/css"],
    ["/app.js", "javascript"],
    ["/icon.svg", "image/svg+xml"],
  ])("GET %s returns a non-empty asset (%s)", async (assetPath, mime) => {
    const res = await fetchOverWire(assetPath);
    expect(res.status).toBe(200);
    expect(res.headers.get("content-type") ?? "").toContain(mime);
    expect((await res.text()).trim().length).toBeGreaterThan(0);
  });

  test("manifest and HTML use the natural monochrome theme", async () => {
    const manifest = JSON.parse(await (await fetchOverWire("/manifest.json")).text()) as Record<string, unknown>;
    expect(String(manifest.theme_color).toLowerCase()).toBe("#18181b");
    expect(JSON.stringify(manifest).toLowerCase()).not.toContain("#db2777");

    const html = (await (await created.app.request("/")).text()).toLowerCase();
    expect(html).not.toContain("#db2777");
    expect(html).toMatch(/name="theme-color" content="#f5f5f7" media="\(prefers-color-scheme: light\)"/);
    expect(html).toMatch(/name="theme-color" content="#0b0b0d" media="\(prefers-color-scheme: dark\)"/);
  });

  test("styles and icon contain no legacy magenta", async () => {
    const legacy = ["#db2777", "#d6246e", "#ff5c9d", "#be185d", "#ff7ab0", "#ec4899"];
    const css = (await (await fetchOverWire("/styles.css")).text()).toLowerCase();
    const icon = (await (await fetchOverWire("/icon.svg")).text()).toLowerCase();
    for (const hex of legacy) {
      expect(css).not.toContain(hex);
      expect(icon).not.toContain(hex);
    }
    // Dark mode prominent fills carry dark text so the chalk accent stays legible.
    expect(css).toContain("--on-accent: #111113");
    expect(css).toMatch(/\.btn-primary\s*{[^}]*linear-gradient|--accent-gradient:\s*linear-gradient\(180deg/);
    expect(css).toContain(".history-edit-form");
    expect(css).toContain(".btn-cancel");
  });

  test("app.js supports cancelling a translation and editing history entries", async () => {
    const js = await (await fetchOverWire("/app.js")).text();
    expect(js).toContain("function cancelActiveTranslation(");
    expect(js).toMatch(/state\.stream\?\.abort\(\)/);
    expect(js).toMatch(/\bcancel\(\)\s*{/);
    expect(js).toContain('"Cancelled"');
    expect(js).toContain('"Retry"');
    expect(js).toContain("/api/v1/history/${encodeURIComponent(entry.id)}");
    expect(js).toMatch(/method:\s*"PATCH",\s*body,\s*signal: controller\.signal/);
    expect(js).toContain("retranslate: true");
    expect(js).toContain("retranslate: false");
    expect(js).toMatch(/\bedit:\s*\n?\s*'<svg/);
  });

  test("history PATCH edits and keeps id and createdAt (server contract the editor relies on)", async () => {
    const translated = await created.app.request("/api/v1/translate", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ word: "pulled", contextSentence: "She pulled it off." }),
    });
    expect(translated.status).toBe(200);
    const entry = (await translated.json()) as { id: string; createdAt: string };

    const res = await created.app.request(`/api/v1/history/${encodeURIComponent(entry.id)}`, {
      method: "PATCH",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ word: "pull off", directTranslation: "zvládnout", contextSentence: "She pulled it off.", retranslate: false }),
    });
    expect(res.status).toBe(200);
    const updated = (await res.json()) as Record<string, unknown>;
    expect(updated.id).toBe(entry.id);
    expect(updated.createdAt).toBe(entry.createdAt);
    expect(updated.word).toBe("pull off");
    expect(updated.directTranslation).toBe("zvládnout");
  });

  test("API routes still win over the static fallback", async () => {
    const res = await created.app.request("/api/v1/settings");
    expect(res.status).toBe(200);
    expect(res.headers.get("content-type") ?? "").toContain("application/json");

    const missing = await created.app.request("/api/v1/does-not-exist");
    expect(missing.status).toBe(404);
  });
});
