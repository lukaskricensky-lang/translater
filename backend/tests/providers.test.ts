import { afterAll, beforeAll, describe, expect, test } from "bun:test";
import {
  type AppSettings,
  ProviderUnavailableError,
  RateLimitError,
} from "../src/domain/schemas.ts";
import { GeminiProvider } from "../src/providers/gemini.ts";
import { MockProvider } from "../src/providers/mock.ts";
import { OllamaProvider } from "../src/providers/ollama.ts";
import { ProviderRegistry } from "../src/providers/registry.ts";

function makeBaseSettings(overrides: Partial<AppSettings> = {}): AppSettings {
  return {
    onboardingCompleted: true,
    targetLanguage: "Czech",
    sourceLanguage: "auto",
    provider: "auto",
    geminiModel: "auto-flash",
    ollamaModel: "auto",
    ollamaBaseUrl: "http://127.0.0.1:11434",
    fallbackToOllama: true,
    explanationStyle: "concise",
    shortcut: "Option+Space",
    boardSide: "right",
    hasGeminiApiKey: false,
    geminiApiKeyHint: null,
    updatedAt: new Date().toISOString(),
    ...overrides,
  };
}

describe("Translation Providers & Registry", () => {
  let geminiServer: ReturnType<typeof Bun.serve>;
  let ollamaServer: ReturnType<typeof Bun.serve>;
  let geminiMode: "normal" | "fallback404" | "rateLimitAll" | "unauthorized" = "normal";
  let lastOllamaBody: Record<string, unknown> | null = null;

  beforeAll(() => {
    geminiServer = Bun.serve({
      port: 0,
      fetch(req) {
        const url = new URL(req.url);
        const key = url.searchParams.get("key");

        if (geminiMode === "unauthorized" || key === "bad-key") {
          return Response.json({ error: { message: "API key invalid" } }, { status: 401 });
        }

        if (url.pathname === "/v1beta/models" && req.method === "GET") {
          return Response.json({
            models: [
              {
                name: "models/embedding-001",
                displayName: "Embedding 001",
                supportedGenerationMethods: ["embedContent"],
              },
              {
                name: "models/gemini-2.5-flash",
                displayName: "Gemini 2.5 Flash",
                supportedGenerationMethods: ["generateContent"],
              },
              {
                name: "models/gemini-3.6-flash",
                displayName: "Gemini 3.6 Flash",
                supportedGenerationMethods: ["generateContent"],
              },
            ],
          });
        }

        if (url.pathname.includes(":streamGenerateContent") && req.method === "POST") {
          if (geminiMode === "rateLimitAll") {
            return new Response(JSON.stringify({ error: { message: "Quota" } }), {
              status: 429,
              headers: { "retry-after": "15", "content-type": "application/json" },
            });
          }

          if (
            geminiMode === "fallback404" &&
            url.pathname.includes("gemini-3.6-flash")
          ) {
            return Response.json({ error: { message: "Not found" } }, { status: 404 });
          }

          const modelMatch = url.pathname.match(/models\/([^:]+):streamGenerateContent/);
          const modelUsed = modelMatch?.[1] ?? "unknown";

          const chunks = [
            `DIRECT: zvládl (${modelUsed})\nLEMMA: pull off\nPOS: phrasal verb\nSOURCE_LANG: English\n`,
            `PRONUNCIATION: /pʊld/\nLITERAL_VS_CONTEXTUAL: Literally 'táhl'; means succeeded.\nGRAMMAR: Past simple.\nEXPLANATION: `,
            `Zde 'pulled' patří `,
            `k frázovému slovesu 'pull off'.`,
          ];

          const encoder = new TextEncoder();
          const stream = new ReadableStream({
            start(controller) {
              for (const text of chunks) {
                const payload = JSON.stringify({
                  candidates: [{ content: { parts: [{ text }] } }],
                });
                controller.enqueue(encoder.encode(`data: ${payload}\n\n`));
              }
              controller.enqueue(encoder.encode("data: [DONE]\n\n"));
              controller.close();
            },
          });

          return new Response(stream, {
            headers: { "content-type": "text/event-stream" },
          });
        }

        return new Response("Not Found", { status: 404 });
      },
    });

    ollamaServer = Bun.serve({
      port: 0,
      async fetch(req) {
        const url = new URL(req.url);

        if (url.pathname === "/api/tags" && req.method === "GET") {
          return Response.json({
            models: [
              { name: "nomic-embed-text:latest" },
              { name: "qwen3.5:9b" },
              { name: "llama3.2:latest" },
            ],
          });
        }

        if (url.pathname === "/api/chat" && req.method === "POST") {
          lastOllamaBody = (await req.json()) as Record<string, unknown>;
          const model = String(lastOllamaBody.model ?? "qwen3.5:9b");

          const ndjsonLines = [
            {
              model,
              message: {
                role: "assistant",
                content:
                  "DIRECT: zvládl (ollama)\nLEMMA: pull off\nPOS: phrasal verb\nSOURCE_LANG: English\nPRONUNCIATION: /pʊld/\nLITERAL_VS_CONTEXTUAL: Literally pulled; here means succeeded.\nGRAMMAR: Past simple\nEXPLANATION: ",
              },
              done: false,
            },
            {
              model,
              message: { role: "assistant", content: "Lokální model vysvětluje " },
              done: false,
            },
            {
              model,
              message: { role: "assistant", content: "frázové sloveso pull off." },
              done: true,
            },
          ];

          const encoder = new TextEncoder();
          const stream = new ReadableStream({
            start(controller) {
              for (const obj of ndjsonLines) {
                controller.enqueue(encoder.encode(`${JSON.stringify(obj)}\n`));
              }
              controller.close();
            },
          });

          return new Response(stream, {
            headers: { "content-type": "application/x-ndjson" },
          });
        }

        return new Response("Not Found", { status: 404 });
      },
    });
  });

  afterAll(() => {
    geminiServer.stop(true);
    ollamaServer.stop(true);
  });

  test("GeminiProvider discovers models, picks preferred auto-flash model, streams SSE, and handles 404/429/auth", async () => {
    geminiMode = "normal";
    const gemini = new GeminiProvider({
      getApiKey: () => "AIzaTestKey123456",
      baseUrl: `http://127.0.0.1:${geminiServer.port}/v1beta`,
    });

    const models = await gemini.listModels();
    expect(models.map((m) => m.id)).toEqual([
      "gemini-2.5-flash",
      "gemini-3.6-flash",
    ]);

    const seenEvents: string[] = [];
    const res = await gemini.translateStream(
      {
        word: "pulled",
        contextSentence: "He pulled it off!",
        contextType: "video",
        sourceLang: "auto",
        targetLang: "Czech",
        explanationStyle: "concise",
      },
      {
        onMeta: (m) => seenEvents.push(`meta:${m.model}`),
        onTranslationReady: (h) => seenEvents.push(`trans:${h.directTranslation}`),
        onExplanationDelta: (d) => seenEvents.push(`delta:${d}`),
      }
    );

    expect(res.model).toBe("gemini-3.6-flash");
    expect(res.directTranslation).toBe("zvládl (gemini-3.6-flash)");
    expect(res.contextualExplanation).toBe(
      "Zde 'pulled' patří k frázovému slovesu 'pull off'."
    );
    expect(seenEvents[0]).toBe("meta:gemini-3.6-flash");
    expect(seenEvents[1]).toBe("trans:zvládl (gemini-3.6-flash)");
    expect(seenEvents.slice(2)).toEqual([
      "delta:Zde 'pulled' patří ",
      "delta:k frázovému slovesu 'pull off'.",
    ]);

    // 404 on preferred model falls back to gemini-2.5-flash
    geminiMode = "fallback404";
    const fallbackRes = await gemini.translate({
      word: "pulled",
      contextSentence: "He pulled it off!",
      contextType: "video",
      sourceLang: "auto",
      targetLang: "Czech",
      explanationStyle: "concise",
    });
    expect(fallbackRes.model).toBe("gemini-2.5-flash");

    // 429 on all candidates throws RateLimitError
    geminiMode = "rateLimitAll";
    await expect(
      gemini.translate({
        word: "pulled",
        contextSentence: "He pulled it off!",
        contextType: "video",
        sourceLang: "auto",
        targetLang: "Czech",
        explanationStyle: "concise",
      })
    ).rejects.toBeInstanceOf(RateLimitError);

    // 401 throws ProviderUnavailableError without leaking key
    geminiMode = "unauthorized";
    const badGemini = new GeminiProvider({
      getApiKey: () => "AIzaSuperSecretNeverLeak999",
      baseUrl: `http://127.0.0.1:${geminiServer.port}/v1beta`,
    });
    try {
      await badGemini.listModels();
      throw new Error("Expected unauthorized error");
    } catch (err) {
      expect(err).toBeInstanceOf(ProviderUnavailableError);
      expect((err as Error).message).not.toContain("AIzaSuperSecretNeverLeak999");
    } finally {
      geminiMode = "normal";
    }
  });

  test("OllamaProvider auto-selects non-embedding chat model, sends think: false, and streams NDJSON", async () => {
    const ollama = new OllamaProvider({
      getBaseUrl: () => `http://127.0.0.1:${ollamaServer.port}`,
      getDefaultModel: () => "auto",
    });

    const models = await ollama.listModels();
    expect(models.map((m) => m.id)).toContain("qwen3.5:9b");

    const deltas: string[] = [];
    const res = await ollama.translateStream(
      {
        word: "pulled",
        contextSentence: "He pulled it off!",
        contextType: "video",
        sourceLang: "auto",
        targetLang: "Czech",
        explanationStyle: "concise",
      },
      {
        onExplanationDelta: (d) => deltas.push(d),
      }
    );

    expect(res.provider).toBe("ollama");
    expect(res.model).toBe("qwen3.5:9b");
    expect(lastOllamaBody).not.toBeNull();
    expect(lastOllamaBody?.think).toBe(false);
    expect(lastOllamaBody?.stream).toBe(true);
    expect(deltas).toEqual([
      "Lokální model vysvětluje ",
      "frázové sloveso pull off.",
    ]);
  });

  test("MockProvider handles idiomatic phrasal verbs and multiple target languages", async () => {
    const mock = new MockProvider();
    const res = await mock.translate({
      word: "pulled",
      contextSentence: "I can't believe he pulled it off at the last minute!",
      contextType: "video",
      sourceLang: "auto",
      targetLang: "Czech",
      explanationStyle: "concise",
    });

    expect(res.provider).toBe("mock");
    expect(res.lemma).toBe("pull off");
    expect(res.partOfSpeech).toBe("phrasal verb");
    expect(res.directTranslation).toBe("zvládl / dokázal");
    expect(res.literalVsContextual).toContain("pull it off");

    const genericSpanish = await mock.translate({
      word: "serendipity",
      contextSentence: "It was pure serendipity.",
      contextType: "browser",
      sourceLang: "auto",
      targetLang: "Spanish",
      explanationStyle: "detailed",
    });
    expect(genericSpanish.directTranslation).toContain("traducción al español");
    expect(genericSpanish.contextualExplanation).toContain("browser");
  });

  test("ProviderRegistry resolves auto provider, falls back from Gemini 429 to Ollama, and surfaces clear errors", async () => {
    geminiMode = "rateLimitAll";
    const gemini = new GeminiProvider({
      getApiKey: () => "AIzaValidLookingKey1234",
      baseUrl: `http://127.0.0.1:${geminiServer.port}/v1beta`,
    });
    const ollama = new OllamaProvider({
      getBaseUrl: () => `http://127.0.0.1:${ollamaServer.port}`,
    });
    const mock = new MockProvider();

    const registry = new ProviderRegistry({
      gemini,
      ollama,
      mock,
      envProvider: null,
    });

    const input = {
      word: "pulled",
      contextSentence: "He pulled it off!",
      contextType: "video" as const,
      sourceLang: "auto",
      targetLang: "Czech",
      explanationStyle: "concise" as const,
    };

    // Fallback enabled -> transparently uses Ollama
    const fallbackRes = await registry.translate(
      makeBaseSettings({ hasGeminiApiKey: true, fallbackToOllama: true }),
      input
    );
    expect(fallbackRes.provider).toBe("ollama");
    expect(fallbackRes.model).toBe("qwen3.5:9b");

    // Fallback disabled -> surfaces RateLimitError
    await expect(
      registry.translate(
        makeBaseSettings({ hasGeminiApiKey: true, fallbackToOllama: false }),
        input
      )
    ).rejects.toBeInstanceOf(RateLimitError);

    // No Gemini key + unreachable Ollama -> descriptive ProviderUnavailableError
    const unreachableOllama = new OllamaProvider({
      getBaseUrl: () => "http://127.0.0.1:1",
      fetchFn: () => Promise.reject(new Error("ECONNREFUSED")),
    });
    const noProviderRegistry = new ProviderRegistry({
      gemini,
      ollama: unreachableOllama,
      mock,
      envProvider: null,
    });

    await expect(
      noProviderRegistry.translate(
        makeBaseSettings({ hasGeminiApiKey: false }),
        input
      )
    ).rejects.toBeInstanceOf(ProviderUnavailableError);

    // envProvider="mock" overrides settings
    const envMockRegistry = new ProviderRegistry({
      gemini,
      ollama: unreachableOllama,
      mock,
      envProvider: "mock",
    });
    const mockRes = await envMockRegistry.translate(
      makeBaseSettings({ provider: "gemini", hasGeminiApiKey: false }),
      input
    );
    expect(mockRes.provider).toBe("mock");

    geminiMode = "normal";
  });
});
