import { mkdtempSync, rmSync } from "node:fs";
import os from "node:os";
import path from "node:path";

const REPO_ROOT = path.resolve(import.meta.dir, "..");
const BACKEND_DIR = path.join(REPO_ROOT, "backend");
const APPLE_DIR = path.join(REPO_ROOT, "apple");
const CLI_PATH = path.join(APPLE_DIR, ".build", "debug", "translater-cli");
const MAC_APP_PATH = path.join(APPLE_DIR, ".build", "debug", "TranslaterMac");

type GateStatus = "PASS" | "FAIL" | "SKIP";

interface GateResult {
  gate: string;
  name: string;
  status: GateStatus;
  durationMs: number;
  assertions: number;
  detail: string;
}

class AssertionCounter {
  public count = 0;

  assert(condition: unknown, message: string): asserts condition {
    this.count += 1;
    if (!condition) {
      throw new Error(`Assertion failed: ${message}`);
    }
  }

  equal<T>(actual: T, expected: T, label: string): void {
    this.count += 1;
    if (actual !== expected) {
      throw new Error(
        `Assertion failed (${label}): expected ${JSON.stringify(expected)}, got ${JSON.stringify(actual)}`
      );
    }
  }

  nonEmptyString(value: unknown, label: string): asserts value is string {
    this.count += 1;
    if (typeof value !== "string" || value.trim().length === 0) {
      throw new Error(
        `Assertion failed (${label}): expected non-empty string, got ${JSON.stringify(value)}`
      );
    }
  }
}

interface ManagedProcess {
  label: string;
  proc: Bun.Subprocess<"ignore", "pipe", "pipe">;
  stdoutTail: string[];
  stderrTail: string[];
}

const activeProcesses = new Set<ManagedProcess>();

function appendTail(tail: string[], chunk: string, maxLines = 40): void {
  const lines = chunk.split(/\r?\n/).filter((line) => line.length > 0);
  for (const line of lines) {
    tail.push(line);
    if (tail.length > maxLines) {
      tail.shift();
    }
  }
}

async function pumpStream(
  stream: ReadableStream<Uint8Array> | null,
  tail: string[]
): Promise<void> {
  if (!stream) return;
  const reader = stream.getReader();
  const decoder = new TextDecoder();
  try {
    while (true) {
      const { value, done } = await reader.read();
      if (done) break;
      if (value) {
        appendTail(tail, decoder.decode(value, { stream: true }));
      }
    }
  } catch {
    // Stream closed on termination
  } finally {
    reader.releaseLock();
  }
}

async function getFreePort(): Promise<number> {
  const probe = Bun.serve({
    port: 0,
    hostname: "127.0.0.1",
    fetch: () => new Response("ok"),
  });
  const port = probe.port;
  await probe.stop(true);
  if (!port || port <= 0) {
    throw new Error("Failed to allocate an ephemeral free port on 127.0.0.1");
  }
  return port;
}

async function stopManagedProcess(managed: ManagedProcess): Promise<void> {
  activeProcesses.delete(managed);
  try {
    if (managed.proc.exitCode === null) {
      managed.proc.kill("SIGTERM");
      const exited = await Promise.race([
        managed.proc.exited.then(() => true),
        Bun.sleep(2000).then(() => false),
      ]);
      if (!exited && managed.proc.exitCode === null) {
        managed.proc.kill("SIGKILL");
        await managed.proc.exited;
      }
    }
  } catch {
    // Best-effort cleanup
  }
}

async function spawnBackendServer(opts: {
  label: string;
  port: number;
  dbPath: string;
  secretsPath: string;
  provider: "mock" | "ollama";
}): Promise<ManagedProcess> {
  const proc = Bun.spawn(["bun", "run", "src/index.ts"], {
    cwd: BACKEND_DIR,
    stdin: "ignore",
    stdout: "pipe",
    stderr: "pipe",
    env: {
      ...process.env,
      HOST: "127.0.0.1",
      PORT: String(opts.port),
      TRANSLATER_DB_PATH: opts.dbPath,
      TRANSLATER_SECRETS_PATH: opts.secretsPath,
      TRANSLATER_PROVIDER: opts.provider,
      GEMINI_API_KEY: "",
    },
  });

  const managed: ManagedProcess = {
    label: opts.label,
    proc,
    stdoutTail: [],
    stderrTail: [],
  };
  activeProcesses.add(managed);

  void pumpStream(proc.stdout, managed.stdoutTail);
  void pumpStream(proc.stderr, managed.stderrTail);

  const baseUrl = `http://127.0.0.1:${opts.port}`;
  const deadline = Date.now() + 10_000;

  while (Date.now() < deadline) {
    if (proc.exitCode !== null) {
      throw new Error(
        `Backend '${opts.label}' exited early with code ${proc.exitCode}.\n` +
          `stdout:\n${managed.stdoutTail.join("\n")}\n` +
          `stderr:\n${managed.stderrTail.join("\n")}`
      );
    }

    try {
      const res = await fetch(`${baseUrl}/health`, {
        signal: AbortSignal.timeout(1000),
      });
      if (res.status === 200) {
        const body = (await res.json()) as { status?: string; db?: string };
        if (body.status === "ok" && body.db === "ok") {
          return managed;
        }
      }
    } catch {
      // Server not ready yet
    }

    await Bun.sleep(100);
  }

  await stopManagedProcess(managed);
  throw new Error(
    `Backend '${opts.label}' did not become healthy within 10s.\n` +
      `stdout:\n${managed.stdoutTail.join("\n")}\n` +
      `stderr:\n${managed.stderrTail.join("\n")}`
  );
}

async function runCmd(
  cmd: string[],
  cwd: string,
  timeoutMs = 120_000
): Promise<{ exitCode: number; stdout: string; stderr: string }> {
  const proc = Bun.spawn(cmd, {
    cwd,
    stdin: "ignore",
    stdout: "pipe",
    stderr: "pipe",
  });

  const timeoutHandle = setTimeout(() => {
    try {
      proc.kill("SIGKILL");
    } catch {
      // Ignore
    }
  }, timeoutMs);

  try {
    const [stdout, stderr, exitCode] = await Promise.all([
      new Response(proc.stdout).text(),
      new Response(proc.stderr).text(),
      proc.exited,
    ]);
    return { exitCode, stdout, stderr };
  } finally {
    clearTimeout(timeoutHandle);
  }
}

interface ParsedSseEvent {
  event: string;
  dataRaw: string;
  data: Record<string, unknown>;
}

async function fetchSseEvents(
  url: string,
  body: Record<string, unknown>
): Promise<{ status: number; contentType: string | null; events: ParsedSseEvent[] }> {
  const res = await fetch(url, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      Accept: "text/event-stream",
    },
    body: JSON.stringify(body),
  });

  const contentType = res.headers.get("content-type");
  if (!res.body) {
    throw new Error(`SSE response from ${url} had no body`);
  }

  const reader = res.body.getReader();
  const decoder = new TextDecoder();
  let buffer = "";
  const events: ParsedSseEvent[] = [];

  const flushFrame = (frame: string): void => {
    const trimmed = frame.trim();
    if (!trimmed) return;
    let eventName = "message";
    const dataLines: string[] = [];

    for (const line of trimmed.split("\n")) {
      if (line.startsWith(":")) continue;
      if (line.startsWith("event:")) {
        eventName = line.slice("event:".length).trim();
      } else if (line.startsWith("data:")) {
        dataLines.push(line.slice("data:".length).trimStart());
      }
    }

    if (dataLines.length === 0) return;
    const dataRaw = dataLines.join("\n");
    const parsed = JSON.parse(dataRaw) as Record<string, unknown>;
    events.push({ event: eventName, dataRaw, data: parsed });
  };

  try {
    while (true) {
      const { value, done } = await reader.read();
      if (done) break;
      buffer += decoder.decode(value, { stream: true }).replace(/\r\n/g, "\n");
      let sepIdx = buffer.indexOf("\n\n");
      while (sepIdx !== -1) {
        const frame = buffer.slice(0, sepIdx);
        buffer = buffer.slice(sepIdx + 2);
        flushFrame(frame);
        sepIdx = buffer.indexOf("\n\n");
      }
    }
    buffer += decoder.decode().replace(/\r\n/g, "\n");
    if (buffer.trim().length > 0) {
      flushFrame(buffer);
    }
  } finally {
    reader.releaseLock();
  }

  return { status: res.status, contentType, events };
}

function verifySseStreamContract(
  c: AssertionCounter,
  events: ParsedSseEvent[],
  expectedCached: boolean,
  expectedTargetLang: string,
  label: string
): void {
  c.assert(
    events.length >= 4,
    `${label}: expected at least 4 SSE events (meta, translation, >=1 delta, done), got ${events.length}`
  );
  c.equal(events[0]?.event, "meta", `${label}: first event must be 'meta'`);
  c.equal(events[0]?.data.cached, expectedCached, `${label}: meta.cached`);

  c.equal(events[1]?.event, "translation", `${label}: second event must be 'translation'`);
  c.nonEmptyString(
    events[1]?.data.directTranslation,
    `${label}: translation.directTranslation`
  );
  c.equal(
    events[1]?.data.targetLang,
    expectedTargetLang,
    `${label}: translation.targetLang`
  );
  c.equal(events[1]?.data.cached, expectedCached, `${label}: translation.cached`);

  const lastIdx = events.length - 1;
  c.equal(events[lastIdx]?.event, "done", `${label}: last event must be 'done'`);

  const middleEvents = events.slice(2, lastIdx);
  c.assert(
    middleEvents.length >= 1,
    `${label}: expected at least 1 explanation_delta event`
  );

  let combinedDeltas = "";
  for (let i = 0; i < middleEvents.length; i++) {
    const ev = middleEvents[i]!;
    c.equal(
      ev.event,
      "explanation_delta",
      `${label}: middle event #${i} must be 'explanation_delta'`
    );
    c.assert(
      typeof ev.data.delta === "string",
      `${label}: explanation_delta #${i} delta must be a string`
    );
    combinedDeltas += ev.data.delta as string;
  }

  const doneData = events[lastIdx]!.data;
  c.equal(doneData.targetLang, expectedTargetLang, `${label}: done.targetLang`);
  c.equal(doneData.cached, expectedCached, `${label}: done.cached`);
  c.nonEmptyString(doneData.contextualExplanation, `${label}: done.contextualExplanation`);
  c.equal(
    combinedDeltas,
    doneData.contextualExplanation as string,
    `${label}: concatenated explanation_delta equals done.contextualExplanation`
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

async function runGate(
  gate: string,
  name: string,
  fn: (c: AssertionCounter) => Promise<{ status?: GateStatus; detail: string }>
): Promise<GateResult> {
  const start = performance.now();
  const counter = new AssertionCounter();
  console.log(`\n==> [${gate}] ${name}`);
  try {
    const outcome = await fn(counter);
    const status = outcome.status ?? "PASS";
    const durationMs = Math.round(performance.now() - start);
    console.log(
      `    [${status}] ${name} (${counter.count} assertions, ${durationMs}ms) — ${outcome.detail}`
    );
    return {
      gate,
      name,
      status,
      durationMs,
      assertions: counter.count,
      detail: outcome.detail,
    };
  } catch (err) {
    const durationMs = Math.round(performance.now() - start);
    const message = err instanceof Error ? err.message : String(err);
    console.error(`    [FAIL] ${name} (${counter.count} assertions, ${durationMs}ms)`);
    console.error(`    ${message}`);
    return {
      gate,
      name,
      status: "FAIL",
      durationMs,
      assertions: counter.count,
      detail: message,
    };
  }
}

function printSummaryTable(results: GateResult[], totalDurationMs: number): void {
  console.log("\n======================================================================");
  console.log("TRANSLATER E2E VERIFICATION SUMMARY");
  console.log("======================================================================");
  for (const r of results) {
    const badge = `[${r.status}]`.padEnd(6);
    const gateCol = r.gate.padEnd(7);
    const timeCol = `${r.durationMs}ms`.padStart(8);
    const assertCol = `${r.assertions} checks`.padStart(10);
    console.log(`${badge} ${gateCol} ${r.name} | ${assertCol} | ${timeCol}`);
    if (r.status === "FAIL") {
      console.log(`       Reason: ${r.detail}`);
    } else if (r.status === "SKIP") {
      console.log(`       Info:   ${r.detail}`);
    }
  }
  console.log("----------------------------------------------------------------------");
  const passed = results.filter((r) => r.status === "PASS").length;
  const skipped = results.filter((r) => r.status === "SKIP").length;
  const failed = results.filter((r) => r.status === "FAIL").length;
  console.log(
    `Totals: ${passed} PASS, ${skipped} SKIP, ${failed} FAIL | Total time: ${totalDurationMs}ms`
  );
  console.log("======================================================================");
}

async function main(): Promise<void> {
  const overallStart = performance.now();
  const tempDir = mkdtempSync(path.join(os.tmpdir(), "translater-verify-"));
  const results: GateResult[] = [];
  let liveMockServer: ManagedProcess | null = null;
  let liveMockBaseUrl: string | null = null;

  console.log(`Translater Verification Harness`);
  console.log(`Repo Root: ${REPO_ROOT}`);
  console.log(`Temp Dir:  ${tempDir}`);

  try {
    // Gate 1: Backend Typecheck & Unit/Integration Suite
    results.push(
      await runGate("Gate 1", "Backend Typecheck & Unit/Integration Suite", async (c) => {
        const tsc = await runCmd(["bunx", "tsc", "--noEmit"], BACKEND_DIR);
        c.equal(
          tsc.exitCode,
          0,
          `bunx tsc --noEmit failed:\n${tsc.stdout}\n${tsc.stderr}`
        );

        const tests = await runCmd(["bun", "test"], BACKEND_DIR);
        c.equal(
          tests.exitCode,
          0,
          `bun test failed:\n${tests.stdout}\n${tests.stderr}`
        );

        const passMatch = (tests.stdout + tests.stderr).match(/(\d+)\s+pass/i);
        const testSummary = passMatch ? `${passMatch[1]} bun tests passed` : "bun test passed";
        return { detail: `tsc clean; ${testSummary}` };
      })
    );

    // Gate 2: Swift Core Build & Unit/OCR Suite
    results.push(
      await runGate("Gate 2", "Swift Core Build & Unit/OCR Suite", async (c) => {
        const build = await runCmd(["swift", "build"], APPLE_DIR, 180_000);
        c.equal(
          build.exitCode,
          0,
          `swift build failed:\n${build.stdout}\n${build.stderr}`
        );

        const test = await runCmd(["swift", "test"], APPLE_DIR, 180_000);
        c.equal(
          test.exitCode,
          0,
          `swift test failed:\n${test.stdout}\n${test.stderr}`
        );

        const swiftTestingMatch = (test.stdout + test.stderr).match(
          /Test run with\s+(\d+\s+tests?)/i
        );
        const xctestMatch = (test.stdout + test.stderr).match(
          /Executed\s+(\d+\s+tests?)/i
        );
        const matchText = swiftTestingMatch?.[1] ?? xctestMatch?.[1];
        const swiftSummary = matchText
          ? `swift build ok; ${matchText} passed`
          : "swift build & swift test passed";
        return { detail: swiftSummary };
      })
    );

    // Gate 3: Live Backend Server HTTP/SSE/SQLite Contract E2E
    results.push(
      await runGate("Gate 3", "Live Backend Server HTTP/SSE/SQLite Contract E2E", async (c) => {
        const port = await getFreePort();
        const dbPath = path.join(tempDir, "test.db");
        const secretsPath = path.join(tempDir, "secrets.json");

        liveMockServer = await spawnBackendServer({
          label: "mock-e2e-backend",
          port,
          dbPath,
          secretsPath,
          provider: "mock",
        });
        liveMockBaseUrl = `http://127.0.0.1:${port}`;

        // 1. /health
        const healthRes = await fetch(`${liveMockBaseUrl}/health`);
        c.equal(healthRes.status, 200, "GET /health status");
        const healthJson = (await healthRes.json()) as Record<string, unknown>;
        c.equal(healthJson.status, "ok", "health.status");
        c.equal(healthJson.db, "ok", "health.db");
        c.equal(healthJson.activeProvider, "mock", "health.activeProvider");

        // 2. /api/v1/openapi.json
        const openapiRes = await fetch(`${liveMockBaseUrl}/api/v1/openapi.json`);
        c.equal(openapiRes.status, 200, "GET /api/v1/openapi.json status");
        const openapiJson = (await openapiRes.json()) as {
          openapi?: string;
          paths?: Record<string, unknown>;
        };
        c.assert(
          typeof openapiJson.openapi === "string" && openapiJson.openapi.startsWith("3.1"),
          "OpenAPI version must be 3.1.x"
        );
        c.assert(Boolean(openapiJson.paths?.["/api/v1/translate"]), "OpenAPI has /api/v1/translate");
        c.assert(
          Boolean(openapiJson.paths?.["/api/v1/translate/stream"]),
          "OpenAPI has /api/v1/translate/stream"
        );
        c.assert(Boolean(openapiJson.paths?.["/api/v1/settings"]), "OpenAPI has /api/v1/settings");

        // 3. /api/v1/providers/status
        const statusRes = await fetch(`${liveMockBaseUrl}/api/v1/providers/status`);
        c.equal(statusRes.status, 200, "GET /api/v1/providers/status status");
        const statusJson = (await statusRes.json()) as {
          activeProvider?: string;
          configuredProvider?: string;
          providers?: Record<string, { available?: boolean }>;
        };
        c.equal(statusJson.activeProvider, "mock", "providers/status activeProvider");
        c.assert(Boolean(statusJson.providers?.gemini), "providers.gemini present");
        c.assert(Boolean(statusJson.providers?.ollama), "providers.ollama present");
        c.equal(statusJson.providers?.mock?.available, true, "providers.mock.available");

        // 4. Settings & Secret Hygiene
        const initSettingsRes = await fetch(`${liveMockBaseUrl}/api/v1/settings`);
        c.equal(initSettingsRes.status, 200, "initial GET /api/v1/settings");
        const initSettings = (await initSettingsRes.json()) as Record<string, unknown>;
        c.equal(initSettings.onboardingCompleted, false, "initial onboardingCompleted");
        c.equal(initSettings.hasGeminiApiKey, false, "initial hasGeminiApiKey");
        c.equal(initSettings.geminiApiKeyHint, null, "initial geminiApiKeyHint");

        const fakeApiKey = "AIzaSyTestFakeKey1234567890";
        const patchSettingsRes = await fetch(`${liveMockBaseUrl}/api/v1/settings`, {
          method: "PATCH",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({
            onboardingCompleted: true,
            targetLanguage: "Czech",
            geminiApiKey: fakeApiKey,
          }),
        });
        c.equal(patchSettingsRes.status, 200, "PATCH /api/v1/settings with fake key");
        const patchedSettingsRaw = await patchSettingsRes.text();
        c.assert(
          !patchedSettingsRaw.includes(fakeApiKey),
          "Raw geminiApiKey must NEVER appear in PATCH /api/v1/settings response"
        );
        const patchedSettings = JSON.parse(patchedSettingsRaw) as Record<string, unknown>;
        c.equal(patchedSettings.targetLanguage, "Czech", "patched targetLanguage");
        c.equal(patchedSettings.onboardingCompleted, true, "patched onboardingCompleted");
        c.equal(patchedSettings.hasGeminiApiKey, true, "patched hasGeminiApiKey");
        c.nonEmptyString(patchedSettings.geminiApiKeyHint, "patched geminiApiKeyHint");

        const getAfterKeyRes = await fetch(`${liveMockBaseUrl}/api/v1/settings`);
        c.equal(getAfterKeyRes.status, 200, "GET /api/v1/settings after setting key");
        const getAfterKeyRaw = await getAfterKeyRes.text();
        c.assert(
          !getAfterKeyRaw.includes(fakeApiKey),
          "Raw geminiApiKey must NEVER appear in GET /api/v1/settings response"
        );
        const getAfterKeyJson = JSON.parse(getAfterKeyRaw) as Record<string, unknown>;
        c.equal(getAfterKeyJson.hasGeminiApiKey, true, "GET hasGeminiApiKey");
        c.nonEmptyString(getAfterKeyJson.geminiApiKeyHint, "GET geminiApiKeyHint");
        c.assert(
          (getAfterKeyJson.geminiApiKeyHint as string).includes("..."),
          "GET geminiApiKeyHint must be masked"
        );

        const clearKeyRes = await fetch(`${liveMockBaseUrl}/api/v1/settings`, {
          method: "PATCH",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ geminiApiKey: null }),
        });
        c.equal(clearKeyRes.status, 200, "PATCH /api/v1/settings clearing geminiApiKey");
        const clearedSettings = (await clearKeyRes.json()) as Record<string, unknown>;
        c.equal(clearedSettings.hasGeminiApiKey, false, "cleared hasGeminiApiKey");
        c.equal(clearedSettings.geminiApiKeyHint, null, "cleared geminiApiKeyHint");

        // 5. POST /api/v1/translate caching + silent Czech inheritance
        const translateBody = {
          word: "serendipity",
          contextSentence: "Finding this cafe was pure serendipity.",
          contextType: "browser",
          targetLang: null,
        };
        const tr1Res = await fetch(`${liveMockBaseUrl}/api/v1/translate`, {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify(translateBody),
        });
        c.equal(tr1Res.status, 200, "POST /api/v1/translate #1");
        const tr1 = (await tr1Res.json()) as Record<string, unknown>;
        c.equal(tr1.targetLang, "Czech", "translate #1 inherited targetLang");
        c.equal(tr1.cached, false, "translate #1 cached=false");
        c.nonEmptyString(tr1.directTranslation, "translate #1 directTranslation");
        c.nonEmptyString(tr1.contextualExplanation, "translate #1 contextualExplanation");

        const tr2Res = await fetch(`${liveMockBaseUrl}/api/v1/translate`, {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify(translateBody),
        });
        c.equal(tr2Res.status, 200, "POST /api/v1/translate #2 (cache hit)");
        const tr2 = (await tr2Res.json()) as Record<string, unknown>;
        c.equal(tr2.targetLang, "Czech", "translate #2 targetLang");
        c.equal(tr2.cached, true, "translate #2 cached=true");
        c.equal(tr2.directTranslation, tr1.directTranslation, "translate #2 directTranslation");

        const tr3Res = await fetch(`${liveMockBaseUrl}/api/v1/translate`, {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ ...translateBody, forceRefresh: true }),
        });
        c.equal(tr3Res.status, 200, "POST /api/v1/translate #3 (forceRefresh)");
        const tr3 = (await tr3Res.json()) as Record<string, unknown>;
        c.equal(tr3.targetLang, "Czech", "translate #3 targetLang");
        c.equal(tr3.cached, false, "translate #3 cached=false");

        // 6. POST /api/v1/translate/stream SSE ordering (cache miss + cache hit)
        const streamBody = {
          word: "ephemeral",
          contextSentence: "Port allocations in tests are ephemeral.",
          contextType: "browser",
          targetLang: null,
        };
        const sseMiss = await fetchSseEvents(
          `${liveMockBaseUrl}/api/v1/translate/stream`,
          streamBody
        );
        c.equal(sseMiss.status, 200, "SSE cache miss HTTP status");
        c.assert(
          Boolean(sseMiss.contentType?.includes("text/event-stream")),
          `SSE content-type must include text/event-stream, got ${sseMiss.contentType}`
        );
        verifySseStreamContract(c, sseMiss.events, false, "Czech", "SSE miss");

        const sseHit = await fetchSseEvents(
          `${liveMockBaseUrl}/api/v1/translate/stream`,
          streamBody
        );
        c.equal(sseHit.status, 200, "SSE cache hit HTTP status");
        verifySseStreamContract(c, sseHit.events, true, "Czech", "SSE hit");

        // 7. History search, pagination, delete
        const searchRes = await fetch(
          `${liveMockBaseUrl}/api/v1/history?q=serendipity`
        );
        c.equal(searchRes.status, 200, "GET /api/v1/history?q=serendipity");
        const searchJson = (await searchRes.json()) as {
          items: Array<{ id: string; word: string }>;
          total: number;
        };
        c.assert(searchJson.total >= 3, "serendipity history total >= 3");
        c.assert(
          searchJson.items.every((item) => item.word.toLowerCase() === "serendipity"),
          "history search items match query"
        );

        const page0Res = await fetch(`${liveMockBaseUrl}/api/v1/history?limit=1&offset=0`);
        const page1Res = await fetch(`${liveMockBaseUrl}/api/v1/history?limit=1&offset=1`);
        c.equal(page0Res.status, 200, "history page 0");
        c.equal(page1Res.status, 200, "history page 1");
        const page0 = (await page0Res.json()) as { items: Array<{ id: string }>; total: number };
        const page1 = (await page1Res.json()) as { items: Array<{ id: string }>; total: number };
        c.equal(page0.items.length, 1, "page0 items length");
        c.equal(page1.items.length, 1, "page1 items length");
        c.assert(
          page0.items[0]!.id !== page1.items[0]!.id,
          "pagination offset=0 and offset=1 return distinct entries"
        );

        const deleteId = searchJson.items[0]!.id;
        const delHistRes = await fetch(`${liveMockBaseUrl}/api/v1/history/${deleteId}`, {
          method: "DELETE",
        });
        c.equal(delHistRes.status, 200, "DELETE /api/v1/history/:id");
        const delHistJson = (await delHistRes.json()) as { deleted: boolean; id: string };
        c.equal(delHistJson.deleted, true, "history delete response deleted=true");
        c.equal(delHistJson.id, deleteId, "history delete response id");

        const afterDelRes = await fetch(`${liveMockBaseUrl}/api/v1/history?q=serendipity`);
        const afterDelJson = (await afterDelRes.json()) as { total: number };
        c.equal(
          afterDelJson.total,
          searchJson.total - 1,
          "history total decremented after delete"
        );

        // 7b. History PATCH direct edit, in-place re-translate, and 404 check
        const histCountBeforePatchRes = await fetch(`${liveMockBaseUrl}/api/v1/history?limit=1`);
        const histCountBeforePatch = ((await histCountBeforePatchRes.json()) as { total: number }).total;

        const directEditRes = await fetch(`${liveMockBaseUrl}/api/v1/history/${tr2.id}`, {
          method: "PATCH",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({
            word: "serendipity-edited",
            directTranslation: "upravený překlad",
            contextSentence: "Edited context.",
          }),
        });
        c.equal(directEditRes.status, 200, "PATCH /api/v1/history/:id direct edit");
        const directEdited = (await directEditRes.json()) as Record<string, unknown>;
        c.equal(directEdited.id, tr2.id, "direct edit preserves id");
        c.equal(directEdited.word, "serendipity-edited", "direct edit updated word");
        c.equal(directEdited.directTranslation, "upravený překlad", "direct edit updated directTranslation");

        const retranslateEditRes = await fetch(`${liveMockBaseUrl}/api/v1/history/${tr2.id}`, {
          method: "PATCH",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({
            word: "pulled",
            contextSentence: "He pulled it off!",
            retranslate: true,
          }),
        });
        c.equal(retranslateEditRes.status, 200, "PATCH /api/v1/history/:id retranslate");
        const retranslatedHist = (await retranslateEditRes.json()) as Record<string, unknown>;
        c.equal(retranslatedHist.id, tr2.id, "retranslate preserves id");
        c.equal(retranslatedHist.word, "pulled", "retranslate updated word");
        c.equal(retranslatedHist.directTranslation, "zvládl / dokázal", "retranslate updated translation");

        const histCountAfterPatchRes = await fetch(`${liveMockBaseUrl}/api/v1/history?limit=1`);
        const histCountAfterPatch = ((await histCountAfterPatchRes.json()) as { total: number }).total;
        c.equal(histCountAfterPatch, histCountBeforePatch, "in-place history edit does not duplicate rows");

        const patchMissingHistRes = await fetch(`${liveMockBaseUrl}/api/v1/history/nonexistent-id`, {
          method: "PATCH",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ word: "pulled" }),
        });
        c.equal(patchMissingHistRes.status, 404, "404 on missing history entry PATCH");

        // 8. Saved words CRUD
        const createSavedRes = await fetch(`${liveMockBaseUrl}/api/v1/saved`, {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({
            historyId: tr1.id,
            word: "serendipity",
            contextSentence: "Finding this cafe was pure serendipity.",
            sourceLang: "English",
            directTranslation: "šťastná náhoda",
            contextualExplanation: "Finding something good without looking for it.",
            notes: "Initial note",
          }),
        });
        c.equal(createSavedRes.status, 201, "POST /api/v1/saved");
        const createdSaved = (await createSavedRes.json()) as {
          id: string;
          targetLang: string;
          notes: string | null;
        };
        c.nonEmptyString(createdSaved.id, "saved.id");
        c.equal(createdSaved.targetLang, "Czech", "saved inherited targetLang");

        const listSavedRes = await fetch(`${liveMockBaseUrl}/api/v1/saved`);
        c.equal(listSavedRes.status, 200, "GET /api/v1/saved");
        const listSaved = (await listSavedRes.json()) as {
          items: Array<{ id: string }>;
          total: number;
        };
        c.assert(
          listSaved.items.some((item) => item.id === createdSaved.id),
          "saved list includes newly created word"
        );

        const patchSavedRes = await fetch(
          `${liveMockBaseUrl}/api/v1/saved/${createdSaved.id}`,
          {
            method: "PATCH",
            headers: { "Content-Type": "application/json" },
            body: JSON.stringify({ notes: "Updated contextual note" }),
          }
        );
        c.equal(patchSavedRes.status, 200, "PATCH /api/v1/saved/:id");
        const patchedSaved = (await patchSavedRes.json()) as { notes: string | null };
        c.equal(patchedSaved.notes, "Updated contextual note", "saved updated notes");

        const delSavedRes = await fetch(
          `${liveMockBaseUrl}/api/v1/saved/${createdSaved.id}`,
          { method: "DELETE" }
        );
        c.equal(delSavedRes.status, 200, "DELETE /api/v1/saved/:id");
        const delSaved = (await delSavedRes.json()) as { deleted: boolean; id: string };
        c.equal(delSaved.deleted, true, "saved deleted=true");

        const afterSavedListRes = await fetch(`${liveMockBaseUrl}/api/v1/saved`);
        const afterSavedList = (await afterSavedListRes.json()) as {
          items: Array<{ id: string }>;
        };
        c.assert(
          !afterSavedList.items.some((item) => item.id === createdSaved.id),
          "deleted saved word absent from GET /api/v1/saved"
        );

        // 9. 400 validation errors
        const emptyWordRes = await fetch(`${liveMockBaseUrl}/api/v1/translate`, {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ word: "" }),
        });
        c.equal(emptyWordRes.status, 400, "400 on empty word");

        const malformedJsonRes = await fetch(`${liveMockBaseUrl}/api/v1/translate`, {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: "{malformed",
        });
        c.equal(malformedJsonRes.status, 400, "400 on malformed JSON");

        const badOllamaUrlRes = await fetch(`${liveMockBaseUrl}/api/v1/settings`, {
          method: "PATCH",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({ ollamaBaseUrl: "ftp://127.0.0.1:11434" }),
        });
        c.equal(badOllamaUrlRes.status, 400, "400 on invalid ollamaBaseUrl");

        return {
          detail: `Live server on :${port} verified (settings secret hygiene, caching, SSE miss+hit, history, saved CRUD, 400s)`,
        };
      })
    );

    // Gate 4: Real Apple Vision OCR -> Live Backend Full-Stack E2E Proof
    results.push(
      await runGate("Gate 4", "Real Apple Vision OCR -> Live Backend E2E", async (c) => {
        c.assert(
          liveMockBaseUrl !== null,
          "Live mock backend from Gate 3 must be running for Gate 4"
        );

        // 1. CLI health check
        const cliHealth = await runCmd(
          [CLI_PATH, "health", "--api", liveMockBaseUrl],
          REPO_ROOT
        );
        c.equal(
          cliHealth.exitCode,
          0,
          `translater-cli health failed:\n${cliHealth.stdout}\n${cliHealth.stderr}`
        );
        const healthParsed = JSON.parse(cliHealth.stdout) as { status?: string };
        c.equal(healthParsed.status, "ok", "CLI health.status");

        const fixtures = [
          {
            name: "fixture-1-single-line-phrasal.png",
            text: "I can't believe he pulled it off at the last minute!",
            targetWord: "pulled",
            expectedTokens: ["believe", "pulled", "last", "minute"],
          },
          {
            name: "fixture-2-two-line-wrapped.png",
            text: "Even though the forecast looked grim,\nthey decided to push through anyway.",
            targetWord: "grim",
            expectedTokens: ["forecast", "grim", "decided", "anyway"],
          },
          {
            name: "fixture-3-technical-term.png",
            text: "The kernel scheduler preempts threads after their quantum expires.",
            targetWord: "preempts",
            expectedTokens: ["kernel", "scheduler", "preempts", "quantum"],
          },
        ];

        for (const fixture of fixtures) {
          const pngPath = path.join(tempDir, fixture.name);
          const renderRes = await runCmd(
            [
              CLI_PATH,
              "render-fixture",
              "--out",
              pngPath,
              "--text",
              fixture.text,
              "--target-word",
              fixture.targetWord,
            ],
            REPO_ROOT
          );
          c.equal(
            renderRes.exitCode,
            0,
            `render-fixture (${fixture.targetWord}) failed:\n${renderRes.stderr}`
          );

          const renderJson = JSON.parse(renderRes.stdout) as {
            cursorNormalizedTopLeft: { x: number; y: number };
          };
          const { x, y } = renderJson.cursorNormalizedTopLeft;
          c.assert(
            typeof x === "number" && typeof y === "number",
            `render-fixture coordinates valid for ${fixture.targetWord}`
          );

          const ocrRes = await runCmd(
            [
              CLI_PATH,
              "ocr-fixture",
              "--image",
              pngPath,
              "--x",
              String(x),
              "--y",
              String(y),
              "--translate",
              "--api",
              liveMockBaseUrl,
            ],
            REPO_ROOT
          );
          c.equal(
            ocrRes.exitCode,
            0,
            `ocr-fixture (${fixture.targetWord}) failed:\n${ocrRes.stdout}\n${ocrRes.stderr}`
          );

          const ocrJson = JSON.parse(ocrRes.stdout) as {
            word: string;
            contextSentence: string;
            tier: string;
            translation?: {
              targetLang: string;
              directTranslation: string;
              contextualExplanation: string;
            };
          };

          c.equal(
            ocrJson.word.toLowerCase(),
            fixture.targetWord,
            `OCR recognized word (${fixture.targetWord})`
          );
          c.equal(ocrJson.tier, "visionOCR", `OCR tier (${fixture.targetWord})`);

          const sentenceLower = ocrJson.contextSentence.toLowerCase();
          for (const token of fixture.expectedTokens) {
            c.assert(
              sentenceLower.includes(token),
              `OCR sentence for '${fixture.targetWord}' should contain token '${token}', got: ${JSON.stringify(ocrJson.contextSentence)}`
            );
          }

          c.assert(
            Boolean(ocrJson.translation),
            `OCR translation payload present for '${fixture.targetWord}'`
          );
          c.equal(
            ocrJson.translation!.targetLang,
            "Czech",
            `OCR translation inherited targetLang=Czech for '${fixture.targetWord}'`
          );
          c.nonEmptyString(
            ocrJson.translation!.directTranslation,
            `OCR directTranslation (${fixture.targetWord})`
          );
          c.nonEmptyString(
            ocrJson.translation!.contextualExplanation,
            `OCR contextualExplanation (${fixture.targetWord})`
          );
        }

        // Verify all 3 OCR translations persisted in SQLite history
        const histRes = await fetch(`${liveMockBaseUrl}/api/v1/history?limit=10`);
        c.equal(histRes.status, 200, "GET /api/v1/history?limit=10 after OCR");
        const histJson = (await histRes.json()) as {
          items: Array<{ word: string; contextType: string; targetLang: string }>;
        };
        for (const expectedWord of ["pulled", "grim", "preempts"]) {
          c.assert(
            histJson.items.some(
              (item) =>
                item.word.toLowerCase() === expectedWord &&
                item.targetLang === "Czech"
            ),
            `SQLite history includes OCR-translated word '${expectedWord}'`
          );
        }

        return {
          detail:
            "3 Vision OCR fixtures (single-line, two-line, technical) translated silently to Czech and persisted in SQLite",
        };
      })
    );

    if (liveMockServer) {
      await stopManagedProcess(liveMockServer);
      liveMockServer = null;
    }

    // Gate 5: Optional Live Ollama Smoke Probe
    results.push(
      await runGate("Gate 5", "Optional Live Ollama Smoke Probe", async (c) => {
        let tagsData: { models?: Array<{ name?: string; model?: string }> } | null = null;
        try {
          const probe = await fetch("http://127.0.0.1:11434/api/tags", {
            signal: AbortSignal.timeout(1500),
          });
          if (!probe.ok) {
            return {
              status: "SKIP",
              detail: `Ollama returned HTTP ${probe.status}; skipping live Ollama probe`,
            };
          }
          tagsData = (await probe.json()) as {
            models?: Array<{ name?: string; model?: string }>;
          };
        } catch {
          return {
            status: "SKIP",
            detail: "Ollama not reachable at 127.0.0.1:11434; skipping",
          };
        }

        const models = (tagsData?.models ?? [])
          .map((m) => m.name ?? m.model ?? "")
          .filter((name) => name.trim().length > 0 && !isEmbeddingModel(name));

        if (models.length === 0) {
          return {
            status: "SKIP",
            detail: "Ollama reachable, but no non-embedding chat models are installed; skipping",
          };
        }

        const ollamaPort = await getFreePort();
        const ollamaServer = await spawnBackendServer({
          label: "ollama-smoke-backend",
          port: ollamaPort,
          dbPath: path.join(tempDir, "ollama-test.db"),
          secretsPath: path.join(tempDir, "ollama-secrets.json"),
          provider: "ollama",
        });

        try {
          const translateRes = await fetch(
            `http://127.0.0.1:${ollamaPort}/api/v1/translate`,
            {
              method: "POST",
              headers: { "Content-Type": "application/json" },
              body: JSON.stringify({
                word: "pulled",
                contextSentence: "He pulled it off at the last minute.",
                contextType: "video",
                targetLang: "Czech",
              }),
              signal: AbortSignal.timeout(35_000),
            }
          );

          c.equal(translateRes.status, 200, "Ollama POST /api/v1/translate HTTP 200");
          const payload = (await translateRes.json()) as Record<string, unknown>;
          c.equal(payload.provider, "ollama", "Ollama response provider");
          c.nonEmptyString(payload.directTranslation, "Ollama directTranslation");
          c.nonEmptyString(
            payload.contextualExplanation,
            "Ollama contextualExplanation"
          );

          return {
            detail: `Ollama live translation succeeded (model=${payload.model}, available=${models[0]})`,
          };
        } finally {
          await stopManagedProcess(ollamaServer);
        }
      })
    );

    // Gate 6: Real TranslaterMac App 3-Pass GUI/Onboarding/Shortcut E2E
    results.push(
      await runGate("Gate 6", "Real TranslaterMac App 3-Pass E2E", async (c) => {
        const appPort = await getFreePort();
        const appBackend = await spawnBackendServer({
          label: "mac-app-e2e-backend",
          port: appPort,
          dbPath: path.join(tempDir, "mac-e2e.db"),
          secretsPath: path.join(tempDir, "mac-e2e-secrets.json"),
          provider: "mock",
        });

        try {
          const e2eRes = await runCmd(
            [
              MAC_APP_PATH,
              "-e2eTest",
              "1",
              "-backendURL",
              `http://127.0.0.1:${appPort}`,
            ],
            REPO_ROOT,
            60_000
          );
          c.equal(
            e2eRes.exitCode,
            0,
            `TranslaterMac -e2eTest exited with ${e2eRes.exitCode}:\n${e2eRes.stdout}\n${e2eRes.stderr}`
          );
          for (const marker of [
            "[PASS] Pass 1",
            "[PASS] Pass 2",
            "[PASS] Pass 3",
            "ALL 3 E2E PASSES SUCCEEDED",
          ]) {
            c.assert(
              e2eRes.stdout.includes(marker),
              `Expected '${marker}' in TranslaterMac -e2eTest output, got:\n${e2eRes.stdout}`
            );
          }

          return {
            detail: "3 consecutive TranslaterMac E2E passes succeeded against live backend (onboarding, presets, Shift+Option recording, Settings, lookup)",
          };
        } finally {
          await stopManagedProcess(appBackend);
        }
      })
    );
  } finally {
    for (const proc of [...activeProcesses]) {
      await stopManagedProcess(proc);
    }
    try {
      rmSync(tempDir, { recursive: true, force: true });
    } catch {
      // Best-effort temp cleanup
    }
  }

  const totalDurationMs = Math.round(performance.now() - overallStart);
  printSummaryTable(results, totalDurationMs);

  const hasFailure = results.some((r) => r.status === "FAIL");
  process.exit(hasFailure ? 1 : 0);
}

await main();
