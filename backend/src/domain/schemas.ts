import { z } from "zod";

export const ContextTypeSchema = z.enum(["video", "browser", "app", "manual", "ocr"]);
export type ContextType = z.infer<typeof ContextTypeSchema>;

export const ProviderNameSchema = z.enum(["auto", "gemini", "ollama", "mock"]);
export type ProviderName = z.infer<typeof ProviderNameSchema>;

export const ConcreteProviderNameSchema = z.enum(["gemini", "ollama", "mock"]);
export type ConcreteProviderName = z.infer<typeof ConcreteProviderNameSchema>;

export const ExplanationStyleSchema = z.enum(["concise", "detailed"]);
export type ExplanationStyle = z.infer<typeof ExplanationStyleSchema>;

export const BoardSideSchema = z.enum(["left", "right"]);
export type BoardSide = z.infer<typeof BoardSideSchema>;

export const TranslateRequestSchema = z.object({
  word: z.string().trim().min(1, "word must not be empty").max(200),
  contextSentence: z
    .string()
    .max(4000)
    .nullish()
    .transform((v) => v ?? ""),
  contextType: ContextTypeSchema.nullish().transform((v) => v ?? "manual"),
  sourceLang: z
    .string()
    .trim()
    .max(100)
    .nullish()
    .transform((v) => (v && v.length > 0 ? v : null)),
  targetLang: z
    .string()
    .trim()
    .max(100)
    .nullish()
    .transform((v) => (v && v.length > 0 ? v : null)),
  forceRefresh: z
    .boolean()
    .nullish()
    .transform((v) => v ?? false),
});

export type TranslateRequest = z.infer<typeof TranslateRequestSchema>;
export type TranslateRequestInput = z.input<typeof TranslateRequestSchema>;

export const TranslationPayloadSchema = z.object({
  id: z.string(),
  word: z.string(),
  lemma: z.string().nullable(),
  partOfSpeech: z.string().nullable(),
  pronunciation: z.string().nullable(),
  sourceLang: z.string(),
  targetLang: z.string(),
  directTranslation: z.string(),
  literalVsContextual: z.string().nullable(),
  contextualExplanation: z.string(),
  grammarNote: z.string().nullable(),
  contextSentence: z.string(),
  contextType: ContextTypeSchema,
  provider: ConcreteProviderNameSchema,
  model: z.string(),
  cached: z.boolean(),
  createdAt: z.string(),
});

export type TranslationPayload = z.infer<typeof TranslationPayloadSchema>;

export const SavedWordSchema = z.object({
  id: z.string(),
  historyId: z.string().nullable(),
  word: z.string(),
  contextSentence: z.string(),
  sourceLang: z.string(),
  targetLang: z.string(),
  directTranslation: z.string(),
  contextualExplanation: z.string(),
  notes: z.string().nullable(),
  createdAt: z.string(),
});

export type SavedWord = z.infer<typeof SavedWordSchema>;

export const CreateSavedWordRequestSchema = z.object({
  historyId: z
    .string()
    .trim()
    .min(1)
    .nullish()
    .transform((v) => v ?? null),
  word: z.string().trim().min(1, "word must not be empty").max(200),
  contextSentence: z
    .string()
    .max(4000)
    .nullish()
    .transform((v) => v ?? ""),
  sourceLang: z
    .string()
    .trim()
    .max(100)
    .nullish()
    .transform((v) => (v && v.length > 0 ? v : "auto")),
  targetLang: z
    .string()
    .trim()
    .max(100)
    .nullish()
    .transform((v) => (v && v.length > 0 ? v : null)),
  directTranslation: z.string().trim().min(1, "directTranslation must not be empty").max(500),
  contextualExplanation: z
    .string()
    .max(8000)
    .nullish()
    .transform((v) => v ?? ""),
  notes: z
    .string()
    .max(4000)
    .nullish()
    .transform((v) => (v !== undefined && v !== null && v.trim().length > 0 ? v.trim() : null)),
});

export type CreateSavedWordRequest = z.infer<typeof CreateSavedWordRequestSchema>;

export const UpdateSavedWordRequestSchema = z.object({
  notes: z
    .string()
    .max(4000)
    .nullable()
    .optional()
    .transform((v) => {
      if (v === undefined) return undefined;
      if (v === null || v.trim().length === 0) return null;
      return v.trim();
    }),
  directTranslation: z.string().trim().min(1).max(500).optional(),
  contextualExplanation: z.string().max(8000).optional(),
});

export type UpdateSavedWordRequest = z.infer<typeof UpdateSavedWordRequestSchema>;

export const UpdateHistoryEntryRequestSchema = z
  .object({
    word: z.string().trim().min(1, "word must not be empty").max(200).optional(),
    contextSentence: z.string().max(4000).optional(),
    directTranslation: z.string().trim().min(1, "directTranslation must not be empty").max(500).optional(),
    contextualExplanation: z.string().max(8000).optional(),
    retranslate: z.boolean().optional().default(false),
  })
  .refine(
    (data) =>
      data.word !== undefined ||
      data.contextSentence !== undefined ||
      data.directTranslation !== undefined ||
      data.contextualExplanation !== undefined ||
      data.retranslate === true,
    { message: "Provide at least one field to update or set retranslate=true." }
  );

export type UpdateHistoryEntryRequest = z.infer<typeof UpdateHistoryEntryRequestSchema>;

export const AppSettingsSchema = z.object({
  onboardingCompleted: z.boolean(),
  targetLanguage: z.string(),
  sourceLanguage: z.string(),
  provider: ProviderNameSchema,
  geminiModel: z.string(),
  ollamaModel: z.string(),
  ollamaBaseUrl: z.string(),
  fallbackToOllama: z.boolean(),
  explanationStyle: ExplanationStyleSchema,
  shortcut: z.string(),
  boardSide: BoardSideSchema,
  hasGeminiApiKey: z.boolean(),
  geminiApiKeyHint: z.string().nullable(),
  updatedAt: z.string(),
});

export type AppSettings = z.infer<typeof AppSettingsSchema>;

const HttpUrlSchema = z
  .string()
  .trim()
  .url("ollamaBaseUrl must be a valid URL")
  .refine(
    (val) => {
      try {
        const parsed = new URL(val);
        return parsed.protocol === "http:" || parsed.protocol === "https:";
      } catch {
        return false;
      }
    },
    { message: "ollamaBaseUrl must use http or https protocol" }
  )
  .transform((val) => val.replace(/\/+$/, ""));

export const UpdateSettingsRequestSchema = z.object({
  onboardingCompleted: z.boolean().optional(),
  targetLanguage: z.string().trim().min(1).max(100).optional(),
  sourceLanguage: z.string().trim().min(1).max(100).optional(),
  provider: ProviderNameSchema.optional(),
  geminiModel: z.string().trim().min(1).max(120).optional(),
  ollamaModel: z.string().trim().min(1).max(120).optional(),
  ollamaBaseUrl: HttpUrlSchema.optional(),
  fallbackToOllama: z.boolean().optional(),
  explanationStyle: ExplanationStyleSchema.optional(),
  shortcut: z.string().trim().min(1).max(100).optional(),
  boardSide: BoardSideSchema.optional(),
  geminiApiKey: z.string().max(512).nullable().optional(),
});

export type UpdateSettingsRequest = z.infer<typeof UpdateSettingsRequestSchema>;

export const ListQuerySchema = z.object({
  limit: z.coerce.number().int().min(1).max(200).default(50),
  offset: z.coerce.number().int().min(0).default(0),
  q: z.string().trim().optional().default(""),
});

export type ListQuery = z.infer<typeof ListQuerySchema>;

export class AppError extends Error {
  public readonly statusCode: number;
  public readonly code: string;
  public readonly details?: unknown;

  constructor(
    message: string,
    statusCode = 500,
    code = "INTERNAL_ERROR",
    details?: unknown
  ) {
    super(message);
    this.name = this.constructor.name;
    this.statusCode = statusCode;
    this.code = code;
    this.details = details;
  }
}

export class ValidationError extends AppError {
  constructor(message: string, details?: unknown) {
    super(message, 400, "VALIDATION_ERROR", details);
  }
}

export class NotFoundError extends AppError {
  constructor(message: string) {
    super(message, 404, "NOT_FOUND");
  }
}

export class ProviderUnavailableError extends AppError {
  constructor(message: string, details?: unknown) {
    super(message, 503, "PROVIDER_UNAVAILABLE", details);
  }
}

export class RateLimitError extends AppError {
  public readonly retryAfterSeconds?: number;

  constructor(message: string, retryAfterSeconds?: number) {
    super(
      message,
      429,
      "RATE_LIMIT_EXCEEDED",
      retryAfterSeconds !== undefined ? { retryAfterSeconds } : undefined
    );
    this.retryAfterSeconds = retryAfterSeconds;
  }
}
