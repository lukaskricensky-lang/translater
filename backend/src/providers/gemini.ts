import {
  ProviderUnavailableError,
  RateLimitError,
} from "../domain/schemas.ts";
import { buildTranslationPrompt } from "../services/prompt.ts";
import { TaggedStreamParser } from "../services/streamParser.ts";
import type {
  FetchLike,
  ProviderHealth,
  ProviderModelInfo,
  ProviderStreamCallbacks,
  ProviderTranslateInput,
  ProviderTranslateResult,
  TranslationProvider,
} from "./types.ts";

export const PREFERRED_GEMINI_MODELS = [
  "gemini-3.8-flash",
  "gemini-3.6-flash",
  "gemini-3.5-flash-lite",
  "gemini-3.1-flash-lite",
  "gemini-2.5-flash",
  "gemini-2.5-flash-lite",
  "gemini-2.0-flash",
  "gemini-4-hydrogen",
] as const;

export interface GeminiProviderOptions {
  getApiKey: () => string | null;
  getDefaultModel?: () => string;
  baseUrl?: string;
  fetchFn?: FetchLike;
  modelsCacheTtlMs?: number;
}

interface GeminiModelsResponse {
  models?: Array<{
    name?: string;
    displayName?: string;
    supportedGenerationMethods?: string[];
  }>;
}

interface GeminiStreamChunk {
  candidates?: Array<{
    content?: {
      parts?: Array<{
        text?: string;
      }>;
    };
  }>;
}

function isAbortError(err: unknown, signal?: AbortSignal): boolean {
  return Boolean(
    signal?.aborted || (err instanceof Error && err.name === "AbortError")
  );
}

function parseRetryAfter(response: Response): number | undefined {
  const header = response.headers.get("retry-after");
  if (!header) return undefined;
  const parsed = Number(header);
  return Number.isFinite(parsed) && parsed > 0 ? parsed : undefined;
}

function fingerprintKey(apiKey: string, baseUrl: string): string {
  return new Bun.CryptoHasher("sha256")
    .update(`${baseUrl}|${apiKey}`)
    .digest("hex");
}

export class GeminiProvider implements TranslationProvider {
  public readonly name = "gemini" as const;

  private readonly getApiKey: () => string | null;
  private readonly getDefaultModel: () => string;
  private readonly baseUrl: string;
  private readonly fetchFn: FetchLike;
  private readonly modelsCacheTtlMs: number;

  private cachedModels: {
    keyHash: string;
    expiresAt: number;
    models: ProviderModelInfo[];
  } | null = null;

  constructor(options: GeminiProviderOptions) {
    this.getApiKey = options.getApiKey;
    this.getDefaultModel = options.getDefaultModel ?? (() => "auto-flash");
    this.baseUrl = (
      options.baseUrl ?? "https://generativelanguage.googleapis.com/v1beta"
    ).replace(/\/+$/, "");
    this.fetchFn = options.fetchFn ?? ((input, init) => fetch(input, init));
    this.modelsCacheTtlMs = options.modelsCacheTtlMs ?? 60_000;
  }

  private requireApiKey(): string {
    const apiKey = this.getApiKey()?.trim();
    if (!apiKey) {
      throw new ProviderUnavailableError(
        "Gemini API key is not configured. Add a free Google AI Studio key in Settings or enable Ollama."
      );
    }
    return apiKey;
  }

  async listModels(signal?: AbortSignal): Promise<ProviderModelInfo[]> {
    const apiKey = this.requireApiKey();
    const keyHash = fingerprintKey(apiKey, this.baseUrl);
    const now = Date.now();

    if (
      this.cachedModels &&
      this.cachedModels.keyHash === keyHash &&
      this.cachedModels.expiresAt > now
    ) {
      return this.cachedModels.models;
    }

    if (signal?.aborted) {
      throw new DOMException("Aborted", "AbortError");
    }

    const url = `${this.baseUrl}/models?key=${encodeURIComponent(apiKey)}&pageSize=100`;
    let response: Response;
    try {
      response = await this.fetchFn(url, {
        method: "GET",
        signal,
      });
    } catch (error) {
      if (isAbortError(error, signal)) {
        throw error;
      }
      throw new ProviderUnavailableError(
        `Unable to reach Gemini API: ${error instanceof Error ? error.message : "network error"}`
      );
    }

    if (response.status === 401 || response.status === 403) {
      throw new ProviderUnavailableError(
        "Gemini API key was rejected as unauthorized."
      );
    }
    if (response.status === 429) {
      throw new RateLimitError(
        "Gemini API rate limit exceeded while listing models.",
        parseRetryAfter(response)
      );
    }
    if (!response.ok) {
      throw new ProviderUnavailableError(
        `Gemini models endpoint returned HTTP ${response.status}.`
      );
    }

    const data = (await response.json()) as GeminiModelsResponse;
    const rawModels = Array.isArray(data.models) ? data.models : [];
    const preferredSet = new Set<string>(PREFERRED_GEMINI_MODELS);

    const models: ProviderModelInfo[] = [];
    for (const item of rawModels) {
      if (!item.name) continue;
      if (
        Array.isArray(item.supportedGenerationMethods) &&
        !item.supportedGenerationMethods.includes("generateContent")
      ) {
        continue;
      }

      const id = item.name.replace(/^models\//, "").trim();
      if (!id) continue;

      models.push({
        id,
        displayName: item.displayName?.trim() || id,
        recommended: preferredSet.has(id),
      });
    }

    this.cachedModels = {
      keyHash,
      expiresAt: now + this.modelsCacheTtlMs,
      models,
    };

    return models;
  }

  private async resolveCandidateModels(
    requestedModel: string,
    signal?: AbortSignal
  ): Promise<string[]> {
    const normalized = requestedModel.trim();
    if (normalized && normalized !== "auto-flash" && normalized !== "auto") {
      return [normalized];
    }

    let availableModels: ProviderModelInfo[] = [];
    try {
      availableModels = await this.listModels(signal);
    } catch (error) {
      if (isAbortError(error, signal)) {
        throw error;
      }
      if (error instanceof RateLimitError) {
        throw error;
      }
      if (
        error instanceof ProviderUnavailableError &&
        error.message.toLowerCase().includes("unauthorized")
      ) {
        throw error;
      }
      // Fall back to static preference list if discovery endpoint had transient/404 issue
      return [...PREFERRED_GEMINI_MODELS];
    }

    if (availableModels.length === 0) {
      return [...PREFERRED_GEMINI_MODELS];
    }

    const availableIds = new Set(availableModels.map((m) => m.id));
    const ordered: string[] = [];

    for (const preferred of PREFERRED_GEMINI_MODELS) {
      if (availableIds.has(preferred)) {
        ordered.push(preferred);
      }
    }

    for (const model of availableModels) {
      const lower = model.id.toLowerCase();
      if (
        (lower.includes("flash") || lower.includes("hydrogen")) &&
        !ordered.includes(model.id)
      ) {
        ordered.push(model.id);
      }
    }

    return ordered.length > 0 ? ordered : [...PREFERRED_GEMINI_MODELS];
  }

  async translate(
    input: ProviderTranslateInput,
    signal?: AbortSignal
  ): Promise<ProviderTranslateResult> {
    return this.translateStream(input, {}, signal);
  }

  async translateStream(
    input: ProviderTranslateInput,
    callbacks: ProviderStreamCallbacks,
    signal?: AbortSignal
  ): Promise<ProviderTranslateResult> {
    const apiKey = this.requireApiKey();
    const requestedModel = input.modelOverride?.trim() || this.getDefaultModel();
    const candidates = await this.resolveCandidateModels(requestedModel, signal);
    const { systemPrompt, userPrompt } = buildTranslationPrompt({
      word: input.word,
      contextSentence: input.contextSentence,
      contextType: input.contextType,
      sourceLang: input.sourceLang,
      targetLang: input.targetLang,
      explanationStyle: input.explanationStyle,
    });

    let lastError: Error | null = null;

    for (let i = 0; i < candidates.length; i++) {
      if (signal?.aborted) {
        throw new DOMException("Aborted", "AbortError");
      }
      const model = candidates[i]!;
      const hasMoreCandidates = i < candidates.length - 1;
      const endpoint = `${this.baseUrl}/models/${encodeURIComponent(
        model
      )}:streamGenerateContent?alt=sse&key=${encodeURIComponent(apiKey)}`;

      let response: Response;
      try {
        response = await this.fetchFn(endpoint, {
          method: "POST",
          headers: {
            "content-type": "application/json",
          },
          body: JSON.stringify({
            systemInstruction: {
              parts: [{ text: systemPrompt }],
            },
            contents: [
              {
                role: "user",
                parts: [{ text: userPrompt }],
              },
            ],
            generationConfig: {
              temperature: 0.2,
            },
          }),
          signal,
        });
      } catch (error) {
        if (isAbortError(error, signal)) {
          throw error;
        }
        throw new ProviderUnavailableError(
          `Failed to connect to Gemini API: ${
            error instanceof Error ? error.message : "network error"
          }`
        );
      }

      if (response.status === 401 || response.status === 403) {
        throw new ProviderUnavailableError(
          "Gemini API key was rejected as unauthorized."
        );
      }

      if (response.status === 404) {
        lastError = new ProviderUnavailableError(
          `Gemini model '${model}' was not found.`
        );
        if (hasMoreCandidates) continue;
        throw lastError;
      }

      if (response.status === 429) {
        const retryAfter = parseRetryAfter(response);
        lastError = new RateLimitError(
          `Gemini model '${model}' rate limit exceeded.`,
          retryAfter
        );
        if (hasMoreCandidates) continue;
        throw lastError;
      }

      if (!response.ok) {
        throw new ProviderUnavailableError(
          `Gemini API request failed with HTTP ${response.status}.`
        );
      }

      if (!response.body) {
        throw new ProviderUnavailableError(
          "Gemini API returned an empty response stream."
        );
      }

      callbacks.onMeta?.({
        provider: "gemini",
        model,
        cached: false,
      });

      const parser = new TaggedStreamParser({
        onTranslationReady: (header) => {
          callbacks.onTranslationReady?.({
            ...header,
            provider: "gemini",
            model,
          });
        },
        onExplanationDelta: (delta) => {
          callbacks.onExplanationDelta?.(delta);
        },
      });

      const reader = response.body.getReader();
      const decoder = new TextDecoder();
      let sseBuffer = "";

      const processSseLine = (rawLine: string): void => {
        const line = rawLine.endsWith("\r") ? rawLine.slice(0, -1) : rawLine;
        if (!line.startsWith("data:")) return;
        const jsonStr = line.slice(5).trim();
        if (!jsonStr || jsonStr === "[DONE]") return;

        let parsedChunk: GeminiStreamChunk;
        try {
          parsedChunk = JSON.parse(jsonStr) as GeminiStreamChunk;
        } catch {
          return;
        }

        const parts = parsedChunk.candidates?.[0]?.content?.parts;
        if (!Array.isArray(parts)) return;

        for (const part of parts) {
          if (typeof part.text === "string" && part.text.length > 0) {
            parser.push(part.text);
          }
        }
      };

      try {
        while (true) {
          if (signal?.aborted) {
            await reader.cancel().catch(() => undefined);
            throw new DOMException("Aborted", "AbortError");
          }
          const { value, done } = await reader.read();
          if (done) break;
          if (signal?.aborted) {
            await reader.cancel().catch(() => undefined);
            throw new DOMException("Aborted", "AbortError");
          }
          sseBuffer += decoder.decode(value, { stream: true });

          let nlIdx: number;
          while ((nlIdx = sseBuffer.indexOf("\n")) !== -1) {
            const line = sseBuffer.slice(0, nlIdx);
            sseBuffer = sseBuffer.slice(nlIdx + 1);
            processSseLine(line);
          }
        }
      } catch (error) {
        await reader.cancel().catch(() => undefined);
        throw error;
      }

      if (signal?.aborted) {
        throw new DOMException("Aborted", "AbortError");
      }

      sseBuffer += decoder.decode();
      if (sseBuffer.length > 0) {
        for (const line of sseBuffer.split("\n")) {
          processSseLine(line);
        }
      }

      const fields = parser.finalize({
        word: input.word,
        sourceLang: input.sourceLang,
        targetLang: input.targetLang,
      });

      return {
        ...fields,
        provider: "gemini",
        model,
      };
    }

    throw (
      lastError ??
      new ProviderUnavailableError("No suitable Gemini Flash model is available.")
    );
  }

  async healthCheck(signal?: AbortSignal): Promise<ProviderHealth> {
    const apiKey = this.getApiKey()?.trim();
    if (!apiKey) {
      return {
        provider: "gemini",
        available: false,
        configured: false,
        activeModel: null,
        reason: "No Gemini API key configured",
      };
    }

    try {
      const models = await this.listModels(signal);
      const candidates = await this.resolveCandidateModels(
        this.getDefaultModel(),
        signal
      );
      return {
        provider: "gemini",
        available: true,
        configured: true,
        activeModel: candidates[0] ?? models[0]?.id ?? null,
        models,
      };
    } catch (error) {
      return {
        provider: "gemini",
        available: false,
        configured: true,
        activeModel: null,
        reason: error instanceof Error ? error.message : "Gemini check failed",
      };
    }
  }
}
