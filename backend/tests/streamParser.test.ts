import { describe, expect, test } from "bun:test";
import {
  TaggedStreamParser,
  type ParsedTranslationHeader,
} from "../src/services/streamParser.ts";

describe("TaggedStreamParser", () => {
  test("parses structured output split across 1-char boundaries and emits header before explanation deltas", () => {
    const events: Array<{ type: string; data: unknown }> = [];
    const parser = new TaggedStreamParser({
      onTranslationReady: (header: ParsedTranslationHeader) => {
        events.push({ type: "translation", data: header });
      },
      onExplanationDelta: (delta: string) => {
        events.push({ type: "delta", data: delta });
      },
    });

    const fullText = [
      "DIRECT: zvládl / dokázal",
      "LEMMA: pull off",
      "POS: phrasal verb",
      "SOURCE_LANG: English",
      "PRONUNCIATION: /pʊld/",
      "LITERAL_VS_CONTEXTUAL: Literally 'táhl pryč'; here it means succeeding at something tough.",
      "GRAMMAR: Past simple tense split by 'it'.",
      "EXPLANATION: Here 'pulled' belongs to 'pull off', meaning he succeeded at the last moment.",
    ].join("\n");

    for (let i = 0; i < fullText.length; i++) {
      parser.push(fullText[i]!);
    }

    const finalized = parser.finalize({
      word: "pulled",
      sourceLang: "auto",
      targetLang: "Czech",
    });

    expect(events.length).toBeGreaterThan(2);
    expect(events[0]?.type).toBe("translation");
    expect((events[0]?.data as ParsedTranslationHeader).directTranslation).toBe(
      "zvládl / dokázal"
    );
    expect((events[0]?.data as ParsedTranslationHeader).lemma).toBe("pull off");

    const streamedExplanation = events
      .filter((e) => e.type === "delta")
      .map((e) => e.data as string)
      .join("");

    expect(streamedExplanation).toBe(
      "Here 'pulled' belongs to 'pull off', meaning he succeeded at the last moment."
    );
    expect(finalized).toEqual({
      directTranslation: "zvládl / dokázal",
      lemma: "pull off",
      partOfSpeech: "phrasal verb",
      sourceLang: "English",
      pronunciation: "/pʊld/",
      literalVsContextual:
        "Literally 'táhl pryč'; here it means succeeding at something tough.",
      grammarNote: "Past simple tense split by 'it'.",
      contextualExplanation:
        "Here 'pulled' belongs to 'pull off', meaning he succeeded at the last moment.",
    });
  });

  test("handles UTF-8 multi-byte characters decoded incrementally and CRLF across chunks", () => {
    const deltas: string[] = [];
    const parser = new TaggedStreamParser({
      onExplanationDelta: (d) => deltas.push(d),
    });

    const raw =
      "DIRECT: やり遂げた\r\nLEMMA: pull off\r\nPOS: 句動詞\r\nSOURCE_LANG: English\r\nPRONUNCIATION: none\r\nLITERAL_VS_CONTEXTUAL: none\r\nGRAMMAR: none\r\nEXPLANATION: Často znamená zvládnout něco obtížného 🎯.";
    const bytes = new TextEncoder().encode(raw);
    const decoder = new TextDecoder();

    // Feed 2 bytes at a time to split multi-byte UTF-8 sequences and \r\n boundaries
    for (let i = 0; i < bytes.length; i += 2) {
      const piece = decoder.decode(bytes.subarray(i, i + 2), { stream: true });
      parser.push(piece);
    }
    parser.push(decoder.decode());

    const res = parser.finalize({
      word: "pulled",
      sourceLang: "auto",
      targetLang: "Japanese",
    });

    expect(res.directTranslation).toBe("やり遂げた");
    expect(res.pronunciation).toBeNull();
    expect(res.literalVsContextual).toBeNull();
    expect(res.grammarNote).toBeNull();
    expect(res.contextualExplanation).toBe(
      "Často znamená zvládnout něco obtížného 🎯."
    );
    expect(deltas.join("")).toBe("Často znamená zvládnout něco obtížného 🎯.");
  });

  test("strips markdown decorations, skips code fences, and normalizes sentinel values to null", () => {
    const parser = new TaggedStreamParser();

    const chunks = [
      "```markdown\n",
      "- **DIRECT:** ponurý / chmurný\n",
      "* **LEMMA**: N/A\n",
      "1. **POS:** adjective\n",
      "> SOURCE_LANG: English\n",
      "**PRONUNCIATION:** —\n",
      "LITERAL_VS_CONTEXTUAL: null\n",
      "GRAMMAR: -\n",
      "**EXPLANATION:** Popisuje bezútěšnou situaci.\n",
      "```\n",
    ];

    for (const c of chunks) parser.push(c);

    const res = parser.finalize({
      word: "grim",
      sourceLang: "auto",
      targetLang: "Czech",
    });

    expect(res.directTranslation).toBe("ponurý / chmurný");
    expect(res.lemma).toBeNull();
    expect(res.partOfSpeech).toBe("adjective");
    expect(res.sourceLang).toBe("English");
    expect(res.pronunciation).toBeNull();
    expect(res.literalVsContextual).toBeNull();
    expect(res.grammarNote).toBeNull();
    expect(res.contextualExplanation).toBe("Popisuje bezútěšnou situaci.");
  });

  test("handles alternative tag ordering after EXPLANATION without leaking tags into explanation", () => {
    const deltas: string[] = [];
    const parser = new TaggedStreamParser({
      onExplanationDelta: (d) => deltas.push(d),
    });

    const lines = [
      "DIRECT: předchází",
      "EXPLANATION: Note: this verb means acting first to block something.",
      "It often appears in legal or technical contexts.",
      "GRAMMAR: 3rd person singular present simple.",
    ].join("\n");

    for (let i = 0; i < lines.length; i += 7) {
      parser.push(lines.slice(i, i + 7));
    }

    const res = parser.finalize({
      word: "preempts",
      sourceLang: "English",
      targetLang: "Czech",
    });

    expect(res.grammarNote).toBe("3rd person singular present simple.");
    expect(res.contextualExplanation).toBe(
      "Note: this verb means acting first to block something.\nIt often appears in legal or technical contexts."
    );
    expect(deltas.join("").trim()).toBe(res.contextualExplanation);
  });

  test("falls back gracefully on completely unstructured model output", () => {
    let headerCalls = 0;
    const deltas: string[] = [];
    const parser = new TaggedStreamParser({
      onTranslationReady: () => {
        headerCalls++;
      },
      onExplanationDelta: (d) => deltas.push(d),
    });

    parser.push("Zvládl to na poslední chvíli. ");
    parser.push("Frázové sloveso pull off znamená něco dokázat.");

    const res = parser.finalize({
      word: "pulled",
      sourceLang: "auto",
      targetLang: "Czech",
    });

    expect(headerCalls).toBe(1);
    expect(res.directTranslation).toBe("Zvládl to na poslední chvíli.");
    expect(res.contextualExplanation).toBe(
      "Zvládl to na poslední chvíli. Frázové sloveso pull off znamená něco dokázat."
    );
    expect(deltas.join("")).toBe(res.contextualExplanation);
    expect(res.sourceLang).toBe("auto");
  });
});
