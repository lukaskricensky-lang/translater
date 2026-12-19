import { existsSync, statSync } from "node:fs";
import path from "node:path";
import type { Database } from "bun:sqlite";
import { Hono, type Context } from "hono";
import { cors } from "hono/cors";
import { streamSSE } from "hono/streaming";
import { ZodError, type ZodTypeAny, type z } from "zod";
import { initDatabase } from "./db/database.ts";
import {
  CacheRepository,
  HistoryRepository,
  SavedWordsRepository,
  SettingsRepository,
} from "./db/repositories.ts";
import { SecretStore } from "./db/secrets.ts";
import {
  AppError,
  CreateSavedWordRequestSchema,
  ListQuerySchema,
  NotFoundError,
  TranslateRequestSchema,
  UpdateHistoryEntryRequestSchema,
  UpdateSavedWordRequestSchema,
  UpdateSettingsRequestSchema,
  ValidationError,
} from "./domain/schemas.ts";
import { buildOpenApiSpec } from "./openapi.ts";
import { GeminiProvider } from "./providers/gemini.ts";
import { MockProvider } from "./providers/mock.ts";
import { OllamaProvider } from "./providers/ollama.ts";
import { ProviderRegistry } from "./providers/registry.ts";
import type { FetchLike } from "./providers/types.ts";
import { TranslationService } from "./services/translationService.ts";

export interface AppOptions {
  dbPath?: string;
  secretsPath?: string;
  envGeminiApiKey?: string | null;
  envProvider?: string | null;
  geminiBaseUrl?: string;
  fetchFn?: FetchLike;
  publicDir?: string;
}

export interface CreatedApp {
  app: Hono;
  db: Database;
  secretStore: SecretStore;
  repositories: {
    settings: SettingsRepository;
    cache: CacheRepository;
    history: HistoryRepository;
    saved: SavedWordsRepository;
  };
  providerRegistry: ProviderRegistry;
  translationService: TranslationService;
  close: () => void;
}

async function parseJsonBody<TSchema extends ZodTypeAny>(
  c: Context,
  schema: TSchema
): Promise<z.infer<TSchema>> {
  let raw: unknown;
  try {
    raw = await c.req.json();
  } catch {
    throw new ValidationError("Request body must be valid JSON.");
  }

  const parsed = schema.safeParse(raw);
  if (!parsed.success) {
    throw new ValidationError("Validation failed", parsed.error.flatten());
  }
  return parsed.data;
}

function serializeError(err: unknown): {
  statusCode: number;
  body: { error: { code: string; message: string; details?: unknown } };
} {
  if (err instanceof AppError) {
    return {
      statusCode: err.statusCode,
      body: {
        error: {
          code: err.code,
          message: err.message,
          ...(err.details !== undefined ? { details: err.details } : {}),
        },
      },
    };
  }

  if (err instanceof ZodError) {
    return {
      statusCode: 400,
      body: {
        error: {
          code: "VALIDATION_ERROR",
          message: "Validation failed",
          details: err.flatten(),
        },
      },
    };
  }

  if (err instanceof SyntaxError) {
    return {
      statusCode: 400,
      body: {
        error: {
          code: "VALIDATION_ERROR",
          message: "Malformed JSON payload",
        },
      },
    };
  }

  return {
    statusCode: 500,
    body: {
      error: {
        code: "INTERNAL_ERROR",
        message: err instanceof Error ? err.message : "Unexpected internal error",
      },
    },
  };
}

export function createApp(options: AppOptions = {}): CreatedApp {
  const db = initDatabase(options.dbPath);
  const secretStore = new SecretStore({
    secretsPath: options.secretsPath,
    envGeminiApiKey: options.envGeminiApiKey,
  });

  const settingsRepo = new SettingsRepository(db, secretStore);
  const cacheRepo = new CacheRepository(db);
  const historyRepo = new HistoryRepository(db);
  const savedRepo = new SavedWordsRepository(db);

  const geminiProvider = new GeminiProvider({
    getApiKey: () => secretStore.getGeminiApiKey(),
    getDefaultModel: () => settingsRepo.get().geminiModel,
    baseUrl: options.geminiBaseUrl,
    fetchFn: options.fetchFn,
  });

  const ollamaProvider = new OllamaProvider({
    getBaseUrl: () => settingsRepo.get().ollamaBaseUrl,
    getDefaultModel: () => settingsRepo.get().ollamaModel,
    fetchFn: options.fetchFn,
  });

  const mockProvider = new MockProvider();

  const providerRegistry = new ProviderRegistry({
    gemini: geminiProvider,
    ollama: ollamaProvider,
    mock: mockProvider,
    envProvider: options.envProvider,
  });

  const translationService = new TranslationService(
    settingsRepo,
    cacheRepo,
    historyRepo,
    providerRegistry
  );

  const envPublicDir = process.env.TRANSLATER_PUBLIC_DIR?.trim();
  const bundledPublicDir = path.join(path.dirname(process.execPath), "public");
  const publicDir = path.resolve(
    options.publicDir ??
      (envPublicDir && envPublicDir.length > 0
        ? envPublicDir
        : existsSync(bundledPublicDir)
          ? bundledPublicDir
          : path.join(import.meta.dir, "../public"))
  );

  const app = new Hono();

  app.use(
    "*",
    cors({
      origin: "*",
      allowMethods: ["GET", "POST", "PATCH", "DELETE", "OPTIONS"],
      allowHeaders: ["Content-Type", "Authorization", "Accept"],
    })
  );

  app.onError((err, c) => {
    const { statusCode, body } = serializeError(err);
    return c.json(body, statusCode as 400 | 404 | 429 | 500 | 503);
  });

  app.get("/health", (c) => {
    const settings = settingsRepo.get();
    return c.json({
      status: "ok",
      db: "ok",
      activeProvider: providerRegistry.getActiveProviderName(settings),
      version: "0.1.0",
      timestamp: new Date().toISOString(),
    });
  });

  app.get("/api/v1/openapi.json", (c) => {
    return c.json(buildOpenApiSpec());
  });

  app.get("/api/v1/providers/status", async (c) => {
    const settings = settingsRepo.get();
    const status = await providerRegistry.getStatus(settings, c.req.raw.signal);
    return c.json(status);
  });

  app.get("/api/v1/providers/gemini/models", async (c) => {
    const models = await geminiProvider.listModels(c.req.raw.signal);
    return c.json({ provider: "gemini", models });
  });

  app.get("/api/v1/providers/ollama/models", async (c) => {
    const models = await ollamaProvider.listModels(c.req.raw.signal);
    return c.json({ provider: "ollama", models });
  });

  app.post("/api/v1/translate", async (c) => {
    const input = await parseJsonBody(c, TranslateRequestSchema);
    const payload = await translationService.translate(input, c.req.raw.signal);
    return c.json(payload, 200);
  });

  app.post("/api/v1/translate/stream", async (c) => {
    const input = await parseJsonBody(c, TranslateRequestSchema);

    return streamSSE(c, async (stream) => {
      const abortController = new AbortController();
      const onRequestAbort = () => abortController.abort();

      if (c.req.raw.signal.aborted) {
        abortController.abort();
      } else {
        c.req.raw.signal.addEventListener("abort", onRequestAbort, { once: true });
      }
      stream.onAbort(() => {
        abortController.abort();
      });

      let writeChain: Promise<void> = Promise.resolve();

      const enqueueSse = (event: string, payload: unknown): void => {
        if (abortController.signal.aborted) return;
        const serialized = JSON.stringify(payload);
        writeChain = writeChain.then(() =>
          stream.writeSSE({
            event,
            data: serialized,
          })
        );
      };

      try {
        const result = await translationService.translateStream(
          input,
          {
            onMeta: (meta) => enqueueSse("meta", meta),
            onTranslation: (header) => enqueueSse("translation", header),
            onExplanationDelta: (delta) =>
              enqueueSse("explanation_delta", { delta }),
          },
          abortController.signal
        );

        await writeChain;
        if (abortController.signal.aborted) {
          return;
        }
        await stream.writeSSE({
          event: "done",
          data: JSON.stringify(result),
        });
      } catch (err) {
        await writeChain.catch(() => undefined);
        if (
          abortController.signal.aborted ||
          (err instanceof Error && err.name === "AbortError")
        ) {
          return;
        }
        const { statusCode, body } = serializeError(err);
        await stream.writeSSE({
          event: "error",
          data: JSON.stringify({
            statusCode,
            ...body,
          }),
        });
      } finally {
        c.req.raw.signal.removeEventListener("abort", onRequestAbort);
      }
    });
  });

  app.get("/api/v1/history", (c) => {
    const parsed = ListQuerySchema.safeParse(c.req.query());
    if (!parsed.success) {
      throw new ValidationError("Invalid query parameters", parsed.error.flatten());
    }
    return c.json(historyRepo.list(parsed.data));
  });

  app.patch("/api/v1/history/:id", async (c) => {
    const id = c.req.param("id");
    const patch = await parseJsonBody(c, UpdateHistoryEntryRequestSchema);
    const updated = patch.retranslate
      ? await translationService.retranslateHistoryEntry(
          id,
          { word: patch.word, contextSentence: patch.contextSentence },
          c.req.raw.signal
        )
      : historyRepo.update(id, patch);

    if (!updated) {
      throw new NotFoundError(`History entry '${id}' not found.`);
    }
    return c.json(updated, 200);
  });

  app.delete("/api/v1/history/:id", (c) => {
    const id = c.req.param("id");
    const deleted = historyRepo.deleteById(id);
    if (!deleted) {
      throw new NotFoundError(`History entry '${id}' not found.`);
    }
    return c.json({ deleted: true, id });
  });

  app.delete("/api/v1/history", (c) => {
    const deleted = historyRepo.deleteAll();
    return c.json({ deleted });
  });

  app.get("/api/v1/saved", (c) => {
    const parsed = ListQuerySchema.safeParse(c.req.query());
    if (!parsed.success) {
      throw new ValidationError("Invalid query parameters", parsed.error.flatten());
    }
    return c.json(savedRepo.list(parsed.data));
  });

  app.post("/api/v1/saved", async (c) => {
    const input = await parseJsonBody(c, CreateSavedWordRequestSchema);
    const settings = settingsRepo.get();
    const saved = savedRepo.create({
      ...input,
      targetLang: input.targetLang ?? settings.targetLanguage,
    });
    return c.json(saved, 201);
  });

  app.patch("/api/v1/saved/:id", async (c) => {
    const id = c.req.param("id");
    const patch = await parseJsonBody(c, UpdateSavedWordRequestSchema);
    const updated = savedRepo.update(id, patch);
    if (!updated) {
      throw new NotFoundError(`Saved word '${id}' not found.`);
    }
    return c.json(updated);
  });

  app.delete("/api/v1/saved/:id", (c) => {
    const id = c.req.param("id");
    const deleted = savedRepo.deleteById(id);
    if (!deleted) {
      throw new NotFoundError(`Saved word '${id}' not found.`);
    }
    return c.json({ deleted: true, id });
  });

  app.get("/api/v1/settings", (c) => {
    return c.json(settingsRepo.get());
  });

  app.patch("/api/v1/settings", async (c) => {
    const patch = await parseJsonBody(c, UpdateSettingsRequestSchema);
    const updated = settingsRepo.update(patch);
    return c.json(updated);
  });

  // Static asset hook for Phase 3 web client (only active if public/index.html exists)
  app.get("*", (c) => {
    const reqPath = c.req.path;
    if (reqPath === "/health" || reqPath === "/api" || reqPath.startsWith("/api/")) {
      return c.notFound();
    }

    const indexHtmlPath = path.join(publicDir, "index.html");
    if (!existsSync(indexHtmlPath)) {
      return c.notFound();
    }

    const relative = reqPath.replace(/^\/+/, "");
    const candidate = relative
      ? path.resolve(publicDir, relative)
      : indexHtmlPath;

    if (
      candidate !== publicDir &&
      !candidate.startsWith(`${publicDir}${path.sep}`)
    ) {
      return c.notFound();
    }

    if (existsSync(candidate)) {
      try {
        if (statSync(candidate).isFile()) {
          return new Response(Bun.file(candidate));
        }
      } catch {
        // Fall through to SPA index fallback
      }
    }

    return new Response(Bun.file(indexHtmlPath));
  });

  return {
    app,
    db,
    secretStore,
    repositories: {
      settings: settingsRepo,
      cache: cacheRepo,
      history: historyRepo,
      saved: savedRepo,
    },
    providerRegistry,
    translationService,
    close: () => {
      db.close(false);
    },
  };
}
