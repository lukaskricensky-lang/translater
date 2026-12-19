import {
  type AppSettings,
  type ConcreteProviderName,
  type ProviderName,
  ProviderNameSchema,
  ProviderUnavailableError,
  RateLimitError,
} from "../domain/schemas.ts";
import type {
  ProviderHealth,
  ProviderStreamCallbacks,
  ProviderTranslateInput,
  ProviderTranslateResult,
  TranslationProvider,
} from "./types.ts";

export interface ProviderRegistryOptions {
  gemini: TranslationProvider;
  ollama: TranslationProvider;
  mock: TranslationProvider;
  /**
   * Override process.env.TRANSLATER_PROVIDER lookup.
   * Pass `null` in tests to isolate from host environment variables.
   */
  envProvider?: string | null;
}

export class ProviderRegistry {
  private readonly providers: Record<ConcreteProviderName, TranslationProvider>;
  private readonly envProviderOverride: string | null | undefined;

  constructor(options: ProviderRegistryOptions) {
    this.providers = {
      gemini: options.gemini,
      ollama: options.ollama,
      mock: options.mock,
    };
    this.envProviderOverride = options.envProvider;
  }

  getProvider(name: ConcreteProviderName): TranslationProvider {
    return this.providers[name];
  }

  getEffectiveProviderSetting(settings: AppSettings): ProviderName {
    const rawEnv =
      this.envProviderOverride !== undefined
        ? this.envProviderOverride
        : process.env.TRANSLATER_PROVIDER ?? null;

    if (rawEnv) {
      const parsed = ProviderNameSchema.safeParse(rawEnv.trim().toLowerCase());
      if (parsed.success && parsed.data !== "auto") {
        return parsed.data;
      }
    }
    return settings.provider;
  }

  getActiveProviderName(settings: AppSettings): ConcreteProviderName {
    const effective = this.getEffectiveProviderSetting(settings);
    if (effective === "mock") return "mock";
    if (effective === "gemini") return "gemini";
    if (effective === "ollama") return "ollama";
    return settings.hasGeminiApiKey ? "gemini" : "ollama";
  }

  async getStatus(
    settings: AppSettings,
    signal?: AbortSignal
  ): Promise<{
    activeProvider: ConcreteProviderName;
    configuredProvider: ProviderName;
    providers: Record<ConcreteProviderName, ProviderHealth>;
  }> {
    const [gemini, ollama, mock] = await Promise.all([
      this.providers.gemini.healthCheck(signal),
      this.providers.ollama.healthCheck(signal),
      this.providers.mock.healthCheck(signal),
    ]);

    return {
      activeProvider: this.getActiveProviderName(settings),
      configuredProvider: this.getEffectiveProviderSetting(settings),
      providers: {
        gemini,
        ollama,
        mock,
      },
    };
  }

  async translate(
    settings: AppSettings,
    input: ProviderTranslateInput,
    signal?: AbortSignal
  ): Promise<ProviderTranslateResult> {
    return this.translateStream(settings, input, {}, signal);
  }

  async translateStream(
    settings: AppSettings,
    input: ProviderTranslateInput,
    callbacks: ProviderStreamCallbacks,
    signal?: AbortSignal
  ): Promise<ProviderTranslateResult> {
    const requested = this.getEffectiveProviderSetting(settings);

    if (requested === "mock") {
      return this.providers.mock.translateStream(input, callbacks, signal);
    }

    if (requested === "ollama") {
      return this.providers.ollama.translateStream(
        {
          ...input,
          modelOverride: input.modelOverride ?? settings.ollamaModel,
        },
        callbacks,
        signal
      );
    }

    if (requested === "auto" && !settings.hasGeminiApiKey) {
      const ollamaHealth = await this.providers.ollama.healthCheck(signal);
      if (!ollamaHealth.available) {
        throw new ProviderUnavailableError(
          "No translation provider is ready. Add a free Google AI Studio Gemini API key in Settings or start Ollama locally with a chat model (e.g. 'ollama pull qwen3.5:9b').",
          { ollamaReason: ollamaHealth.reason }
        );
      }

      return this.providers.ollama.translateStream(
        {
          ...input,
          modelOverride: input.modelOverride ?? settings.ollamaModel,
        },
        callbacks,
        signal
      );
    }

    // Either requested === "gemini", or requested === "auto" with a Gemini key
    let hasEmitted = false;
    const trackedCallbacks: ProviderStreamCallbacks = {
      onMeta: (meta) => {
        hasEmitted = true;
        callbacks.onMeta?.(meta);
      },
      onTranslationReady: (header) => {
        hasEmitted = true;
        callbacks.onTranslationReady?.(header);
      },
      onExplanationDelta: (delta) => {
        hasEmitted = true;
        callbacks.onExplanationDelta?.(delta);
      },
    };

    try {
      return await this.providers.gemini.translateStream(
        {
          ...input,
          modelOverride: input.modelOverride ?? settings.geminiModel,
        },
        trackedCallbacks,
        signal
      );
    } catch (error) {
      const aborted = Boolean(
        signal?.aborted || (error instanceof Error && error.name === "AbortError")
      );
      const canFallback =
        !aborted &&
        !hasEmitted &&
        settings.fallbackToOllama &&
        (error instanceof RateLimitError ||
          error instanceof ProviderUnavailableError);

      if (!canFallback) {
        throw error;
      }

      const ollamaHealth = await this.providers.ollama.healthCheck(signal);
      if (!ollamaHealth.available) {
        throw error;
      }

      return this.providers.ollama.translateStream(
        {
          ...input,
          modelOverride: settings.ollamaModel,
        },
        callbacks,
        signal
      );
    }
  }
}
