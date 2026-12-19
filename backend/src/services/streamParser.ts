export interface ParsedTranslationHeader {
  directTranslation: string;
  lemma: string | null;
  partOfSpeech: string | null;
  sourceLang: string;
  pronunciation: string | null;
  literalVsContextual: string | null;
  grammarNote: string | null;
}

export interface ParsedTranslationFields extends ParsedTranslationHeader {
  contextualExplanation: string;
}

export interface StreamParserCallbacks {
  onTranslationReady?: (header: ParsedTranslationHeader) => void;
  onExplanationDelta?: (delta: string) => void;
}

export interface StreamParserDefaults {
  word: string;
  sourceLang: string;
  targetLang: string;
}

type FieldKey =
  | "directTranslation"
  | "lemma"
  | "partOfSpeech"
  | "sourceLang"
  | "pronunciation"
  | "literalVsContextual"
  | "grammarNote"
  | "contextualExplanation";

const TAG_MAP: Record<string, FieldKey> = {
  DIRECT: "directTranslation",
  DIRECT_TRANSLATION: "directTranslation",
  TRANSLATION: "directTranslation",
  LEMMA: "lemma",
  BASE_FORM: "lemma",
  POS: "partOfSpeech",
  PART_OF_SPEECH: "partOfSpeech",
  SOURCE_LANG: "sourceLang",
  SOURCE_LANGUAGE: "sourceLang",
  PRONUNCIATION: "pronunciation",
  IPA: "pronunciation",
  LITERAL_VS_CONTEXTUAL: "literalVsContextual",
  LITERAL_VS_CONTEXT: "literalVsContextual",
  GRAMMAR: "grammarNote",
  GRAMMAR_NOTE: "grammarNote",
  EXPLANATION: "contextualExplanation",
  CONTEXTUAL_EXPLANATION: "contextualExplanation",
};

const TAG_NAMES = Object.keys(TAG_MAP);

const EMPTY_SENTINELS = new Set([
  "",
  "none",
  "n/a",
  "na",
  "null",
  "nil",
  "-",
  "—",
  "–",
  "not applicable",
]);

function normalizeNullable(value: string | null | undefined): string | null {
  if (value === undefined || value === null) return null;
  const trimmed = value.trim();
  if (EMPTY_SENTINELS.has(trimmed.toLowerCase())) {
    return null;
  }
  return trimmed;
}

function stripLineDecorators(raw: string): string {
  return raw
    .trimStart()
    .replace(/^(?:[-*>+]|\d+\.|#{1,6})\s+/, "")
    .trimStart();
}

function isFenceLine(raw: string): boolean {
  return raw.trim().startsWith("```");
}

function parseTagLine(
  rawLine: string
): { field: FieldKey; value: string } | null {
  const cleaned = stripLineDecorators(rawLine);
  const match = cleaned.match(
    /^(?:\*{1,2}|_{1,2}|`)?\s*([A-Za-z][A-Za-z_ ]{1,28}?)\s*(?:\*{1,2}|_{1,2}|`)?\s*:\s*(?:\*{1,2}|_{1,2}|`)?\s*(.*)$/
  );
  if (!match) return null;

  const rawKey = match[1].trim().toUpperCase().replace(/\s+/g, "_");
  const field = TAG_MAP[rawKey];
  if (!field) return null;

  const rawValue = match[2] ?? "";
  return { field, value: rawValue };
}

function couldBeTagOrFencePrefix(buf: string): boolean {
  const cleaned = stripLineDecorators(buf);
  if (cleaned.length === 0) return true;
  if (cleaned.startsWith("`")) {
    return cleaned.length <= 4;
  }

  if (cleaned.includes(":")) {
    return parseTagLine(buf) !== null;
  }

  const withoutOpeningFormatting = cleaned
    .replace(/^(?:\*{1,2}|_{1,2}|`)\s*/, "")
    .replace(/(?:\*{1,2}|_{1,2}|`)+$/, "");
  if (withoutOpeningFormatting.length === 0) return true;

  const candidate = withoutOpeningFormatting.toUpperCase().replace(/\s+/g, "_");
  if (!/^[A-Z_]+$/.test(candidate)) {
    return false;
  }
  return TAG_NAMES.some((tag) => tag.startsWith(candidate));
}

function stripTrailingClosingMarkers(text: string): string {
  return text.replace(/\*{1,2}$/, "").trim();
}

export class TaggedStreamParser {
  private mode: "header" | "explanation" = "header";
  private pendingCr = false;
  private lineBuffer = "";
  private pendingExplanationLine = "";
  private explanationAtLineStart = false;
  private pendingNewlines = 0;
  private explanationStartedContent = false;
  private translationReadyEmitted = false;
  private hasSeenAnyTag = false;
  private lastHeaderField: Exclude<FieldKey, "contextualExplanation"> | null =
    null;

  private readonly rawChunks: string[] = [];
  private readonly extraLines: string[] = [];

  private fields: {
    directTranslation: string;
    lemma: string | null;
    partOfSpeech: string | null;
    sourceLang: string;
    pronunciation: string | null;
    literalVsContextual: string | null;
    grammarNote: string | null;
    contextualExplanation: string;
  } = {
    directTranslation: "",
    lemma: null,
    partOfSpeech: null,
    sourceLang: "",
    pronunciation: null,
    literalVsContextual: null,
    grammarNote: null,
    contextualExplanation: "",
  };

  constructor(private readonly callbacks: StreamParserCallbacks = {}) {}

  push(chunk: string): void {
    if (!chunk) return;
    const normalized = this.normalizeChunkNewlines(chunk);
    if (!normalized) return;

    this.rawChunks.push(normalized);

    if (this.mode === "header") {
      this.processHeaderText(normalized);
    } else {
      this.processExplanationText(normalized);
    }
  }

  private normalizeChunkNewlines(chunk: string): string {
    let out = "";
    for (let i = 0; i < chunk.length; i++) {
      const ch = chunk[i];
      if (this.pendingCr) {
        this.pendingCr = false;
        if (ch === "\n") {
          out += "\n";
          continue;
        }
        out += "\n";
      }
      if (ch === "\r") {
        this.pendingCr = true;
      } else {
        out += ch;
      }
    }
    return out;
  }

  private processHeaderText(text: string): void {
    this.lineBuffer += text;

    while (this.mode === "header") {
      const nlIdx = this.lineBuffer.indexOf("\n");
      if (nlIdx === -1) {
        this.checkIncompleteHeaderForExplanationStart();
        break;
      }

      const completeLine = this.lineBuffer.slice(0, nlIdx);
      this.lineBuffer = this.lineBuffer.slice(nlIdx + 1);
      this.handleCompletedHeaderLine(completeLine);
    }
  }

  private checkIncompleteHeaderForExplanationStart(): void {
    const parsed = parseTagLine(this.lineBuffer);
    if (!parsed || parsed.field !== "contextualExplanation") {
      return;
    }

    const colonIdx = this.lineBuffer.indexOf(":");
    const afterColon = colonIdx >= 0 ? this.lineBuffer.slice(colonIdx + 1) : "";
    if (/^\s*[*_`]+$/.test(afterColon)) {
      return;
    }

    this.hasSeenAnyTag = true;
    this.lineBuffer = "";
    this.enterExplanationMode(parsed.value, false);
  }

  private handleCompletedHeaderLine(line: string): void {
    if (isFenceLine(line)) {
      return;
    }

    const parsed = parseTagLine(line);
    if (parsed) {
      this.hasSeenAnyTag = true;
      if (parsed.field === "contextualExplanation") {
        this.enterExplanationMode(parsed.value, true);
        if (this.lineBuffer.length > 0) {
          const rest = this.lineBuffer;
          this.lineBuffer = "";
          this.processExplanationText(rest);
        }
        return;
      }

      this.assignHeaderField(parsed.field, parsed.value);
      this.lastHeaderField = parsed.field;
      return;
    }

    const trimmed = line.trim();
    if (!trimmed) return;

    if (this.hasSeenAnyTag && this.lastHeaderField) {
      const current = this.fields[this.lastHeaderField];
      const combined = current ? `${current} ${trimmed}` : trimmed;
      this.assignHeaderField(this.lastHeaderField, combined);
    } else {
      this.extraLines.push(trimmed);
    }
  }

  private assignHeaderField(
    field: Exclude<FieldKey, "contextualExplanation">,
    rawValue: string
  ): void {
    const cleaned = stripTrailingClosingMarkers(rawValue);
    switch (field) {
      case "directTranslation":
        this.fields.directTranslation = cleaned;
        break;
      case "sourceLang":
        this.fields.sourceLang = cleaned;
        break;
      case "lemma":
        this.fields.lemma = normalizeNullable(cleaned);
        break;
      case "partOfSpeech":
        this.fields.partOfSpeech = normalizeNullable(cleaned);
        break;
      case "pronunciation":
        this.fields.pronunciation = normalizeNullable(cleaned);
        break;
      case "literalVsContextual":
        this.fields.literalVsContextual = normalizeNullable(cleaned);
        break;
      case "grammarNote":
        this.fields.grammarNote = normalizeNullable(cleaned);
        break;
    }
  }

  private enterExplanationMode(
    initialTail: string,
    endedWithNewline: boolean
  ): void {
    this.mode = "explanation";
    if (!this.translationReadyEmitted) {
      this.translationReadyEmitted = true;
      this.callbacks.onTranslationReady?.(this.buildHeaderSnapshot());
    }

    const cleanedTail = initialTail.replace(/^\s+/, "");
    if (cleanedTail.length > 0) {
      this.emitExplanationDelta(cleanedTail);
      if (endedWithNewline) {
        this.explanationAtLineStart = true;
        if (this.explanationStartedContent) {
          this.pendingNewlines += 1;
        }
      } else {
        this.explanationAtLineStart = false;
      }
    } else {
      this.explanationAtLineStart = endedWithNewline;
    }
  }

  private processExplanationText(text: string): void {
    let idx = 0;
    while (idx < text.length) {
      if (this.pendingExplanationLine.length > 0 || this.explanationAtLineStart) {
        const nlIdx = text.indexOf("\n", idx);
        if (nlIdx !== -1) {
          const line = this.pendingExplanationLine + text.slice(idx, nlIdx);
          this.pendingExplanationLine = "";
          idx = nlIdx + 1;
          this.explanationAtLineStart = true;

          if (isFenceLine(line)) {
            continue;
          }

          const parsed = parseTagLine(line);
          if (parsed) {
            if (parsed.field === "contextualExplanation") {
              const tail = parsed.value.replace(/^\s+/, "");
              if (tail) {
                this.emitExplanationDelta(tail);
                if (this.explanationStartedContent) {
                  this.pendingNewlines += 1;
                }
              }
            } else {
              this.assignHeaderField(parsed.field, parsed.value);
            }
            continue;
          }

          if (line.length > 0) {
            this.emitExplanationDelta(line);
          }
          if (this.explanationStartedContent) {
            this.pendingNewlines += 1;
          }
          continue;
        }

        this.pendingExplanationLine += text.slice(idx);
        idx = text.length;

        if (!couldBeTagOrFencePrefix(this.pendingExplanationLine)) {
          const flushed = this.pendingExplanationLine;
          this.pendingExplanationLine = "";
          this.explanationAtLineStart = false;
          this.emitExplanationDelta(flushed);
        }
      } else {
        const nlIdx = text.indexOf("\n", idx);
        if (nlIdx === -1) {
          this.emitExplanationDelta(text.slice(idx));
          idx = text.length;
        } else {
          const segment = text.slice(idx, nlIdx);
          if (segment.length > 0) {
            this.emitExplanationDelta(segment);
          }
          if (this.explanationStartedContent) {
            this.pendingNewlines += 1;
          }
          this.explanationAtLineStart = true;
          idx = nlIdx + 1;
        }
      }
    }
  }

  private emitExplanationDelta(delta: string): void {
    let normalized = delta;
    if (!this.explanationStartedContent) {
      normalized = normalized.replace(/^\s+/, "");
      if (normalized.length === 0) return;
      this.explanationStartedContent = true;
    } else if (this.pendingNewlines > 0) {
      normalized = `${"\n".repeat(this.pendingNewlines)}${normalized}`;
      this.pendingNewlines = 0;
    }

    this.fields.contextualExplanation += normalized;
    this.callbacks.onExplanationDelta?.(normalized);
  }

  private buildHeaderSnapshot(
    defaults?: StreamParserDefaults
  ): ParsedTranslationHeader {
    const fallbackWord = defaults?.word ?? "";
    const fallbackSource = defaults?.sourceLang ?? "auto";
    return {
      directTranslation: this.fields.directTranslation.trim() || fallbackWord,
      lemma: this.fields.lemma,
      partOfSpeech: this.fields.partOfSpeech,
      sourceLang:
        this.fields.sourceLang.trim() &&
        !EMPTY_SENTINELS.has(this.fields.sourceLang.trim().toLowerCase())
          ? this.fields.sourceLang.trim()
          : fallbackSource,
      pronunciation: this.fields.pronunciation,
      literalVsContextual: this.fields.literalVsContextual,
      grammarNote: this.fields.grammarNote,
    };
  }

  finalize(defaults: StreamParserDefaults): ParsedTranslationFields {
    if (this.pendingCr) {
      this.pendingCr = false;
      if (this.mode === "header") {
        this.processHeaderText("\n");
      } else {
        this.processExplanationText("\n");
      }
    }

    if (this.mode === "header" && this.lineBuffer.length > 0) {
      const leftover = this.lineBuffer;
      this.lineBuffer = "";
      this.handleCompletedHeaderLine(leftover);
    }

    if (this.mode === "explanation" && this.pendingExplanationLine.length > 0) {
      const leftover = this.pendingExplanationLine;
      this.pendingExplanationLine = "";
      if (!isFenceLine(leftover)) {
        const parsed = parseTagLine(leftover);
        if (parsed) {
          if (parsed.field === "contextualExplanation") {
            const tail = parsed.value.replace(/^\s+/, "");
            if (tail) this.emitExplanationDelta(tail);
          } else {
            this.assignHeaderField(parsed.field, parsed.value);
          }
        } else {
          this.emitExplanationDelta(leftover);
        }
      }
    }

    // Discard any trailing newlines at EOF
    this.pendingNewlines = 0;

    const rawFallback = this.rawChunks
      .join("")
      .split("\n")
      .filter((line) => !isFenceLine(line))
      .join("\n")
      .trim();

    if (!this.fields.directTranslation.trim()) {
      const sourceText =
        this.fields.contextualExplanation.trim() ||
        this.extraLines.join(" ").trim() ||
        rawFallback;
      if (sourceText) {
        const firstLine = sourceText.split("\n")[0]?.trim() ?? "";
        const firstSentence =
          firstLine.split(/(?<=[.!?])\s+/)[0]?.trim() ?? firstLine;
        this.fields.directTranslation =
          firstSentence.length > 120
            ? `${firstSentence.slice(0, 117).trim()}...`
            : firstSentence || defaults.word;
      } else {
        this.fields.directTranslation = defaults.word;
      }
    }

    const header = this.buildHeaderSnapshot(defaults);
    if (!this.translationReadyEmitted) {
      this.translationReadyEmitted = true;
      this.callbacks.onTranslationReady?.(header);
    }

    let finalExplanation = this.fields.contextualExplanation.trim();
    if (!finalExplanation) {
      finalExplanation =
        this.extraLines.join("\n").trim() ||
        (!this.hasSeenAnyTag ? rawFallback : "") ||
        header.literalVsContextual ||
        header.grammarNote ||
        `Contextual translation of "${defaults.word}" (${defaults.targetLang}): ${header.directTranslation}.`;

      this.fields.contextualExplanation = finalExplanation;
      this.callbacks.onExplanationDelta?.(finalExplanation);
    } else {
      this.fields.contextualExplanation = finalExplanation;
    }

    return {
      ...header,
      contextualExplanation: this.fields.contextualExplanation,
    };
  }
}
