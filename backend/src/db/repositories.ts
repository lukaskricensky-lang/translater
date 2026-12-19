import type { Database } from "bun:sqlite";
import {
  type AppSettings,
  type CreateSavedWordRequest,
  type ExplanationStyle,
  type ListQuery,
  type SavedWord,
  type TranslationPayload,
  TranslationPayloadSchema,
  type UpdateSavedWordRequest,
  type UpdateSettingsRequest,
  ProviderNameSchema,
  ExplanationStyleSchema,
  BoardSideSchema,
} from "../domain/schemas.ts";
import type { SecretStore } from "./secrets.ts";

interface SettingsRow {
  id: number;
  onboarding_completed: number;
  target_language: string;
  source_language: string;
  provider: string;
  gemini_model: string;
  ollama_model: string;
  ollama_base_url: string;
  fallback_to_ollama: number;
  explanation_style: string;
  shortcut: string;
  board_side: string;
  updated_at: string;
}

interface CacheRow {
  payload_json: string;
}

interface HistoryRow {
  payload_json: string;
}

interface SavedWordRow {
  id: string;
  history_id: string | null;
  word: string;
  context_sentence: string;
  source_lang: string;
  target_lang: string;
  direct_translation: string;
  contextual_explanation: string;
  notes: string | null;
  created_at: string;
}

function escapeLikePattern(query: string): string {
  return query.replace(/[\\%_]/g, (ch) => `\\${ch}`);
}

export class SettingsRepository {
  constructor(
    private readonly db: Database,
    private readonly secretStore: SecretStore
  ) {}

  get(): AppSettings {
    const row = this.db
      .query<SettingsRow, []>(`SELECT * FROM settings WHERE id = 1`)
      .get();

    if (!row) {
      throw new Error("Settings singleton row (id = 1) is missing");
    }

    return {
      onboardingCompleted: row.onboarding_completed === 1,
      targetLanguage: row.target_language,
      sourceLanguage: row.source_language,
      provider: ProviderNameSchema.parse(row.provider),
      geminiModel: row.gemini_model,
      ollamaModel: row.ollama_model,
      ollamaBaseUrl: row.ollama_base_url,
      fallbackToOllama: row.fallback_to_ollama === 1,
      explanationStyle: ExplanationStyleSchema.parse(row.explanation_style),
      shortcut: row.shortcut,
      boardSide: BoardSideSchema.parse(row.board_side),
      hasGeminiApiKey: this.secretStore.hasGeminiApiKey(),
      geminiApiKeyHint: this.secretStore.getGeminiApiKeyHint(),
      updatedAt: row.updated_at,
    };
  }

  update(patch: UpdateSettingsRequest): AppSettings {
    if (patch.geminiApiKey !== undefined) {
      this.secretStore.setGeminiApiKey(patch.geminiApiKey);
    }

    const sets: string[] = [];
    const params: (string | number)[] = [];

    if (patch.onboardingCompleted !== undefined) {
      sets.push("onboarding_completed = ?");
      params.push(patch.onboardingCompleted ? 1 : 0);
    }
    if (patch.targetLanguage !== undefined) {
      sets.push("target_language = ?");
      params.push(patch.targetLanguage);
    }
    if (patch.sourceLanguage !== undefined) {
      sets.push("source_language = ?");
      params.push(patch.sourceLanguage);
    }
    if (patch.provider !== undefined) {
      sets.push("provider = ?");
      params.push(patch.provider);
    }
    if (patch.geminiModel !== undefined) {
      sets.push("gemini_model = ?");
      params.push(patch.geminiModel);
    }
    if (patch.ollamaModel !== undefined) {
      sets.push("ollama_model = ?");
      params.push(patch.ollamaModel);
    }
    if (patch.ollamaBaseUrl !== undefined) {
      sets.push("ollama_base_url = ?");
      params.push(patch.ollamaBaseUrl);
    }
    if (patch.fallbackToOllama !== undefined) {
      sets.push("fallback_to_ollama = ?");
      params.push(patch.fallbackToOllama ? 1 : 0);
    }
    if (patch.explanationStyle !== undefined) {
      sets.push("explanation_style = ?");
      params.push(patch.explanationStyle);
    }
    if (patch.shortcut !== undefined) {
      sets.push("shortcut = ?");
      params.push(patch.shortcut);
    }
    if (patch.boardSide !== undefined) {
      sets.push("board_side = ?");
      params.push(patch.boardSide);
    }

    if (sets.length > 0 || patch.geminiApiKey !== undefined) {
      const now = new Date().toISOString();
      sets.push("updated_at = ?");
      params.push(now);
      this.db
        .query(`UPDATE settings SET ${sets.join(", ")} WHERE id = 1`)
        .run(...params);
    }

    return this.get();
  }
}

export interface CacheKeyInput {
  word: string;
  contextSentence: string;
  sourceLang: string;
  targetLang: string;
  explanationStyle: ExplanationStyle;
}

function normalizeForCache(value: string): string {
  return value.trim().replace(/\s+/g, " ").toLowerCase();
}

export class CacheRepository {
  constructor(private readonly db: Database) {}

  computeKey(input: CacheKeyInput): string {
    const raw = [
      normalizeForCache(input.word),
      normalizeForCache(input.contextSentence),
      normalizeForCache(input.sourceLang),
      normalizeForCache(input.targetLang),
      normalizeForCache(input.explanationStyle),
    ].join("\u001f");

    return new Bun.CryptoHasher("sha256").update(raw).digest("hex");
  }

  get(key: string): TranslationPayload | null {
    const row = this.db
      .query<CacheRow, [string]>(
        `SELECT payload_json FROM translation_cache WHERE cache_key = ?`
      )
      .get(key);

    if (!row) return null;

    try {
      const parsed = JSON.parse(row.payload_json) as unknown;
      const result = TranslationPayloadSchema.safeParse(parsed);
      return result.success ? result.data : null;
    } catch {
      return null;
    }
  }

  set(key: string, payload: TranslationPayload): void {
    this.db
      .query(
        `INSERT OR REPLACE INTO translation_cache (cache_key, payload_json, created_at)
         VALUES (?, ?, ?)`
      )
      .run(key, JSON.stringify(payload), payload.createdAt);
  }

  delete(key: string): boolean {
    const res = this.db
      .query(`DELETE FROM translation_cache WHERE cache_key = ?`)
      .run(key);
    return res.changes > 0;
  }

  clear(): number {
    const res = this.db.query(`DELETE FROM translation_cache`).run();
    return res.changes;
  }
}

export class HistoryRepository {
  constructor(private readonly db: Database) {}

  insert(payload: TranslationPayload): void {
    this.db
      .query(
        `INSERT INTO history (
          id, word, context_sentence, context_type, source_lang, target_lang,
          direct_translation, payload_json, created_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`
      )
      .run(
        payload.id,
        payload.word,
        payload.contextSentence,
        payload.contextType,
        payload.sourceLang,
        payload.targetLang,
        payload.directTranslation,
        JSON.stringify(payload),
        payload.createdAt
      );
  }

  getById(id: string): TranslationPayload | null {
    const row = this.db
      .query<HistoryRow, [string]>(
        `SELECT payload_json FROM history WHERE id = ?`
      )
      .get(id);
    if (!row) return null;
    try {
      const parsed = JSON.parse(row.payload_json) as unknown;
      const result = TranslationPayloadSchema.safeParse(parsed);
      return result.success ? result.data : null;
    } catch {
      return null;
    }
  }

  list(query: ListQuery): { items: TranslationPayload[]; total: number } {
    const trimmedQ = query.q.trim();
    const hasSearch = trimmedQ.length > 0;
    const likeParam = hasSearch ? `%${escapeLikePattern(trimmedQ.toLowerCase())}%` : "";

    const whereClause = hasSearch
      ? `WHERE (
          LOWER(word) LIKE ? ESCAPE '\\' OR
          LOWER(context_sentence) LIKE ? ESCAPE '\\' OR
          LOWER(direct_translation) LIKE ? ESCAPE '\\' OR
          LOWER(source_lang) LIKE ? ESCAPE '\\' OR
          LOWER(target_lang) LIKE ? ESCAPE '\\'
        )`
      : "";

    const searchParams = hasSearch
      ? [likeParam, likeParam, likeParam, likeParam, likeParam]
      : [];

    const countRow = this.db
      .query<{ count: number }, string[]>(
        `SELECT COUNT(*) AS count FROM history ${whereClause}`
      )
      .get(...searchParams);
    const total = countRow?.count ?? 0;

    const rows = this.db
      .query<HistoryRow, (string | number)[]>(
        `SELECT payload_json FROM history ${whereClause}
         ORDER BY created_at DESC, rowid DESC
         LIMIT ? OFFSET ?`
      )
      .all(...searchParams, query.limit, query.offset);

    const items: TranslationPayload[] = [];
    for (const row of rows) {
      try {
        const parsed = JSON.parse(row.payload_json) as unknown;
        const result = TranslationPayloadSchema.safeParse(parsed);
        if (result.success) {
          items.push(result.data);
        }
      } catch {
        // Ignore malformed historical entries rather than failing the listing
      }
    }

    return { items, total };
  }

  deleteById(id: string): boolean {
    const res = this.db.query(`DELETE FROM history WHERE id = ?`).run(id);
    return res.changes > 0;
  }

  update(
    id: string,
    patch: {
      word?: string;
      contextSentence?: string;
      directTranslation?: string;
      contextualExplanation?: string;
    }
  ): TranslationPayload | null {
    const existing = this.getById(id);
    if (!existing) return null;

    const updated: TranslationPayload = TranslationPayloadSchema.parse({
      ...existing,
      word: patch.word !== undefined ? patch.word : existing.word,
      contextSentence:
        patch.contextSentence !== undefined
          ? patch.contextSentence
          : existing.contextSentence,
      directTranslation:
        patch.directTranslation !== undefined
          ? patch.directTranslation
          : existing.directTranslation,
      contextualExplanation:
        patch.contextualExplanation !== undefined
          ? patch.contextualExplanation
          : existing.contextualExplanation,
    });

    this.db
      .query(
        `UPDATE history
         SET word = ?, context_sentence = ?, direct_translation = ?, payload_json = ?
         WHERE id = ?`
      )
      .run(
        updated.word,
        updated.contextSentence,
        updated.directTranslation,
        JSON.stringify(updated),
        id
      );

    return updated;
  }

  replace(id: string, payload: TranslationPayload): TranslationPayload | null {
    const normalized: TranslationPayload = TranslationPayloadSchema.parse({
      ...payload,
      id,
    });
    const res = this.db
      .query(
        `UPDATE history
         SET word = ?, context_sentence = ?, context_type = ?, source_lang = ?, target_lang = ?,
             direct_translation = ?, payload_json = ?
         WHERE id = ?`
      )
      .run(
        normalized.word,
        normalized.contextSentence,
        normalized.contextType,
        normalized.sourceLang,
        normalized.targetLang,
        normalized.directTranslation,
        JSON.stringify(normalized),
        id
      );
    return res.changes > 0 ? normalized : null;
  }

  deleteAll(): number {
    const res = this.db.query(`DELETE FROM history`).run();
    return res.changes;
  }
}

function mapSavedWordRow(row: SavedWordRow): SavedWord {
  return {
    id: row.id,
    historyId: row.history_id,
    word: row.word,
    contextSentence: row.context_sentence,
    sourceLang: row.source_lang,
    targetLang: row.target_lang,
    directTranslation: row.direct_translation,
    contextualExplanation: row.contextual_explanation,
    notes: row.notes,
    createdAt: row.created_at,
  };
}

export class SavedWordsRepository {
  constructor(private readonly db: Database) {}

  create(
    input: Omit<CreateSavedWordRequest, "targetLang"> & { targetLang: string }
  ): SavedWord {
    let validHistoryId: string | null = null;
    if (input.historyId) {
      const existingHistory = this.db
        .query<{ id: string }, [string]>(`SELECT id FROM history WHERE id = ?`)
        .get(input.historyId);
      if (existingHistory) {
        validHistoryId = existingHistory.id;
      }
    }

    const id = crypto.randomUUID();
    const createdAt = new Date().toISOString();

    this.db
      .query(
        `INSERT INTO saved_words (
          id, history_id, word, context_sentence, source_lang, target_lang,
          direct_translation, contextual_explanation, notes, created_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`
      )
      .run(
        id,
        validHistoryId,
        input.word,
        input.contextSentence,
        input.sourceLang,
        input.targetLang,
        input.directTranslation,
        input.contextualExplanation,
        input.notes,
        createdAt
      );

    return {
      id,
      historyId: validHistoryId,
      word: input.word,
      contextSentence: input.contextSentence,
      sourceLang: input.sourceLang,
      targetLang: input.targetLang,
      directTranslation: input.directTranslation,
      contextualExplanation: input.contextualExplanation,
      notes: input.notes,
      createdAt,
    };
  }

  getById(id: string): SavedWord | null {
    const row = this.db
      .query<SavedWordRow, [string]>(`SELECT * FROM saved_words WHERE id = ?`)
      .get(id);
    return row ? mapSavedWordRow(row) : null;
  }

  list(query: ListQuery): { items: SavedWord[]; total: number } {
    const trimmedQ = query.q.trim();
    const hasSearch = trimmedQ.length > 0;
    const likeParam = hasSearch ? `%${escapeLikePattern(trimmedQ.toLowerCase())}%` : "";

    const whereClause = hasSearch
      ? `WHERE (
          LOWER(word) LIKE ? ESCAPE '\\' OR
          LOWER(context_sentence) LIKE ? ESCAPE '\\' OR
          LOWER(direct_translation) LIKE ? ESCAPE '\\' OR
          LOWER(contextual_explanation) LIKE ? ESCAPE '\\' OR
          LOWER(COALESCE(notes, '')) LIKE ? ESCAPE '\\' OR
          LOWER(source_lang) LIKE ? ESCAPE '\\' OR
          LOWER(target_lang) LIKE ? ESCAPE '\\'
        )`
      : "";

    const searchParams = hasSearch
      ? [
          likeParam,
          likeParam,
          likeParam,
          likeParam,
          likeParam,
          likeParam,
          likeParam,
        ]
      : [];

    const countRow = this.db
      .query<{ count: number }, string[]>(
        `SELECT COUNT(*) AS count FROM saved_words ${whereClause}`
      )
      .get(...searchParams);
    const total = countRow?.count ?? 0;

    const rows = this.db
      .query<SavedWordRow, (string | number)[]>(
        `SELECT * FROM saved_words ${whereClause}
         ORDER BY created_at DESC, rowid DESC
         LIMIT ? OFFSET ?`
      )
      .all(...searchParams, query.limit, query.offset);

    return {
      items: rows.map(mapSavedWordRow),
      total,
    };
  }

  update(id: string, patch: UpdateSavedWordRequest): SavedWord | null {
    const existing = this.getById(id);
    if (!existing) return null;

    const sets: string[] = [];
    const params: (string | null)[] = [];

    if (patch.notes !== undefined) {
      sets.push("notes = ?");
      const normalizedNotes =
        patch.notes === null || patch.notes.trim().length === 0
          ? null
          : patch.notes.trim();
      params.push(normalizedNotes);
    }
    if (patch.directTranslation !== undefined) {
      sets.push("direct_translation = ?");
      params.push(patch.directTranslation);
    }
    if (patch.contextualExplanation !== undefined) {
      sets.push("contextual_explanation = ?");
      params.push(patch.contextualExplanation);
    }

    if (sets.length > 0) {
      params.push(id);
      this.db
        .query(`UPDATE saved_words SET ${sets.join(", ")} WHERE id = ?`)
        .run(...params);
    }

    return this.getById(id);
  }

  deleteById(id: string): boolean {
    const res = this.db.query(`DELETE FROM saved_words WHERE id = ?`).run(id);
    return res.changes > 0;
  }
}
