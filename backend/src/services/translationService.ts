import {
  type ContextType,
  type TranslateRequest,
  type TranslationPayload,
} from "../domain/schemas.ts";
import type {
  CacheRepository,
  HistoryRepository,
  SettingsRepository,
} from "../db/repositories.ts";
import type { ProviderRegistry } from "../providers/registry.ts";
import type {
  ProviderStreamMeta,
  ProviderTranslationReadyHeader,
} from "../providers/types.ts";

export interface TranslationHeaderEvent extends ProviderTranslationReadyHeader {
  id: string;
  word: string;
  contextSentence: string;
  contextType: ContextType;
  targetLang: string;
  cached: boolean;
  createdAt: string;
}

export interface TranslationStreamCallbacks {
  onMeta?: (meta: ProviderStreamMeta | { provider: TranslationPayload["provider"]; model: string; cached: true }) => void;
  onTranslation?: (header: TranslationHeaderEvent) => void;
  onExplanationDelta?: (delta: string) => void;
}

export class TranslationService {
  constructor(
    private readonly settingsRepo: SettingsRepository,
    private readonly cacheRepo: CacheRepository,
    private readonly historyRepo: HistoryRepository,
    private readonly providerRegistry: ProviderRegistry
  ) {}

  async translate(
    req: TranslateRequest,
    signal?: AbortSignal
  ): Promise<TranslationPayload> {
    return this.translateStream(req, {}, signal);
  }

  async translateStream(
    req: TranslateRequest,
    callbacks: TranslationStreamCallbacks,
    signal?: AbortSignal
  ): Promise<TranslationPayload> {
    const settings = this.settingsRepo.get();
    const targetLang = req.targetLang ?? settings.targetLanguage;
    const sourceLang = req.sourceLang ?? settings.sourceLanguage ?? "auto";

    const cacheKey = this.cacheRepo.computeKey({
      word: req.word,
      contextSentence: req.contextSentence,
      sourceLang,
      targetLang,
      explanationStyle: settings.explanationStyle,
    });

    if (!req.forceRefresh) {
      const cached = this.cacheRepo.get(cacheKey);
      if (cached) {
        const now = new Date().toISOString();
        const id = crypto.randomUUID();
        const payload: TranslationPayload = {
          ...cached,
          id,
          word: req.word,
          contextSentence: req.contextSentence,
          contextType: req.contextType,
          cached: true,
          createdAt: now,
        };

        this.historyRepo.insert(payload);

        callbacks.onMeta?.({
          provider: payload.provider,
          model: payload.model,
          cached: true,
        });
        callbacks.onTranslation?.({
          id: payload.id,
          word: payload.word,
          lemma: payload.lemma,
          partOfSpeech: payload.partOfSpeech,
          pronunciation: payload.pronunciation,
          sourceLang: payload.sourceLang,
          targetLang: payload.targetLang,
          directTranslation: payload.directTranslation,
          literalVsContextual: payload.literalVsContextual,
          grammarNote: payload.grammarNote,
          contextSentence: payload.contextSentence,
          contextType: payload.contextType,
          provider: payload.provider,
          model: payload.model,
          cached: true,
          createdAt: payload.createdAt,
        });
        if (payload.contextualExplanation) {
          callbacks.onExplanationDelta?.(payload.contextualExplanation);
        }

        return payload;
      }
    }

    const id = crypto.randomUUID();
    const createdAt = new Date().toISOString();

    const result = await this.providerRegistry.translateStream(
      settings,
      {
        word: req.word,
        contextSentence: req.contextSentence,
        contextType: req.contextType,
        sourceLang,
        targetLang,
        explanationStyle: settings.explanationStyle,
      },
      {
        onMeta: (meta) => {
          callbacks.onMeta?.(meta);
        },
        onTranslationReady: (header) => {
          callbacks.onTranslation?.({
            ...header,
            id,
            word: req.word,
            contextSentence: req.contextSentence,
            contextType: req.contextType,
            targetLang,
            cached: false,
            createdAt,
          });
        },
        onExplanationDelta: (delta) => {
          callbacks.onExplanationDelta?.(delta);
        },
      },
      signal
    );

    const payload: TranslationPayload = {
      id,
      word: req.word,
      lemma: result.lemma,
      partOfSpeech: result.partOfSpeech,
      pronunciation: result.pronunciation,
      sourceLang: result.sourceLang,
      targetLang,
      directTranslation: result.directTranslation,
      literalVsContextual: result.literalVsContextual,
      contextualExplanation: result.contextualExplanation,
      grammarNote: result.grammarNote,
      contextSentence: req.contextSentence,
      contextType: req.contextType,
      provider: result.provider,
      model: result.model,
      cached: false,
      createdAt,
    };

    if (signal?.aborted) {
      throw new DOMException("Aborted", "AbortError");
    }

    this.cacheRepo.set(cacheKey, payload);
    this.historyRepo.insert(payload);

    return payload;
  }

  async retranslateHistoryEntry(
    id: string,
    input: { word?: string; contextSentence?: string },
    signal?: AbortSignal
  ): Promise<TranslationPayload | null> {
    const existing = this.historyRepo.getById(id);
    if (!existing) return null;

    const word = (input.word ?? existing.word).trim();
    const contextSentence = input.contextSentence ?? existing.contextSentence;
    const settings = this.settingsRepo.get();
    const targetLang = settings.targetLanguage;
    const sourceLang = settings.sourceLanguage ?? "auto";

    const cacheKey = this.cacheRepo.computeKey({
      word,
      contextSentence,
      sourceLang,
      targetLang,
      explanationStyle: settings.explanationStyle,
    });

    const unchanged =
      word === existing.word &&
      contextSentence === existing.contextSentence &&
      targetLang === existing.targetLang;

    if (!unchanged) {
      const cached = this.cacheRepo.get(cacheKey);
      if (cached) {
        const updatedPayload: TranslationPayload = {
          ...cached,
          id: existing.id,
          word,
          contextSentence,
          contextType: existing.contextType,
          cached: true,
          createdAt: existing.createdAt,
        };
        return this.historyRepo.replace(existing.id, updatedPayload);
      }
    }

    const result = await this.providerRegistry.translateStream(
      settings,
      {
        word,
        contextSentence,
        contextType: existing.contextType,
        sourceLang,
        targetLang,
        explanationStyle: settings.explanationStyle,
      },
      {},
      signal
    );

    if (signal?.aborted) {
      throw new DOMException("Aborted", "AbortError");
    }

    const updatedPayload: TranslationPayload = {
      id: existing.id,
      word,
      lemma: result.lemma,
      partOfSpeech: result.partOfSpeech,
      pronunciation: result.pronunciation,
      sourceLang: result.sourceLang,
      targetLang,
      directTranslation: result.directTranslation,
      literalVsContextual: result.literalVsContextual,
      contextualExplanation: result.contextualExplanation,
      grammarNote: result.grammarNote,
      contextSentence,
      contextType: existing.contextType,
      provider: result.provider,
      model: result.model,
      cached: false,
      createdAt: existing.createdAt,
    };

    this.cacheRepo.set(cacheKey, updatedPayload);
    return this.historyRepo.replace(existing.id, updatedPayload);
  }
}
