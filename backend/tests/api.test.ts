import { afterEach, beforeEach, describe, expect, test } from "bun:test";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { createApp, type CreatedApp } from "../src/app.ts";
import {
  AppSettingsSchema,
  SavedWordSchema,
  TranslationPayloadSchema,
} from "../src/domain/schemas.ts";

interface SseEvent {
  event: string;
  data: unknown;
}

function parseSseStream(raw: string): SseEvent[] {
  const blocks = raw.split(/\r?\n\r?\n/);
  const events: SseEvent[] = [];

  for (const block of blocks) {
    const trimmed = block.trim();
    if (!trimmed) continue;

    let event = "message";
    const dataLines: string[] = [];

    for (const line of trimmed.split(/\r?\n/)) {
      if (line.startsWith("event:")) {
        event = line.slice(6).trim();
      } else if (line.startsWith("data:")) {
        dataLines.push(line.slice(5).trim());
      }
    }

    if (dataLines.length === 0) continue;
    const rawData = dataLines.join("\n");
    let parsed: unknown = rawData;
    try {
      parsed = JSON.parse(rawData);
    } catch {
      // Keep raw string if non-JSON
    }
    events.push({ event, data: parsed });
  }

  return events;
}

describe("HTTP API Integration (Hono + SQLite + SSE)", () => {
  let tmpDir: string;
  let created: CreatedApp;

  beforeEach(() => {
    tmpDir = mkdtempSync(path.join(os.tmpdir(), "translater-api-test-"));
    created = createApp({
      dbPath: path.join(tmpDir, "translater.db"),
      secretsPath: path.join(tmpDir, "secrets.json"),
      envGeminiApiKey: null,
      envProvider: "mock",
      publicDir: path.join(tmpDir, "public"),
    });
  });

  afterEach(() => {
    created.close();
    rmSync(tmpDir, { recursive: true, force: true });
  });

  test("GET /health and GET /api/v1/openapi.json return expected metadata and CORS headers", async () => {
    const healthRes = await created.app.request("/health");
    expect(healthRes.status).toBe(200);
    expect(healthRes.headers.get("access-control-allow-origin")).toBe("*");

    const healthJson = (await healthRes.json()) as Record<string, unknown>;
    expect(healthJson.status).toBe("ok");
    expect(healthJson.db).toBe("ok");
    expect(healthJson.activeProvider).toBe("mock");
    expect(healthJson.version).toBe("0.1.0");
    expect(typeof healthJson.timestamp).toBe("string");

    const openApiRes = await created.app.request("/api/v1/openapi.json");
    expect(openApiRes.status).toBe(200);
    const spec = (await openApiRes.json()) as {
      openapi: string;
      paths: Record<string, unknown>;
    };
    expect(spec.openapi).toBe("3.1.0");
    expect(spec.paths["/api/v1/translate"]).toBeDefined();
    expect(spec.paths["/api/v1/translate/stream"]).toBeDefined();
    expect(spec.paths["/api/v1/saved"]).toBeDefined();
    expect(spec.paths["/api/v1/settings"]).toBeDefined();
  });

  test("POST /api/v1/translate uses settings.targetLanguage fallback, caches hits, and respects forceRefresh", async () => {
    // Configure settings.targetLanguage = Czech
    const patchRes = await created.app.request("/api/v1/settings", {
      method: "PATCH",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ targetLanguage: "Czech" }),
    });
    expect(patchRes.status).toBe(200);

    // First call with omitted/null targetLang -> resolves to Czech
    const firstRes = await created.app.request("/api/v1/translate", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        word: "pulled",
        contextSentence: "I can't believe he pulled it off at the last minute!",
        contextType: "video",
        targetLang: null,
      }),
    });
    expect(firstRes.status).toBe(200);
    const firstPayload = TranslationPayloadSchema.parse(await firstRes.json());
    expect(firstPayload.targetLang).toBe("Czech");
    expect(firstPayload.directTranslation).toBe("zvládl / dokázal");
    expect(firstPayload.lemma).toBe("pull off");
    expect(firstPayload.partOfSpeech).toBe("phrasal verb");
    expect(firstPayload.cached).toBe(false);
    expect(firstPayload.provider).toBe("mock");

    // Second identical call -> cache hit!
    const secondRes = await created.app.request("/api/v1/translate", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        word: "pulled",
        contextSentence: "I can't believe he pulled it off at the last minute!",
        contextType: "browser",
      }),
    });
    expect(secondRes.status).toBe(200);
    const secondPayload = TranslationPayloadSchema.parse(await secondRes.json());
    expect(secondPayload.cached).toBe(true);
    expect(secondPayload.id).not.toBe(firstPayload.id);
    expect(secondPayload.contextType).toBe("browser");

    // forceRefresh: true bypasses cache
    const thirdRes = await created.app.request("/api/v1/translate", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        word: "pulled",
        contextSentence: "I can't believe he pulled it off at the last minute!",
        forceRefresh: true,
      }),
    });
    expect(thirdRes.status).toBe(200);
    const thirdPayload = TranslationPayloadSchema.parse(await thirdRes.json());
    expect(thirdPayload.cached).toBe(false);
  });

  test("POST /api/v1/translate/stream emits meta -> translation -> explanation_delta* -> done for miss and cache hit", async () => {
    const reqBody = JSON.stringify({
      word: "pulled",
      contextSentence: "I can't believe he pulled it off at the last minute!",
      contextType: "video",
      targetLang: "Czech",
    });

    // Cache miss SSE
    const missRes = await created.app.request("/api/v1/translate/stream", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: reqBody,
    });
    expect(missRes.status).toBe(200);
    expect(missRes.headers.get("content-type")).toContain("text/event-stream");

    const missEvents = parseSseStream(await missRes.text());
    expect(missEvents.length).toBeGreaterThanOrEqual(4);
    expect(missEvents[0]?.event).toBe("meta");
    expect((missEvents[0]?.data as { cached: boolean }).cached).toBe(false);
    expect(missEvents[1]?.event).toBe("translation");

    const missDeltas = missEvents.slice(2, -1);
    expect(missDeltas.length).toBeGreaterThan(0);
    expect(missDeltas.every((e) => e.event === "explanation_delta")).toBe(true);

    const lastMiss = missEvents[missEvents.length - 1]!;
    expect(lastMiss.event).toBe("done");
    const donePayload = TranslationPayloadSchema.parse(lastMiss.data);
    expect(donePayload.cached).toBe(false);

    const stitchedExplanation = missDeltas
      .map((e) => (e.data as { delta: string }).delta)
      .join("");
    expect(stitchedExplanation).toBe(donePayload.contextualExplanation);

    // Cache hit SSE still emits full lifecycle uniformly
    const hitRes = await created.app.request("/api/v1/translate/stream", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: reqBody,
    });
    expect(hitRes.status).toBe(200);
    const hitEvents = parseSseStream(await hitRes.text());
    expect(hitEvents.map((e) => e.event)).toEqual([
      "meta",
      "translation",
      "explanation_delta",
      "done",
    ]);
    expect((hitEvents[0]?.data as { cached: boolean }).cached).toBe(true);
    expect((hitEvents[3]?.data as { cached: boolean }).cached).toBe(true);
  });

  test("returns 400 validation errors on invalid translate/settings payloads", async () => {
    const emptyWord = await created.app.request("/api/v1/translate", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ word: "   " }),
    });
    expect(emptyWord.status).toBe(400);
    const err1 = (await emptyWord.json()) as { error: { code: string } };
    expect(err1.error.code).toBe("VALIDATION_ERROR");

    const badStream = await created.app.request("/api/v1/translate/stream", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: "{bad json",
    });
    expect(badStream.status).toBe(400);

    const badOllamaUrl = await created.app.request("/api/v1/settings", {
      method: "PATCH",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ ollamaBaseUrl: "ftp://localhost:11434" }),
    });
    expect(badOllamaUrl.status).toBe(400);
  });

  test("History, Saved Words CRUD, Settings secret masking, Providers status, and Static hook", async () => {
    // Translate twice to populate history
    const t1Res = await created.app.request("/api/v1/translate", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ word: "grim", contextSentence: "Grim news.", targetLang: "Czech" }),
    });
    const t1 = TranslationPayloadSchema.parse(await t1Res.json());

    await created.app.request("/api/v1/translate", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ word: "preempts", contextSentence: "Rule preempts all.", targetLang: "Czech" }),
    });

    // History list & search
    const histAll = (await (await created.app.request("/api/v1/history")).json()) as {
      items: unknown[];
      total: number;
    };
    expect(histAll.total).toBe(2);

    const histFiltered = (await (
      await created.app.request("/api/v1/history?q=grim")
    ).json()) as { items: Array<{ word: string }>; total: number };
    expect(histFiltered.total).toBe(1);
    expect(histFiltered.items[0]?.word).toBe("grim");

    // Save word (201), targetLang falls back to settings
    const saveRes = await created.app.request("/api/v1/saved", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        historyId: t1.id,
        word: t1.word,
        contextSentence: t1.contextSentence,
        sourceLang: t1.sourceLang,
        directTranslation: t1.directTranslation,
        contextualExplanation: t1.contextualExplanation,
        notes: "Initial note",
      }),
    });
    expect(saveRes.status).toBe(201);
    const saved = SavedWordSchema.parse(await saveRes.json());
    expect(saved.targetLang).toBe("English");
    expect(saved.historyId).toBe(t1.id);

    // List saved
    const savedList = (await (
      await created.app.request("/api/v1/saved?q=Initial")
    ).json()) as { items: unknown[]; total: number };
    expect(savedList.total).toBe(1);

    // Patch saved
    const patchSaved = await created.app.request(`/api/v1/saved/${saved.id}`, {
      method: "PATCH",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ notes: "Updated note" }),
    });
    expect(patchSaved.status).toBe(200);
    expect((await patchSaved.json() as { notes: string | null }).notes).toBe(
      "Updated note"
    );

    // 404 on missing saved word
    const missingSaved = await created.app.request("/api/v1/saved/nonexistent", {
      method: "PATCH",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ notes: "x" }),
    });
    expect(missingSaved.status).toBe(404);

    // Delete history single & clear
    expect(
      (await created.app.request(`/api/v1/history/${t1.id}`, { method: "DELETE" }))
        .status
    ).toBe(200);
    expect(
      (await created.app.request(`/api/v1/history/${t1.id}`, { method: "DELETE" }))
        .status
    ).toBe(404);
    expect(
      (await created.app.request("/api/v1/history", { method: "DELETE" })).status
    ).toBe(200);

    // Delete saved
    expect(
      (await created.app.request(`/api/v1/saved/${saved.id}`, { method: "DELETE" }))
        .status
    ).toBe(200);
    expect(
      (await created.app.request(`/api/v1/saved/${saved.id}`, { method: "DELETE" }))
        .status
    ).toBe(404);

    // Settings never leak raw key
    const setKeyRes = await created.app.request("/api/v1/settings", {
      method: "PATCH",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        geminiApiKey: "AIzaSecretApiKeyValue1234",
        onboardingCompleted: true,
      }),
    });
    expect(setKeyRes.status).toBe(200);
    const setKeyText = await setKeyRes.text();
    expect(setKeyText).not.toContain("AIzaSecretApiKeyValue1234");
    const parsedSettings = AppSettingsSchema.parse(JSON.parse(setKeyText));
    expect(parsedSettings.hasGeminiApiKey).toBe(true);
    expect(parsedSettings.geminiApiKeyHint).toBe("AIza...1234");

    const getSettingsText = await (
      await created.app.request("/api/v1/settings")
    ).text();
    expect(getSettingsText).not.toContain("AIzaSecretApiKeyValue1234");

    // Providers status works
    const statusRes = await created.app.request("/api/v1/providers/status");
    expect(statusRes.status).toBe(200);
    const statusJson = (await statusRes.json()) as {
      activeProvider: string;
      providers: Record<string, { available: boolean }>;
    };
    expect(statusJson.activeProvider).toBe("mock");
    expect(statusJson.providers.mock?.available).toBe(true);

    // Static asset hook serves index.html when present without touching /health or /api/*
    const publicDir = path.join(tmpDir, "public");
    mkdirSync(publicDir, { recursive: true });
    writeFileSync(
      path.join(publicDir, "index.html"),
      "<!doctype html><html><body>Translater Web</body></html>"
    );

    const rootRes = await created.app.request("/");
    expect(rootRes.status).toBe(200);
    expect(await rootRes.text()).toContain("Translater Web");
    expect((await created.app.request("/health")).status).toBe(200);
  });

  test("PATCH /api/v1/history/:id edits directly or re-translates in place and validates inputs", async () => {
    await created.app.request("/api/v1/settings", {
      method: "PATCH",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ targetLanguage: "Czech" }),
    });

    const initialRes = await created.app.request("/api/v1/translate", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        word: "grim",
        contextSentence: "The forecast looked grim.",
        contextType: "video",
      }),
    });
    expect(initialRes.status).toBe(200);
    const initial = TranslationPayloadSchema.parse(await initialRes.json());

    // Direct edit preserves id & total count and updates search index
    const directPatchRes = await created.app.request(`/api/v1/history/${initial.id}`, {
      method: "PATCH",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        word: "stern",
        directTranslation: "přísný",
        contextSentence: "A stern warning.",
      }),
    });
    expect(directPatchRes.status).toBe(200);
    const directUpdated = TranslationPayloadSchema.parse(await directPatchRes.json());
    expect(directUpdated.id).toBe(initial.id);
    expect(directUpdated.word).toBe("stern");
    expect(directUpdated.directTranslation).toBe("přísný");
    expect(directUpdated.contextSentence).toBe("A stern warning.");

    const afterDirectList = (await (
      await created.app.request("/api/v1/history?q=stern")
    ).json()) as { items: unknown[]; total: number };
    expect(afterDirectList.total).toBe(1);

    // Re-translate in place preserves id & total count
    const retranslateRes = await created.app.request(`/api/v1/history/${initial.id}`, {
      method: "PATCH",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        word: "pulled",
        contextSentence: "He pulled it off!",
        retranslate: true,
      }),
    });
    expect(retranslateRes.status).toBe(200);
    const retranslated = TranslationPayloadSchema.parse(await retranslateRes.json());
    expect(retranslated.id).toBe(initial.id);
    expect(retranslated.word).toBe("pulled");
    expect(retranslated.directTranslation).toBe("zvládl / dokázal");
    expect(retranslated.contextualExplanation).toContain("pull off");

    const totalAfterRetranslate = (await (
      await created.app.request("/api/v1/history")
    ).json()) as { items: unknown[]; total: number };
    expect(totalAfterRetranslate.total).toBe(1);

    // 404 & 400 validation checks
    expect(
      (
        await created.app.request("/api/v1/history/nonexistent", {
          method: "PATCH",
          headers: { "content-type": "application/json" },
          body: JSON.stringify({ word: "grim" }),
        })
      ).status
    ).toBe(404);

    expect(
      (
        await created.app.request(`/api/v1/history/${initial.id}`, {
          method: "PATCH",
          headers: { "content-type": "application/json" },
          body: JSON.stringify({}),
        })
      ).status
    ).toBe(400);

    expect(
      (
        await created.app.request(`/api/v1/history/${initial.id}`, {
          method: "PATCH",
          headers: { "content-type": "application/json" },
          body: JSON.stringify({ word: "   " }),
        })
      ).status
    ).toBe(400);
  });

  test("aborting translation stream rejects with AbortError, skips Ollama fallback, and does not save to history", async () => {
    const abortController = new AbortController();
    abortController.abort();

    await expect(
      created.translationService.translateStream(
        {
          word: "grim",
          contextSentence: "The forecast looked grim.",
          contextType: "video",
          sourceLang: "auto",
          targetLang: "Czech",
          forceRefresh: true,
        },
        {},
        abortController.signal
      )
    ).rejects.toMatchObject({ name: "AbortError" });

    const historyAfterAbort = created.repositories.history.list({
      limit: 50,
      offset: 0,
      q: "",
    });
    expect(historyAfterAbort.total).toBe(0);

    // Also verify Gemini abort does not fall back to Ollama
    let ollamaCalled = false;
    const customApp = createApp({
      dbPath: path.join(tmpDir, "abort-fallback.db"),
      secretsPath: path.join(tmpDir, "abort-secrets.json"),
      envGeminiApiKey: "AIzaDummyAbortKey1234",
      envProvider: null,
      publicDir: path.join(tmpDir, "public"),
      fetchFn: async (input, init) => {
        const url = String(input);
        if (url.includes("11434")) {
          ollamaCalled = true;
          throw new Error("Ollama should not be called on user abort");
        }
        if (init?.signal?.aborted) {
          throw new DOMException("Aborted", "AbortError");
        }
        return new Response(
          JSON.stringify({ models: [{ name: "models/gemini-3.5-flash" }] }),
          { status: 200, headers: { "content-type": "application/json" } }
        );
      },
    });

    try {
      customApp.repositories.settings.update({
        provider: "auto",
        fallbackToOllama: true,
        geminiModel: "gemini-3.5-flash",
      });
      const geminiAbort = new AbortController();
      geminiAbort.abort();

      await expect(
        customApp.providerRegistry.translateStream(
          customApp.repositories.settings.get(),
          {
            word: "grim",
            contextSentence: "Grim outlook.",
            contextType: "manual",
            sourceLang: "auto",
            targetLang: "Czech",
            explanationStyle: "concise",
          },
          {},
          geminiAbort.signal
        )
      ).rejects.toMatchObject({ name: "AbortError" });
      expect(ollamaCalled).toBe(false);
    } finally {
      customApp.close();
    }
  });
});
