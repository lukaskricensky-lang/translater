import { mkdirSync } from "node:fs";
import os from "node:os";
import path from "node:path";
import { Database } from "bun:sqlite";

export function resolveDefaultDbPath(): string {
  const fromEnv = process.env.TRANSLATER_DB_PATH?.trim();
  if (fromEnv && fromEnv.length > 0) {
    return fromEnv;
  }
  return path.join(os.homedir(), ".translater", "translater.db");
}

interface Migration {
  version: number;
  name: string;
  up: (db: Database) => void;
}

const MIGRATIONS: Migration[] = [
  {
    version: 1,
    name: "initial_schema",
    up: (db) => {
      const now = new Date().toISOString();

      db.exec(`
        CREATE TABLE IF NOT EXISTS settings (
          id INTEGER PRIMARY KEY CHECK (id = 1),
          onboarding_completed INTEGER NOT NULL DEFAULT 0,
          target_language TEXT NOT NULL DEFAULT 'English',
          source_language TEXT NOT NULL DEFAULT 'auto',
          provider TEXT NOT NULL DEFAULT 'auto',
          gemini_model TEXT NOT NULL DEFAULT 'auto-flash',
          ollama_model TEXT NOT NULL DEFAULT 'auto',
          ollama_base_url TEXT NOT NULL DEFAULT 'http://127.0.0.1:11434',
          fallback_to_ollama INTEGER NOT NULL DEFAULT 1,
          explanation_style TEXT NOT NULL DEFAULT 'concise',
          shortcut TEXT NOT NULL DEFAULT 'Option+Space',
          board_side TEXT NOT NULL DEFAULT 'right',
          updated_at TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS translation_cache (
          cache_key TEXT PRIMARY KEY,
          payload_json TEXT NOT NULL,
          created_at TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS history (
          id TEXT PRIMARY KEY,
          word TEXT NOT NULL,
          context_sentence TEXT NOT NULL,
          context_type TEXT NOT NULL,
          source_lang TEXT NOT NULL,
          target_lang TEXT NOT NULL,
          direct_translation TEXT NOT NULL,
          payload_json TEXT NOT NULL,
          created_at TEXT NOT NULL
        );

        CREATE INDEX IF NOT EXISTS idx_history_created_at
          ON history(created_at DESC);

        CREATE INDEX IF NOT EXISTS idx_history_word
          ON history(word COLLATE NOCASE);

        CREATE TABLE IF NOT EXISTS saved_words (
          id TEXT PRIMARY KEY,
          history_id TEXT NULL REFERENCES history(id) ON DELETE SET NULL,
          word TEXT NOT NULL,
          context_sentence TEXT NOT NULL,
          source_lang TEXT NOT NULL,
          target_lang TEXT NOT NULL,
          direct_translation TEXT NOT NULL,
          contextual_explanation TEXT NOT NULL,
          notes TEXT NULL,
          created_at TEXT NOT NULL
        );

        CREATE INDEX IF NOT EXISTS idx_saved_words_created_at
          ON saved_words(created_at DESC);

        CREATE INDEX IF NOT EXISTS idx_saved_words_word
          ON saved_words(word COLLATE NOCASE);
      `);

      db.query(
        `INSERT OR IGNORE INTO settings (id, updated_at) VALUES (1, ?)`
      ).run(now);
    },
  },
];

export function runMigrations(db: Database): void {
  db.exec(`
    CREATE TABLE IF NOT EXISTS schema_migrations (
      version INTEGER PRIMARY KEY,
      name TEXT NOT NULL,
      applied_at TEXT NOT NULL
    );
  `);

  const appliedRows = db
    .query<{ version: number }, []>(`SELECT version FROM schema_migrations`)
    .all();
  const applied = new Set(appliedRows.map((row) => row.version));

  for (const migration of MIGRATIONS) {
    if (applied.has(migration.version)) continue;

    const tx = db.transaction(() => {
      migration.up(db);
      db.query(
        `INSERT INTO schema_migrations (version, name, applied_at) VALUES (?, ?, ?)`
      ).run(migration.version, migration.name, new Date().toISOString());
    });
    tx();
  }
}

export function initDatabase(dbPath?: string): Database {
  const resolvedPath = dbPath ?? resolveDefaultDbPath();
  if (resolvedPath !== ":memory:") {
    mkdirSync(path.dirname(resolvedPath), { recursive: true });
  }

  const db = new Database(resolvedPath, { create: true });
  db.exec(`PRAGMA journal_mode = WAL;`);
  db.exec(`PRAGMA foreign_keys = ON;`);
  db.exec(`PRAGMA busy_timeout = 5000;`);

  runMigrations(db);
  return db;
}
