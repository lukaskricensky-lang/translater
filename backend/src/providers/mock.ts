import { TaggedStreamParser } from "../services/streamParser.ts";
import type {
  ProviderHealth,
  ProviderModelInfo,
  ProviderStreamCallbacks,
  ProviderTranslateInput,
  ProviderTranslateResult,
  TranslationProvider,
} from "./types.ts";

export const MOCK_MODEL_ID = "mock-contextual-v1";

interface MockEntry {
  direct: Record<string, string>;
  lemma: string | null;
  partOfSpeech: string;
  sourceLang: string;
  pronunciation: string;
  literalVsContextual: Record<string, string | null>;
  grammarNote: Record<string, string>;
  explanation: Record<string, string>;
}

const KNOWN_MOCK_ENTRIES: Record<string, MockEntry> = {
  pulled: {
    direct: {
      czech: "zvládl / dokázal",
      spanish: "lo logró / lo consiguió",
      german: "schaffte es / zog es durch",
      french: "a réussi / s'en est sorti",
      japanese: "やり遂げた / 成功させた",
      english: "succeeded / managed to do it",
    },
    lemma: "pull off",
    partOfSpeech: "phrasal verb",
    sourceLang: "English",
    pronunciation: "/pʊld/",
    literalVsContextual: {
      czech:
        "Doslova ‚táhl / strhl‘; ve frázovém slovese ‚pull it off‘ ale znamená úspěšně zvládnout něco náročného.",
      spanish:
        "Literalmente 'tiró / jaló'; en el verbo frasal 'pull it off' significa lograr algo difícil.",
      german:
        "Wörtlich ‚gezogen‘; im Phrasal Verb ‚pull it off‘ bedeutet es, etwas Schwieriges zu schaffen.",
      french:
        "Littéralement « tiré » ; dans le verbe à particule « pull it off », cela signifie réussir quelque chose de difficile.",
      japanese:
        "文字通りには『引いた』だが、句動詞 'pull it off' では難しいことを成し遂げるという意味になる。",
      english:
        "Literally 'drew/tugged'; inside the phrasal verb 'pull it off' it means succeeding at something difficult.",
    },
    grammarNote: {
      czech: "Minulý čas prostý frázového slovesa ‚pull off‘, rozděleného zájmenem ‚it‘.",
      spanish: "Pasado simple del verbo frasal 'pull off', separado por el pronombre 'it'.",
      german: "Simple Past des trennbaren Phrasal Verbs ‚pull off‘, getrennt durch das Pronomen ‚it‘.",
      french: "Prétérit du verbe à particule « pull off », séparé par le pronom « it ».",
      japanese: "句動詞 'pull off' の過去形で、目的語代名詞 'it' が間に挟まっている。",
      english: "Past simple tense of 'pull off', split by the object pronoun 'it'.",
    },
    explanation: {
      czech:
        "Zde ‚pulled‘ není samostatné sloveso ‚táhnout‘, ale součást idiomatického frázového slovesa ‚pull off‘. Ve spojení ‚pulled it off at the last minute‘ vyjadřuje úlevu a obdiv nad tím, že se mu to na poslední chvíli přece jen podařilo zvládnout.",
      spanish:
        "Aquí 'pulled' forma parte del verbo frasal idiomático 'pull off'. En 'pulled it off at the last minute', expresa que logró sacar adelante algo difícil justo a tiempo.",
      german:
        "Hier gehört ‚pulled‘ zum idiomatischen Phrasal Verb ‚pull off‘. Im Satz ‚pulled it off at the last minute‘ drückt es aus, dass jemand etwas Schwieriges doch noch rechtzeitig geschafft hat.",
      french:
        "Ici, « pulled » fait partie du verbe à particule idiomatique « pull off ». Dans « pulled it off at the last minute », cela exprime le fait d'avoir réussi un coup difficile à la dernière minute.",
      japanese:
        "ここでの 'pulled' は単なる『引っ張った』ではなく、イディオムの句動詞 'pull off' の一部です。土壇場で難しいことをうまくやり遂げたというニュアンスを表します。",
      english:
        "Here 'pulled' is part of the idiomatic phrasal verb 'pull off' rather than physical pulling. In this sentence it conveys relief and surprise that someone managed to succeed at the last moment.",
    },
  },
  grim: {
    direct: {
      czech: "ponurý / chmurný",
      spanish: "sombrío / desalentador",
      german: "düster / trostlos",
      french: "sombre / sinistre",
      japanese: "厳しい / 陰鬱な",
      english: "bleak / forbidding",
    },
    lemma: "grim",
    partOfSpeech: "adjective",
    sourceLang: "English",
    pronunciation: "/ɡrɪm/",
    literalVsContextual: {
      czech: "Vyjadřuje nejen temný vzhled, ale i vážnou, bezútěšnou situaci.",
      english: "Conveys bleakness and seriousness rather than simple sadness.",
    },
    grammarNote: {
      czech: "Přídavné jméno v základním stupni popisující náladu nebo vyhlídky.",
      english: "Base-form adjective describing atmosphere or outlook.",
    },
    explanation: {
      czech:
        "‚Grim‘ popisuje bezútěšnou, vážnou nebo hrozivě působící situaci či náladu. V kontextu podtrhuje, že vyhlídky nepůsobí vůbec optimisticky.",
      english:
        "'Grim' describes a bleak, stern, or discouraging situation or mood, signaling that the outlook feels harsh or unpromising.",
    },
  },
  preempts: {
    direct: {
      czech: "předchází / bere vítr z plachet",
      spanish: "se adelanta a / previene",
      german: "kommt zuvor / verhindert vorab",
      french: "devance / coupe l'herbe sous le pied",
      japanese: "先手を打って防ぐ",
      english: "anticipates and prevents / takes precedence over",
    },
    lemma: "preempt",
    partOfSpeech: "verb",
    sourceLang: "English",
    pronunciation: "/priːˈɛmpts/",
    literalVsContextual: {
      czech: "Doslova ‚získá přednost předem‘; v běžné větě znamená předejít námitce nebo převzít prioritu.",
      english: "Literally 'to acquire before others'; in discourse or systems it means acting first to block or supersede something.",
    },
    grammarNote: {
      czech: "3. osoba jednotného čísla přítomného času prostého (přechodné sloveso).",
      english: "Third-person singular present simple transitive verb.",
    },
    explanation: {
      czech:
        "‚Preempts‘ znamená zasáhnout dříve než druhá strana a tím její krok nebo námitku předem zneplatnit či nahradit něčím prioritnějším.",
      english:
        "'Preempts' means acting ahead of another event or argument in order to block, supersede, or neutralize it in advance.",
    },
  },
};

function langKey(targetLang: string): string {
  const lower = targetLang.trim().toLowerCase();
  if (lower.startsWith("cs") || lower.includes("czech") || lower.includes("češt")) {
    return "czech";
  }
  if (lower.startsWith("es") || lower.includes("span") || lower.includes("espa")) {
    return "spanish";
  }
  if (lower.startsWith("de") || lower.includes("germ") || lower.includes("deut")) {
    return "german";
  }
  if (lower.startsWith("fr") || lower.includes("fren") || lower.includes("fran")) {
    return "french";
  }
  if (lower.startsWith("ja") || lower.includes("japan") || lower.includes("日本")) {
    return "japanese";
  }
  if (lower.startsWith("en") || lower.includes("engl")) {
    return "english";
  }
  return lower;
}

function buildMockTaggedResponse(input: ProviderTranslateInput): string {
  const wordLower = input.word.trim().toLowerCase();
  const sentenceLower = input.contextSentence.toLowerCase();
  const targetKey = langKey(input.targetLang);

  const isPulledPhrasal =
    wordLower === "pulled" &&
    (sentenceLower.includes("off") || input.contextSentence.trim() === "");

  const entry =
    wordLower === "pulled"
      ? isPulledPhrasal
        ? KNOWN_MOCK_ENTRIES.pulled!
        : null
      : KNOWN_MOCK_ENTRIES[wordLower] ?? null;

  if (entry) {
    const direct =
      entry.direct[targetKey] ??
      `${entry.direct.english ?? input.word} (${input.targetLang})`;
    const litVsCtx =
      entry.literalVsContextual[targetKey] ??
      entry.literalVsContextual.english ??
      "none";
    const grammar =
      entry.grammarNote[targetKey] ??
      entry.grammarNote.english ??
      "none";
    const baseExplanation =
      entry.explanation[targetKey] ??
      entry.explanation.english ??
      `Contextual meaning of '${input.word}'.`;
    const detailedSuffix =
      input.explanationStyle === "detailed"
        ? ` In ${input.contextType} context${
            input.contextSentence ? ` ("${input.contextSentence.trim()}")` : ""
          }, this nuance shapes the speaker's emphasis.`
        : "";

    return [
      `DIRECT: ${direct}`,
      `LEMMA: ${entry.lemma ?? "none"}`,
      `POS: ${entry.partOfSpeech}`,
      `SOURCE_LANG: ${
        input.sourceLang && input.sourceLang !== "auto"
          ? input.sourceLang
          : entry.sourceLang
      }`,
      `PRONUNCIATION: ${entry.pronunciation}`,
      `LITERAL_VS_CONTEXTUAL: ${litVsCtx ?? "none"}`,
      `GRAMMAR: ${grammar}`,
      `EXPLANATION: ${baseExplanation}${detailedSuffix}`,
    ].join("\n");
  }

  const detectedSource =
    input.sourceLang && input.sourceLang !== "auto"
      ? input.sourceLang
      : "English";

  const genericDirect =
    targetKey === "czech"
      ? `${input.word} (překlad do češtiny)`
      : targetKey === "spanish"
        ? `${input.word} (traducción al español)`
        : targetKey === "german"
          ? `${input.word} (deutsche Übersetzung)`
          : targetKey === "french"
            ? `${input.word} (traduction française)`
            : targetKey === "japanese"
              ? `${input.word}（日本語訳）`
              : `${input.word} (${input.targetLang} translation)`;

  const genericExplanation =
    input.contextSentence.trim().length > 0
      ? `In the ${input.contextType} context "${input.contextSentence.trim()}", '${input.word}' conveys the contextual sense "${genericDirect}" in ${input.targetLang}.`
      : `'${input.word}' translates to "${genericDirect}" in ${input.targetLang}.`;

  const detailedExtra =
    input.explanationStyle === "detailed"
      ? " Pay attention to tone and neighboring words to distinguish literal dictionary usage from conversational nuance."
      : "";

  return [
    `DIRECT: ${genericDirect}`,
    `LEMMA: ${input.word.trim().toLowerCase()}`,
    `POS: word or phrase`,
    `SOURCE_LANG: ${detectedSource}`,
    `PRONUNCIATION: none`,
    `LITERAL_VS_CONTEXTUAL: none`,
    `GRAMMAR: Used in ${input.contextType} context.`,
    `EXPLANATION: ${genericExplanation}${detailedExtra}`,
  ].join("\n");
}

export class MockProvider implements TranslationProvider {
  public readonly name = "mock" as const;

  async listModels(): Promise<ProviderModelInfo[]> {
    return [
      {
        id: MOCK_MODEL_ID,
        displayName: "Mock Contextual Translator",
        recommended: true,
      },
    ];
  }

  async translate(
    input: ProviderTranslateInput,
    signal?: AbortSignal
  ): Promise<ProviderTranslateResult> {
    return this.translateStream(input, {}, signal);
  }

  async translateStream(
    input: ProviderTranslateInput,
    callbacks: ProviderStreamCallbacks,
    signal?: AbortSignal
  ): Promise<ProviderTranslateResult> {
    if (signal?.aborted) {
      throw new DOMException("Aborted", "AbortError");
    }

    const model = input.modelOverride?.trim() || MOCK_MODEL_ID;
    const raw = buildMockTaggedResponse(input);

    callbacks.onMeta?.({
      provider: "mock",
      model,
      cached: false,
    });

    const parser = new TaggedStreamParser({
      onTranslationReady: (header) => {
        callbacks.onTranslationReady?.({
          ...header,
          provider: "mock",
          model,
        });
      },
      onExplanationDelta: (delta) => {
        callbacks.onExplanationDelta?.(delta);
      },
    });

    const explanationTagIdx = raw.indexOf("EXPLANATION:");
    const headerPart =
      explanationTagIdx >= 0 ? raw.slice(0, explanationTagIdx) : raw;
    const explanationPart =
      explanationTagIdx >= 0 ? raw.slice(explanationTagIdx) : "";

    parser.push(headerPart);
    await Promise.resolve();

    if (explanationPart.length > 0) {
      const colonIdx = explanationPart.indexOf(":");
      const prefix = explanationPart.slice(0, colonIdx + 2);
      const rest = explanationPart.slice(colonIdx + 2);
      parser.push(prefix);

      const chunkSize = 18;
      for (let i = 0; i < rest.length; i += chunkSize) {
        if (signal?.aborted) {
          throw new DOMException("Aborted", "AbortError");
        }
        parser.push(rest.slice(i, i + chunkSize));
        await Promise.resolve();
      }
    }

    const fields = parser.finalize({
      word: input.word,
      sourceLang: input.sourceLang,
      targetLang: input.targetLang,
    });

    return {
      ...fields,
      provider: "mock",
      model,
    };
  }

  async healthCheck(): Promise<ProviderHealth> {
    return {
      provider: "mock",
      available: true,
      configured: true,
      activeModel: MOCK_MODEL_ID,
      models: await this.listModels(),
    };
  }
}
