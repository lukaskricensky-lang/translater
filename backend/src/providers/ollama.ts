import { ProviderUnavailableError } from "../domain/schemas.ts";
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

export interface OllamaProviderOptions {
  getBaseUrl?: () => string;
  getDefaultModel?: () => string;
  fetchFn?: FetchLike;
}

interface OllamaTagsResponse {
  models?: Array<{
    name?: string;
    model?: string;
  }>;
}

interface OllamaChatChunk {
  model?: string;
  message?: {
    role?: string;
    content?: string;
  };
  response?: string;
  done?: boolean;
  error?: string;
}

const PREFERRED_OLLAMA_PREFIXES = [
  "qwen3.5",
  "qwen3",
  "qwen2.5",
  "qwen",
  "llama3",
  "gemma3",
  "gemma2",
  "gemma",
  "mistral",
  "phi",
  "deepseek",
];

function isAbortError(err: unknown, signal?: AbortSignal): boolean {
  return Boolean(
    signal?.aborted || (err instanceof Error && err.name === "AbortError")
  );
}

function isEmbeddingModel(modelName: string): boolean {
  const lower = modelName.toLowerCase();
  return (
    lower.includes("embed") ||
    lower.includes("bge-") ||
    lower.includes("all-minilm")
  );
}

export class OllamaProvider implements TranslationProvider {
  public readonly name = "ollama" as const;

  private readonly getBaseUrl: () => string;
  private readonly getDefaultModel: () => string;
  private readonly fetchFn: FetchLike;

  constructor(options: OllamaProviderOptions = {}) {
    this.getBaseUrl = options.getBaseUrl ?? (() => "http://127.0.0.1:11434");
    this.getDefaultModel = options.getDefaultModel ?? (() => "auto");
    this.fetchFn = options.fetchFn ?? ((input, init) => fetch(input, init));
  }

  private normalizedBaseUrl(): string {
    return this.getBaseUrl().trim().replace(/\/+$/, "");
  }

  async listModels(signal?: AbortSignal): Promise<ProviderModelInfo[]> {
    if (signal?.aborted) {
      throw new DOMException("Aborted", "AbortError");
    }
    const baseUrl = this.normalizedBaseUrl();
    let response: Response;
    try {
      response = await this.fetchFn(`${baseUrl}/api/tags`, {
        method: "GET",
        signal,
      });
    } catch (error) {
      if (isAbortError(error, signal)) {
        throw error;
      }
      throw new ProviderUnavailableError(
        `Ollama is unreachable at ${baseUrl}: ${
          error instanceof Error ? error.message : "connection failed"
        }`
      );
    }

    if (!response.ok) {
      throw new ProviderUnavailableError(
        `Ollama /api/tags returned HTTP ${response.status}.`
      );
    }

    const data = (await response.json()) as OllamaTagsResponse;
    const rawModels = Array.isArray(data.models) ? data.models : [];

    const models: ProviderModelInfo[] = [];
    for (const item of rawModels) {
      const id = (item.name ?? item.model ?? "").trim();
      if (!id) continue;
      models.push({
        id,
        displayName: id,
        recommended: !isEmbeddingModel(id) && id.toLowerCase().startsWith("qwen3.5"),
      });
    }

    return models;
  }

  private selectAutoModel(models: ProviderModelInfo[]): string {
    if (models.length === 0) {
      throw new ProviderUnavailableError(
        "Ollama is running, but no models are installed. Pull a model such as 'ollama pull qwen3.5:9b'."
      );
    }

    const chatModels = models.filter((m) => !isEmbeddingModel(m.id));
    const pool = chatModels.length > 0 ? chatModels : models;

    for (const prefix of PREFERRED_OLLAMA_PREFIXES) {
      const match = pool.find((m) => m.id.toLowerCase().includes(prefix));
      if (match) return match.id;
    }

    return pool[0]!.id;
  }

  private async resolveModel(
    requestedModel: string,
    signal?: AbortSignal
  ): Promise<string> {
    const trimmed = requestedModel.trim();
    if (trimmed && trimmed !== "auto") {
      return trimmed;
    }
    const models = await this.listModels(signal);
    return this.selectAutoModel(models);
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
    if (signal?.aborted) {
      throw new DOMException("Aborted", "AbortError");
    }
    const baseUrl = this.normalizedBaseUrl();
    const requestedModel = input.modelOverride?.trim() || this.getDefaultModel();
    const model = await this.resolveModel(requestedModel, signal);

    const { systemPrompt, userPrompt } = buildTranslationPrompt({
      word: input.word,
      contextSentence: input.contextSentence,
      contextType: input.contextType,
      sourceLang: input.sourceLang,
      targetLang: input.targetLang,
      explanationStyle: input.explanationStyle,
    });

    let response: Response;
    try {
      response = await this.fetchFn(`${baseUrl}/api/chat`, {
        method: "POST",
        headers: {
          "content-type": "application/json",
        },
        body: JSON.stringify({
          model,
          stream: true,
          think: false,
          messages: [
            { role: "system", content: systemPrompt },
            { role: "user", content: userPrompt },
          ],
          options: {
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
        `Ollama is unreachable at ${baseUrl}: ${
          error instanceof Error ? error.message : "connection failed"
        }`
      );
    }

    if (!response.ok) {
      throw new ProviderUnavailableError(
        `Ollama /api/chat failed with HTTP ${response.status} for model '${model}'.`
      );
    }

    if (!response.body) {
      throw new ProviderUnavailableError(
        "Ollama returned an empty response stream."
      );
    }

    callbacks.onMeta?.({
      provider: "ollama",
      model,
      cached: false,
    });

    const parser = new TaggedStreamParser({
      onTranslationReady: (header) => {
        callbacks.onTranslationReady?.({
          ...header,
          provider: "ollama",
          model,
        });
      },
      onExplanationDelta: (delta) => {
        callbacks.onExplanationDelta?.(delta);
      },
    });

    const reader = response.body.getReader();
    const decoder = new TextDecoder();
    let ndjsonBuffer = "";
    let doneFlag = false;

    const processLine = (rawLine: string): void => {
      const line = rawLine.trim();
      if (!line) return;

      let chunk: OllamaChatChunk;
      try {
        chunk = JSON.parse(line) as OllamaChatChunk;
      } catch {
        return;
      }

      if (chunk.error) {
        throw new ProviderUnavailableError(`Ollama error: ${chunk.error}`);
      }

      const content = chunk.message?.content ?? chunk.response ?? "";
      if (content.length > 0) {
        parser.push(content);
      }
      if (chunk.done) {
        doneFlag = true;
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
        ndjsonBuffer += decoder.decode(value, { stream: true });

        let nlIdx: number;
        while ((nlIdx = ndjsonBuffer.indexOf("\n")) !== -1) {
          const line = ndjsonBuffer.slice(0, nlIdx);
          ndjsonBuffer = ndjsonBuffer.slice(nlIdx + 1);
          processLine(line);
        }

        if (doneFlag) break;
      }
    } catch (error) {
      await reader.cancel().catch(() => undefined);
      throw error;
    }

    if (signal?.aborted) {
      throw new DOMException("Aborted", "AbortError");
    }

    ndjsonBuffer += decoder.decode();
    if (ndjsonBuffer.trim().length > 0) {
      for (const line of ndjsonBuffer.split("\n")) {
        processLine(line);
      }
    }

    const fields = parser.finalize({
      word: input.word,
      sourceLang: input.sourceLang,
      targetLang: input.targetLang,
    });

    return {
      ...fields,
      provider: "ollama",
      model,
    };
  }

  async healthCheck(signal?: AbortSignal): Promise<ProviderHealth> {
    try {
      const models = await this.listModels(signal);
      let activeModel: string | null = null;
      if (models.length > 0) {
        const requested = this.getDefaultModel();
        activeModel =
          requested === "auto" ? this.selectAutoModel(models) : requested;
      }

      return {
        provider: "ollama",
        available: models.length > 0,
        configured: true,
        activeModel,
        reason:
          models.length === 0
            ? "Ollama is running but no models are installed"
            : undefined,
        models,
      };
    } catch (error) {
      return {
        provider: "ollama",
        available: false,
        configured: true,
        activeModel: null,
        reason:
          error instanceof Error ? error.message : "Ollama is unreachable",
      };
    }
  }
}
