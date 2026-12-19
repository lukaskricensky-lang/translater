import type {
  ConcreteProviderName,
  ContextType,
  ExplanationStyle,
} from "../domain/schemas.ts";
import type {
  ParsedTranslationFields,
  ParsedTranslationHeader,
} from "../services/streamParser.ts";

export type FetchLike = (
  input: Parameters<typeof fetch>[0],
  init?: RequestInit
) => Promise<Response>;

export interface ProviderTranslateInput {
  word: string;
  contextSentence: string;
  contextType: ContextType;
  sourceLang: string;
  targetLang: string;
  explanationStyle: ExplanationStyle;
  modelOverride?: string;
}

export interface ProviderTranslateResult extends ParsedTranslationFields {
  provider: ConcreteProviderName;
  model: string;
}

export interface ProviderStreamMeta {
  provider: ConcreteProviderName;
  model: string;
  cached: false;
}

export interface ProviderTranslationReadyHeader extends ParsedTranslationHeader {
  provider: ConcreteProviderName;
  model: string;
}

export interface ProviderStreamCallbacks {
  onMeta?: (meta: ProviderStreamMeta) => void;
  onTranslationReady?: (header: ProviderTranslationReadyHeader) => void;
  onExplanationDelta?: (delta: string) => void;
}

export interface ProviderModelInfo {
  id: string;
  displayName: string;
  recommended?: boolean;
}

export interface ProviderHealth {
  provider: ConcreteProviderName;
  available: boolean;
  configured: boolean;
  activeModel: string | null;
  reason?: string;
  models?: ProviderModelInfo[];
}

export interface TranslationProvider {
  readonly name: ConcreteProviderName;
  translate(
    input: ProviderTranslateInput,
    signal?: AbortSignal
  ): Promise<ProviderTranslateResult>;
  translateStream(
    input: ProviderTranslateInput,
    callbacks: ProviderStreamCallbacks,
    signal?: AbortSignal
  ): Promise<ProviderTranslateResult>;
  healthCheck(signal?: AbortSignal): Promise<ProviderHealth>;
  listModels(signal?: AbortSignal): Promise<ProviderModelInfo[]>;
}
