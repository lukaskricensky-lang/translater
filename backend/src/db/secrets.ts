import { chmodSync, existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import os from "node:os";
import path from "node:path";

interface SecretsFilePayload {
  geminiApiKey?: string;
}

export interface SecretStoreOptions {
  secretsPath?: string;
  /**
   * Override process.env.GEMINI_API_KEY lookup.
   * Pass `null` in tests to isolate SecretStore from host environment variables.
   */
  envGeminiApiKey?: string | null;
}

export function maskApiKey(key: string | null | undefined): string | null {
  if (!key) return null;
  const trimmed = key.trim();
  if (trimmed.length === 0) return null;
  if (trimmed.length > 8) {
    return `${trimmed.slice(0, 4)}...${trimmed.slice(-4)}`;
  }
  if (trimmed.length > 2) {
    return `${trimmed.slice(0, 2)}...${trimmed.slice(-1)}`;
  }
  return "***";
}

export function resolveDefaultSecretsPath(): string {
  const fromEnv = process.env.TRANSLATER_SECRETS_PATH?.trim();
  if (fromEnv && fromEnv.length > 0) {
    return fromEnv;
  }
  return path.join(os.homedir(), ".translater", "secrets.json");
}

export class SecretStore {
  private readonly secretsPath: string;
  private readonly envGeminiApiKeyOverride: string | null | undefined;

  constructor(options: SecretStoreOptions = {}) {
    this.secretsPath = options.secretsPath ?? resolveDefaultSecretsPath();
    this.envGeminiApiKeyOverride = options.envGeminiApiKey;
  }

  getSecretsPath(): string {
    return this.secretsPath;
  }

  private getEnvGeminiApiKey(): string | null {
    const raw =
      this.envGeminiApiKeyOverride !== undefined
        ? this.envGeminiApiKeyOverride
        : process.env.GEMINI_API_KEY ?? null;
    if (!raw) return null;
    const trimmed = raw.trim();
    return trimmed.length > 0 ? trimmed : null;
  }

  private readFilePayload(): SecretsFilePayload {
    if (!existsSync(this.secretsPath)) {
      return {};
    }
    try {
      const raw = readFileSync(this.secretsPath, "utf8");
      const parsed = JSON.parse(raw) as unknown;
      if (parsed && typeof parsed === "object" && !Array.isArray(parsed)) {
        const record = parsed as Record<string, unknown>;
        return typeof record.geminiApiKey === "string"
          ? { geminiApiKey: record.geminiApiKey }
          : {};
      }
      return {};
    } catch {
      return {};
    }
  }

  getStoredGeminiApiKey(): string | null {
    const stored = this.readFilePayload().geminiApiKey;
    if (!stored) return null;
    const trimmed = stored.trim();
    return trimmed.length > 0 ? trimmed : null;
  }

  getGeminiApiKey(): string | null {
    return this.getEnvGeminiApiKey() ?? this.getStoredGeminiApiKey();
  }

  hasGeminiApiKey(): boolean {
    return this.getGeminiApiKey() !== null;
  }

  getGeminiApiKeyHint(): string | null {
    return maskApiKey(this.getGeminiApiKey());
  }

  setGeminiApiKey(key: string | null): void {
    const dir = path.dirname(this.secretsPath);
    mkdirSync(dir, { recursive: true, mode: 0o700 });

    const current = this.readFilePayload();
    const trimmed = key === null ? "" : key.trim();

    if (trimmed.length === 0) {
      delete current.geminiApiKey;
    } else {
      current.geminiApiKey = trimmed;
    }

    writeFileSync(this.secretsPath, `${JSON.stringify(current, null, 2)}\n`, {
      encoding: "utf8",
      mode: 0o600,
    });
    chmodSync(this.secretsPath, 0o600);
  }
}
