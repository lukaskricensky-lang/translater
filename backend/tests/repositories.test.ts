import { afterEach, beforeEach, describe, expect, test } from "bun:test";
import { mkdtempSync, rmSync, statSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import type { Database } from "bun:sqlite";
import { initDatabase, runMigrations } from "../src/db/database.ts";
import {
  CacheRepository,
  HistoryRepository,
  SavedWordsRepository,
  SettingsRepository,
} from "../src/db/repositories.ts";
import { maskApiKey, SecretStore } from "../src/db/secrets.ts";
import type { TranslationPayload } from "../src/domain/schemas.ts";

describe("SQLite database, SecretStore & repositories", () => {
  let tmpDir: string;
  let dbPath: string;
  let secretsPath: string;
  let db: Database;

  beforeEach(() => {
    tmpDir = mkdtempSync(path.join(os.tmpdir(), "translater-repo-test-"));
    dbPath = path.join(tmpDir, "translater.db");
    secretsPath = path.join(tmpDir, "secrets.json");
    db = initDatabase(dbPath);
  });

  afterEach(() => {
    db.close(false);
    rmSync(tmpDir, { recursive: true, force: true });
  });

  test("enables WAL mode, foreign keys, and runs migrations idempotently", () => {
    const journalRow = db
      .query<{ journal_mode: string }, []>(`PRAGMA journal_mode;`)
      .get();
    expect(journalRow?.journal_mode.toLowerCase()).toBe("wal");

    const fkRow = db
      .query<{ foreign_keys: number }, []>(`PRAGMA foreign_keys;`)
      .get();
    expect(fkRow?.foreign_keys).toBe(1);

    // Re-running migrations should be a safe no-op
    runMigrations(db);
    const migrations = db
      .query<{ version: number }, []>(`SELECT version FROM schema_migrations`)
      .all();
    expect(migrations).toHaveLength(1);
  });

  test("SecretStore writes 0600 permissions, masks keys, clears keys, and honors env override", () => {
    expect(maskApiKey(null)).toBeNull();
    expect(maskApiKey("AIzaSyDummyKey12349f3a")).toBe("AIza...9f3a");
    expect(maskApiKey("abcdef")).toBe("ab...f");

    const store = new SecretStore({
      secretsPath,
      envGeminiApiKey: null,
    });
    expect(store.hasGeminiApiKey()).toBe(false);
    expect(store.getGeminiApiKeyHint()).toBeNull();

    store.setGeminiApiKey("AIzaSySecretTestKey9f3a");
    expect(store.hasGeminiApiKey()).toBe(true);
    expect(store.getGeminiApiKeyHint()).toBe("AIza...9f3a");

    const fileMode = statSync(secretsPath).mode & 0o777;
    expect(fileMode).toBe(0o600);

    // Clearing key removes it cleanly
    store.setGeminiApiKey("");
    expect(store.hasGeminiApiKey()).toBe(false);
    expect(store.getGeminiApiKeyHint()).toBeNull();

    // Env key overrides stored key
    store.setGeminiApiKey("stored-key-1111");
    const envStore = new SecretStore({
      secretsPath,
      envGeminiApiKey: "AIzaEnvOverrideKey8888",
    });
    expect(envStore.getGeminiApiKey()).toBe("AIzaEnvOverrideKey8888");
    expect(envStore.getGeminiApiKeyHint()).toBe("AIza...8888");
  });

  test("SettingsRepository persists defaults and updates without exposing raw secret", () => {
    const secrets = new SecretStore({ secretsPath, envGeminiApiKey: null });
    const repo = new SettingsRepository(db, secrets);

    const initial = repo.get();
    expect(initial.onboardingCompleted).toBe(false);
    expect(initial.targetLanguage).toBe("English");
    expect(initial.sourceLanguage).toBe("auto");
    expect(initial.provider).toBe("auto");
    expect(initial.geminiModel).toBe("auto-flash");
    expect(initial.ollamaModel).toBe("auto");
    expect(initial.ollamaBaseUrl).toBe("http://127.0.0.1:11434");
    expect(initial.fallbackToOllama).toBe(true);
    expect(initial.explanationStyle).toBe("concise");
    expect(initial.shortcut).toBe("Option+Space");
    expect(initial.boardSide).toBe("right");
    expect(initial.hasGeminiApiKey).toBe(false);
    expect(initial.geminiApiKeyHint).toBeNull();

    const updated = repo.update({
      onboardingCompleted: true,
      targetLanguage: "Czech",
      provider: "gemini",
      explanationStyle: "detailed",
      boardSide: "left",
      geminiApiKey: "AIzaSyMyPrivateKey7777",
    });

    expect(updated.onboardingCompleted).toBe(true);
    expect(updated.targetLanguage).toBe("Czech");
    expect(updated.provider).toBe("gemini");
    expect(updated.explanationStyle).toBe("detailed");
    expect(updated.boardSide).toBe("left");
    expect(updated.hasGeminiApiKey).toBe(true);
    expect(updated.geminiApiKeyHint).toBe("AIza...7777");
    expect(JSON.stringify(updated)).not.toContain("AIzaSyMyPrivateKey7777");

    const cleared = repo.update({ geminiApiKey: null });
    expect(cleared.hasGeminiApiKey).toBe(false);
    expect(cleared.geminiApiKeyHint).toBeNull();
  });

  test("CacheRepository normalizes keys and stores/retrieves payloads", () => {
    const cache = new CacheRepository(db);
    const key1 = cache.computeKey({
      word: "  Pulled ",
      contextSentence: "He   pulled  it off!",
      sourceLang: "AUTO",
      targetLang: "Czech",
      explanationStyle: "concise",
    });
    const key2 = cache.computeKey({
      word: "pulled",
      contextSentence: "He pulled it off!",
      sourceLang: "auto",
      targetLang: "czech",
      explanationStyle: "concise",
    });
    expect(key1).toBe(key2);
    expect(cache.get(key1)).toBeNull();

    const payload: TranslationPayload = {
      id: crypto.randomUUID(),
      word: "pulled",
      lemma: "pull off",
      partOfSpeech: "phrasal verb",
      pronunciation: "/pʊld/",
      sourceLang: "English",
      targetLang: "Czech",
      directTranslation: "zvládl",
      literalVsContextual: "Lit vs ctx",
      contextualExplanation: "Explanation text",
      grammarNote: "Past simple",
      contextSentence: "He pulled it off!",
      contextType: "video",
      provider: "mock",
      model: "mock-contextual-v1",
      cached: false,
      createdAt: new Date().toISOString(),
    };

    cache.set(key1, payload);
    const hit = cache.get(key1);
    expect(hit).toEqual(payload);

    expect(cache.delete(key1)).toBe(true);
    expect(cache.get(key1)).toBeNull();
  });

  test("HistoryRepository and SavedWordsRepository handle search, pagination, CRUD, and ON DELETE SET NULL", () => {
    const historyRepo = new HistoryRepository(db);
    const savedRepo = new SavedWordsRepository(db);

    const p1: TranslationPayload = {
      id: "hist-1",
      word: "grim",
      lemma: "grim",
      partOfSpeech: "adjective",
      pronunciation: "/ɡrɪm/",
      sourceLang: "English",
      targetLang: "Czech",
      directTranslation: "ponurý",
      literalVsContextual: null,
      contextualExplanation: "100% bleak outlook",
      grammarNote: null,
      contextSentence: "The outlook was 100% grim.",
      contextType: "browser",
      provider: "mock",
      model: "mock-contextual-v1",
      cached: false,
      createdAt: "2026-12-18T10:00:00.000Z",
    };

    const p2: TranslationPayload = {
      ...p1,
      id: "hist-2",
      word: "pulled",
      directTranslation: "zvládl",
      contextSentence: "He pulled it off!",
      createdAt: "2026-12-18T11:00:00.000Z",
    };

    historyRepo.insert(p1);
    historyRepo.insert(p2);

    const page = historyRepo.list({ limit: 1, offset: 0, q: "" });
    expect(page.total).toBe(2);
    expect(page.items[0]?.id).toBe("hist-2");

    // Escaped LIKE wildcard '%' should match literal '100%', not everything
    const percentSearch = historyRepo.list({ limit: 50, offset: 0, q: "100%" });
    expect(percentSearch.total).toBe(1);
    expect(percentSearch.items[0]?.id).toBe("hist-1");

    const saved = savedRepo.create({
      historyId: "hist-1",
      word: "grim",
      contextSentence: "The outlook was 100% grim.",
      sourceLang: "English",
      targetLang: "Czech",
      directTranslation: "ponurý",
      contextualExplanation: "100% bleak outlook",
      notes: "Remember for reading",
    });
    expect(saved.historyId).toBe("hist-1");

    // Deleting history entry should set saved_words.history_id to NULL, keeping saved word intact
    expect(historyRepo.deleteById("hist-1")).toBe(true);
    const afterHistoryDelete = savedRepo.getById(saved.id);
    expect(afterHistoryDelete).not.toBeNull();
    expect(afterHistoryDelete?.historyId).toBeNull();
    expect(afterHistoryDelete?.notes).toBe("Remember for reading");

    // Updating and replacing remaining history entry preserves id & updates search columns
    const editedHistory = historyRepo.update("hist-2", {
      word: "yanked",
      directTranslation: "škubl",
      contextSentence: "He yanked the lever!",
    });
    expect(editedHistory?.id).toBe("hist-2");
    expect(editedHistory?.word).toBe("yanked");
    expect(editedHistory?.directTranslation).toBe("škubl");
    expect(historyRepo.list({ limit: 50, offset: 0, q: "yanked" }).total).toBe(1);
    expect(historyRepo.list({ limit: 50, offset: 0, q: "pulled" }).total).toBe(0);

    const replacedHistory = historyRepo.replace("hist-2", {
      ...p2,
      word: "managed",
      directTranslation: "zvládl to",
      contextSentence: "He managed it at last.",
    });
    expect(replacedHistory?.id).toBe("hist-2");
    expect(replacedHistory?.word).toBe("managed");
    expect(historyRepo.list({ limit: 50, offset: 0, q: "managed" }).total).toBe(1);
    expect(historyRepo.update("does-not-exist", { word: "nope" })).toBeNull();
    expect(historyRepo.replace("does-not-exist", p2)).toBeNull();

    // Non-existent historyId is sanitized to null
    const orphanSaved = savedRepo.create({
      historyId: "does-not-exist",
      word: "preempts",
      contextSentence: "A preempts B",
      sourceLang: "English",
      targetLang: "Czech",
      directTranslation: "předchází",
      contextualExplanation: "Acts ahead",
      notes: null,
    });
    expect(orphanSaved.historyId).toBeNull();

    // Update & clear notes
    const updated = savedRepo.update(saved.id, { notes: "Updated note" });
    expect(updated?.notes).toBe("Updated note");

    const cleared = savedRepo.update(saved.id, { notes: "   " });
    expect(cleared?.notes).toBeNull();

    expect(savedRepo.list({ limit: 50, offset: 0, q: "preempt" }).total).toBe(1);
    expect(savedRepo.deleteById(saved.id)).toBe(true);
    expect(savedRepo.getById(saved.id)).toBeNull();
    expect(historyRepo.deleteAll()).toBe(1);
  });
});
