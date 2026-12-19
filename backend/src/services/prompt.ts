import type { ContextType, ExplanationStyle } from "../domain/schemas.ts";

export interface PromptBuildInput {
  word: string;
  contextSentence: string;
  contextType: ContextType;
  sourceLang: string;
  targetLang: string;
  explanationStyle: ExplanationStyle;
}

export interface BuiltPrompt {
  systemPrompt: string;
  userPrompt: string;
}

const CONTEXT_TYPE_DESCRIPTIONS: Record<ContextType, string> = {
  video: "a video subtitle or transcript",
  browser: "a web page in a browser",
  app: "a desktop or mobile application",
  ocr: "OCR text captured from the screen",
  manual: "a manual user lookup",
};

export function buildTranslationPrompt(input: PromptBuildInput): BuiltPrompt {
  const styleGuidance =
    input.explanationStyle === "detailed"
      ? "Write 3 to 5 clear, insightful sentences covering literal vs. contextual meaning, idioms/phrasal verbs, tone/register, grammatical role, and practical nuance."
      : "Write 1 to 2 crisp, high-signal sentences explaining how the word works in this exact sentence (highlighting any idiom, phrasal verb, slang, or tone).";

  const systemPrompt = [
    "You are Translater, an expert bilingual contextual translation assistant.",
    `Your job is to translate the target word or phrase into ${input.targetLang} and explain how it actually functions inside its surrounding sentence.`,
    "Account for multi-word expressions, split phrasal verbs (e.g. 'pulled it off' -> 'pull off'), idioms, slang, register, and grammatical inflection.",
    `Write DIRECT, LITERAL_VS_CONTEXTUAL, GRAMMAR, and EXPLANATION in ${input.targetLang}.`,
    "",
    "Respond ONLY using the exact labeled lines below in this exact order.",
    "Do NOT wrap the response in markdown code fences, and do NOT add extra headings, preambles, or closing remarks.",
    "Put EXPLANATION last so it can stream live.",
    "",
    "DIRECT: <natural translation in the target language that fits this exact context>",
    "LEMMA: <dictionary base form or full phrasal verb/idiom, or 'none'>",
    "POS: <part of speech or construction such as 'phrasal verb', 'noun', 'adjective', or 'none'>",
    "SOURCE_LANG: <detected source language name in English, e.g. 'English', 'Japanese'>",
    "PRONUNCIATION: <IPA or concise phonetic guide, or 'none'>",
    "LITERAL_VS_CONTEXTUAL: <concise contrast between literal meaning and contextual meaning if they differ, otherwise 'none'>",
    "GRAMMAR: <brief note on tense, case, split construction, or register in this sentence, or 'none'>",
    `EXPLANATION: <${styleGuidance}>`,
  ].join("\n");

  const sourceHint =
    input.sourceLang && input.sourceLang !== "auto"
      ? `Declared source language: ${input.sourceLang}`
      : "Source language: auto-detect";

  const contextSection = input.contextSentence.trim()
    ? `Context sentence: "${input.contextSentence.trim()}"`
    : "Context sentence: (none provided)";

  const userPrompt = [
    `Target word/phrase: "${input.word}"`,
    contextSection,
    `Capture source: ${CONTEXT_TYPE_DESCRIPTIONS[input.contextType]} (${input.contextType})`,
    sourceHint,
    `Target language: ${input.targetLang}`,
    `Explanation style: ${input.explanationStyle}`,
  ].join("\n");

  return { systemPrompt, userPrompt };
}
