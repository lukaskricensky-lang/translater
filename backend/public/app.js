// Translater — mobile PWA companion.
// Vanilla ES module: no framework, no build step. Served by the Hono backend from backend/public/.

/* ============================================================
 * DOM helpers
 * ============================================================ */

const $ = (selector, root = document) => root.querySelector(selector);
const $$ = (selector, root = document) => Array.from(root.querySelectorAll(selector));

/** Tiny element builder. Children may be strings, nodes, or falsy (skipped). */
function h(tag, attrs = {}, ...children) {
  const el = document.createElement(tag);
  for (const [key, value] of Object.entries(attrs)) {
    if (value === undefined || value === null || value === false) continue;
    if (key === "class") el.className = value;
    else if (key === "dataset") Object.assign(el.dataset, value);
    else if (key.startsWith("on") && typeof value === "function") el.addEventListener(key.slice(2), value);
    else if (key === "text") el.textContent = value;
    else el.setAttribute(key, value === true ? "" : String(value));
  }
  for (const child of children.flat()) {
    if (child === null || child === undefined || child === false) continue;
    el.append(child instanceof Node ? child : document.createTextNode(String(child)));
  }
  return el;
}

const ICONS = {
  bookmark:
    '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M7 3.8h10a1.2 1.2 0 0 1 1.2 1.2v15.2L12 16.4l-6.2 3.8V5A1.2 1.2 0 0 1 7 3.8Z" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linejoin="round"/></svg>',
  copy:
    '<svg viewBox="0 0 24 24" aria-hidden="true"><rect x="8.5" y="8.5" width="11" height="11" rx="2.4" fill="none" stroke="currentColor" stroke-width="1.9"/><path d="M15.5 8.5V6.4a2 2 0 0 0-2-2H6.4a2 2 0 0 0-2 2v7.1a2 2 0 0 0 2 2h2.1" fill="none" stroke="currentColor" stroke-width="1.9"/></svg>',
  trash:
    '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M5 7h14M10 7V5.2h4V7m-7.2 0 .8 12.2a1.6 1.6 0 0 0 1.6 1.5h5.6a1.6 1.6 0 0 0 1.6-1.5L17.2 7" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round"/></svg>',
  open:
    '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M9 6l6 6-6 6" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round"/></svg>',
  edit:
    '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M4.8 19.2 5.6 15 15.7 4.9a1.9 1.9 0 0 1 2.7 0l.7.7a1.9 1.9 0 0 1 0 2.7L9 18.4l-4.2.8Z" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linejoin="round"/><path d="m13.8 6.8 3.4 3.4" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round"/></svg>',
  stop:
    '<svg viewBox="0 0 24 24" aria-hidden="true"><rect x="6.5" y="6.5" width="11" height="11" rx="2.2" fill="currentColor"/></svg>',
  retry:
    '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M19.2 12a7.2 7.2 0 1 1-2.1-5.1M19.4 4.6v4.2h-4.2" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round"/></svg>',
};

function iconButton(icon, label, onClick, extraClass = "") {
  const btn = h("button", { type: "button", class: `icon-btn ${extraClass}`.trim(), onclick: onClick });
  btn.innerHTML = ICONS[icon];
  btn.append(h("span", { text: label }));
  return btn;
}

let toastTimer = 0;
function toast(message) {
  const el = $("#toast");
  el.textContent = message;
  el.hidden = false;
  el.style.animation = "none";
  void el.offsetWidth; // restart the entry animation
  el.style.animation = "";
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => (el.hidden = true), 2200);
}

function debounce(fn, ms) {
  let t = 0;
  return (...args) => {
    clearTimeout(t);
    t = setTimeout(() => fn(...args), ms);
  };
}

const relativeTime = new Intl.RelativeTimeFormat(undefined, { numeric: "auto", style: "short" });
function timeAgo(iso) {
  const then = Date.parse(iso);
  if (!Number.isFinite(then)) return "";
  const seconds = Math.round((then - Date.now()) / 1000);
  const units = [
    ["year", 31536000],
    ["month", 2592000],
    ["week", 604800],
    ["day", 86400],
    ["hour", 3600],
    ["minute", 60],
  ];
  for (const [unit, size] of units) {
    if (Math.abs(seconds) >= size) return relativeTime.format(Math.round(seconds / size), unit);
  }
  return "now";
}

async function copyText(text) {
  // navigator.clipboard only exists in secure contexts; a LAN http:// origin is not one.
  if (navigator.clipboard && window.isSecureContext) {
    await navigator.clipboard.writeText(text);
    return;
  }
  const area = h("textarea", { readonly: true, style: "position:fixed;top:-1000px;opacity:0" });
  area.value = text;
  document.body.append(area);
  area.select();
  area.setSelectionRange(0, text.length);
  const ok = document.execCommand("copy");
  area.remove();
  if (!ok) throw new Error("Copy is not available here");
}

/* ============================================================
 * API client
 * ============================================================ */

class ApiError extends Error {
  constructor(message, status, code) {
    super(message);
    this.status = status;
    this.code = code;
  }
}

async function readError(res) {
  try {
    const body = await res.json();
    const err = body?.error ?? body;
    return new ApiError(err?.message ?? `HTTP ${res.status}`, res.status, err?.code);
  } catch {
    return new ApiError(`HTTP ${res.status}`, res.status);
  }
}

async function api(path, { method = "GET", body, signal } = {}) {
  const res = await fetch(path, {
    method,
    signal,
    headers: body === undefined ? { Accept: "application/json" } : { Accept: "application/json", "Content-Type": "application/json" },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  if (!res.ok) throw await readError(res);
  return res.status === 204 ? null : res.json();
}

/**
 * Incremental Server-Sent Events parser.
 * Accepts arbitrary text chunks (which may split lines or frames) and yields `{ event, data }`.
 */
class SseParser {
  #buffer = "";
  #event = "";
  #data = [];

  feed(chunk) {
    this.#buffer += chunk;
    const frames = [];
    let newline;
    while ((newline = this.#buffer.indexOf("\n")) !== -1) {
      let line = this.#buffer.slice(0, newline);
      this.#buffer = this.#buffer.slice(newline + 1);
      if (line.endsWith("\r")) line = line.slice(0, -1);
      const frame = this.#line(line);
      if (frame) frames.push(frame);
    }
    return frames;
  }

  finish() {
    const frames = [];
    if (this.#buffer) {
      const frame = this.#line(this.#buffer.replace(/\r$/, ""));
      this.#buffer = "";
      if (frame) frames.push(frame);
    }
    const last = this.#dispatch();
    if (last) frames.push(last);
    return frames;
  }

  #line(line) {
    if (line === "") return this.#dispatch();
    if (line.startsWith(":")) return null; // comment / keep-alive
    const colon = line.indexOf(":");
    const field = colon === -1 ? line : line.slice(0, colon);
    let value = colon === -1 ? "" : line.slice(colon + 1);
    if (value.startsWith(" ")) value = value.slice(1);
    if (field === "event") this.#event = value;
    else if (field === "data") this.#data.push(value);
    return null;
  }

  #dispatch() {
    if (this.#data.length === 0) {
      this.#event = "";
      return null;
    }
    const raw = this.#data.join("\n");
    const event = this.#event || "message";
    this.#event = "";
    this.#data = [];
    let data = raw;
    try {
      data = JSON.parse(raw);
    } catch {
      /* keep raw text */
    }
    return { event, data };
  }
}

/** POSTs to the streaming endpoint and dispatches each SSE frame to `handlers[event]`. */
async function streamTranslate(request, handlers, signal) {
  const res = await fetch("/api/v1/translate/stream", {
    method: "POST",
    signal,
    headers: { "Content-Type": "application/json", Accept: "text/event-stream" },
    body: JSON.stringify(request),
  });
  if (!res.ok) throw await readError(res);
  if (!res.body) throw new ApiError("Streaming is not supported by this browser", 0);

  const reader = res.body.getReader();
  const decoder = new TextDecoder();
  const parser = new SseParser();
  let terminal = false;

  const dispatch = (frames) => {
    for (const { event, data } of frames) {
      if (event === "done" || event === "error") terminal = true;
      handlers[event]?.(data);
    }
  };

  for (;;) {
    const { value, done } = await reader.read();
    if (done) break;
    dispatch(parser.feed(decoder.decode(value, { stream: true })));
  }
  dispatch(parser.feed(decoder.decode()));
  dispatch(parser.finish());

  if (!terminal) throw new ApiError("The connection closed before the translation finished.", 0);
}

/* ============================================================
 * Languages
 * ============================================================ */

const LANGUAGES = [
  ["English", "English"], ["Czech", "Čeština"], ["Slovak", "Slovenčina"], ["German", "Deutsch"],
  ["French", "Français"], ["Spanish", "Español"], ["Italian", "Italiano"], ["Portuguese", "Português"],
  ["Brazilian Portuguese", "Português (Brasil)"], ["Dutch", "Nederlands"], ["Polish", "Polski"],
  ["Ukrainian", "Українська"], ["Russian", "Русский"], ["Hungarian", "Magyar"], ["Romanian", "Română"],
  ["Bulgarian", "Български"], ["Croatian", "Hrvatski"], ["Serbian", "Српски"], ["Slovenian", "Slovenščina"],
  ["Greek", "Ελληνικά"], ["Turkish", "Türkçe"], ["Swedish", "Svenska"], ["Norwegian", "Norsk"],
  ["Danish", "Dansk"], ["Finnish", "Suomi"], ["Estonian", "Eesti"], ["Latvian", "Latviešu"],
  ["Lithuanian", "Lietuvių"], ["Arabic", "العربية"], ["Hebrew", "עברית"], ["Persian", "فارسی"],
  ["Hindi", "हिन्दी"], ["Bengali", "বাংলা"], ["Japanese", "日本語"], ["Korean", "한국어"],
  ["Chinese (Simplified)", "简体中文"], ["Chinese (Traditional)", "繁體中文"], ["Vietnamese", "Tiếng Việt"],
  ["Thai", "ไทย"], ["Indonesian", "Bahasa Indonesia"], ["Malay", "Bahasa Melayu"], ["Filipino", "Filipino"],
  ["Swahili", "Kiswahili"],
].map(([name, native]) => ({ name, native }));

function guessDeviceLanguage() {
  try {
    const code = (navigator.language || "en").split("-")[0];
    const name = new Intl.DisplayNames(["en"], { type: "language" }).of(code);
    return LANGUAGES.find((l) => l.name === name)?.name ?? null;
  } catch {
    return null;
  }
}

const normalize = (s) => s.normalize("NFD").replace(/\p{M}/gu, "").toLowerCase().trim();

/**
 * Searchable target-language picker with a "use any language" escape hatch.
 * Mounted ONLY in onboarding and Settings — never on the translate screen.
 */
function mountLanguagePicker(host, { getValue, onSelect }) {
  const search = h("input", {
    type: "search",
    class: "input",
    placeholder: "Search 40+ languages or type any language",
    autocomplete: "off",
    spellcheck: "false",
    "aria-label": "Search languages",
  });
  const grid = h("div", { class: "lang-grid", role: "listbox", "aria-label": "Target language" });
  host.replaceChildren(search, grid);

  const option = (name, native, isCustom = false) => {
    const selected = normalize(getValue() ?? "") === normalize(name);
    return h(
      "button",
      {
        type: "button",
        role: "option",
        "aria-selected": String(selected),
        class: `lang-option${selected ? " is-selected" : ""}${isCustom ? " lang-custom" : ""}`,
        onclick: () => {
          onSelect(name);
          render();
        },
      },
      h("span", { class: "lang-name", text: isCustom ? `Use “${name}”` : name }),
      native ? h("span", { class: "lang-native", text: native }) : null
    );
  };

  function render() {
    const query = search.value.trim();
    const q = normalize(query);
    const current = getValue();
    const matches = LANGUAGES.filter((l) => !q || normalize(l.name).includes(q) || normalize(l.native).includes(q));
    const children = matches.map((l) => option(l.name, l.native));

    const isKnown = (value) => LANGUAGES.some((l) => normalize(l.name) === normalize(value));
    if (!q && current && !isKnown(current)) children.unshift(option(current, "Custom language"));
    if (q && !isKnown(query)) children.push(option(query, "Any language works — the AI understands it", true));
    if (children.length === 0) children.push(h("p", { class: "lang-empty", text: "No match." }));
    grid.replaceChildren(...children);
  }

  search.addEventListener("input", render);
  search.addEventListener("keydown", (e) => {
    if (e.key !== "Enter") return;
    e.preventDefault();
    const first = grid.querySelector(".lang-option");
    first?.click();
  });
  render();
  return { render };
}

/* ============================================================
 * App state
 * ============================================================ */

const state = {
  settings: null,
  status: null,
  tab: "translate",
  mode: "word",
  stream: null, // AbortController of the in-flight translation
  card: null, // ResultCard currently streaming (if any)
  historyEdit: null, // { id, draft: { word, directTranslation, contextSentence }, controller, busy, status, isError }
  saved: new Map(), // historyId -> SavedWord
  history: [],
  wordbook: [],
};

async function loadSettings() {
  state.settings = await api("/api/v1/settings");
  renderDirection();
  renderSettings();
  return state.settings;
}

async function loadStatus() {
  try {
    state.status = await api("/api/v1/providers/status");
  } catch (err) {
    state.status = { error: err.message };
  }
  renderHealth();
  renderModelSelects();
  renderOnboardingEngines();
  return state.status;
}

async function patchSettings(patch, { quiet = false } = {}) {
  try {
    state.settings = await api("/api/v1/settings", { method: "PATCH", body: patch });
    renderDirection();
    renderSettings();
    if (!quiet) toast("Saved");
    return state.settings;
  } catch (err) {
    toast(err.message);
    throw err;
  }
}

async function refreshSavedIndex() {
  try {
    const { items } = await api("/api/v1/saved?limit=200");
    state.saved = new Map(items.filter((s) => s.historyId).map((s) => [s.historyId, s]));
  } catch {
    /* non-critical */
  }
}

/* ============================================================
 * Tabs
 * ============================================================ */

function showTab(tab) {
  state.tab = tab;
  $("#app").dataset.tab = tab;
  for (const view of $$(".view")) view.hidden = view.dataset.view !== tab;
  for (const btn of $$(".tab")) {
    const active = btn.dataset.tab === tab;
    btn.classList.toggle("is-active", active);
    if (active) btn.setAttribute("aria-current", "page");
    else btn.removeAttribute("aria-current");
  }
  window.scrollTo({ top: 0 });
  if (tab === "history") loadHistory();
  if (tab === "saved") loadWordbook();
  if (tab === "settings") loadStatus();
}

/* ============================================================
 * Translate screen — deliberately has NO language controls.
 * ============================================================ */

function renderDirection() {
  $("#direction-target").textContent = state.settings?.targetLanguage ?? "…";
}

function setMode(mode) {
  state.mode = mode;
  for (const seg of $$('#view-translate .segmented .segment')) {
    const active = seg.dataset.mode === mode;
    seg.classList.toggle("is-active", active);
    seg.setAttribute("aria-selected", String(active));
  }
  $("#word-form").hidden = mode !== "word";
  $("#reader").hidden = mode !== "reader";
}

/** Splits text into word-like tokens (Intl.Segmenter handles CJK, Thai, etc.). */
function tokenize(text) {
  if (typeof Intl.Segmenter === "function") {
    const segmenter = new Intl.Segmenter(undefined, { granularity: "word" });
    return Array.from(segmenter.segment(text), (s) => ({ text: s.segment, index: s.index, isWord: Boolean(s.isWordLike) }));
  }
  const tokens = [];
  const re = /[\p{L}\p{M}\p{N}]+(?:['’\-][\p{L}\p{M}\p{N}]+)*/gu;
  let last = 0;
  for (const m of text.matchAll(re)) {
    if (m.index > last) tokens.push({ text: text.slice(last, m.index), index: last, isWord: false });
    tokens.push({ text: m[0], index: m.index, isWord: true });
    last = m.index + m[0].length;
  }
  if (last < text.length) tokens.push({ text: text.slice(last), index: last, isWord: false });
  return tokens;
}

/** Sentence around `offset`. Single line breaks (subtitle wraps) are treated as spaces. */
function sentenceAt(text, offset) {
  const flat = text.replace(/([^\n])\n(?=[^\n])/g, "$1 "); // same length → offsets stay valid
  if (typeof Intl.Segmenter === "function") {
    const segmenter = new Intl.Segmenter(undefined, { granularity: "sentence" });
    for (const s of segmenter.segment(flat)) {
      if (offset >= s.index && offset < s.index + s.segment.length) return s.segment.replace(/\s+/g, " ").trim();
    }
  }
  const before = flat.slice(0, offset);
  const start = Math.max(before.lastIndexOf(". "), before.lastIndexOf("! "), before.lastIndexOf("? "), before.lastIndexOf("\n"));
  const rest = flat.slice(offset);
  const endMatch = rest.search(/[.!?](?=\s|$)|\n/);
  const end = endMatch === -1 ? flat.length : offset + endMatch + 1;
  return flat.slice(start === -1 ? 0 : start + 1, end).replace(/\s+/g, " ").trim();
}

function renderReader(text) {
  const container = $("#reader-text");
  const nodes = tokenize(text).map((t) =>
    t.isWord
      ? h("button", { type: "button", class: "token", dataset: { index: String(t.index) }, text: t.text })
      : document.createTextNode(t.text)
  );
  container.replaceChildren(...nodes);
  container.dataset.source = text;
}

function startReader() {
  const text = $("#reader-input").value.trim();
  if (!text) {
    $("#reader-input").focus();
    return;
  }
  renderReader(text);
  $("#reader-compose").hidden = true;
  $("#reader-view").hidden = false;
}

function onTokenTap(event) {
  const token = event.target.closest(".token");
  if (!token) return;
  const container = $("#reader-text");
  for (const t of $$(".token.is-selected", container)) t.classList.remove("is-selected");
  token.classList.add("is-selected");
  const source = container.dataset.source ?? "";
  const word = token.textContent ?? "";
  const contextSentence = sentenceAt(source, Number(token.dataset.index));
  translate({ word, contextSentence: contextSentence === word ? "" : contextSentence });
}

/* ---------- Result card ---------- */

class ResultCard {
  constructor({ word, contextSentence, onCancel, onRetry }) {
    this.word = word;
    this.contextSentence = contextSentence;
    this.payload = null;
    this.explanationText = "";
    this.cancelled = false;
    this.onRetry = onRetry;

    this.wordEl = h("h2", { class: "result-word", text: word });
    this.metaEl = h("div", { class: "result-meta" });
    this.badgesEl = h("div", { class: "badges" });
    this.translationEl = h("p", { class: "result-translation" }, h("span", { class: "skeleton skeleton-lg" }));
    this.explanationEl = h(
      "p",
      { class: "explanation" },
      h("span", { class: "skeleton skeleton-w80" }),
      h("span", { class: "skeleton skeleton-w60" })
    );
    this.extrasEl = h("div");
    this.errorEl = h("p", { class: "result-error", role: "alert", hidden: true });
    this.cancelledEl = h(
      "div",
      { class: "result-cancelled", role: "status", hidden: true },
      h("span", { class: "badge", text: "Cancelled" }),
      h("span", { text: "Stopped before it finished." })
    );

    this.cancelBtn = iconButton("stop", "Cancel", () => onCancel?.(), "btn-cancel");
    this.cancelBtn.hidden = !onCancel;
    this.retryBtn = iconButton("retry", "Retry", () => this.onRetry?.());
    this.retryBtn.hidden = true;
    this.saveBtn = iconButton("bookmark", "Save", () => this.toggleSave());
    this.saveBtn.disabled = true;
    this.copyBtn = iconButton("copy", "Copy", () => this.copy());
    this.copyBtn.disabled = true;
    this.providerEl = h("span", { class: "result-provider" });

    this.el = h(
      "article",
      { class: "card result", "aria-busy": "true" },
      h("div", { class: "result-head" }, h("div", {}, this.wordEl, this.metaEl), this.badgesEl),
      this.translationEl,
      contextSentence ? this.contextQuote(contextSentence, word) : null,
      h("p", { class: "section-label", text: "In this context" }),
      this.explanationEl,
      this.extrasEl,
      this.errorEl,
      this.cancelledEl,
      h(
        "div",
        { class: "result-actions" },
        this.cancelBtn,
        this.retryBtn,
        this.saveBtn,
        this.copyBtn,
        h("span", { class: "spacer" }),
        this.providerEl
      )
    );
  }

  contextQuote(sentence, word) {
    const quote = h("blockquote", { class: "result-context" });
    const lower = sentence.toLowerCase();
    const at = lower.indexOf(word.toLowerCase());
    if (at === -1 || !word) {
      quote.textContent = sentence;
    } else {
      quote.append(sentence.slice(0, at), h("mark", { text: sentence.slice(at, at + word.length) }), sentence.slice(at + word.length));
    }
    return quote;
  }

  setMeta(meta) {
    if (this.cancelled) return;
    this.renderBadges({ cached: meta?.cached === true });
    if (meta?.provider) this.providerEl.textContent = [meta.provider, meta.model].filter(Boolean).join(" · ");
  }

  renderBadges({ cached, sourceLang }) {
    const badges = [];
    if (sourceLang && sourceLang !== "auto") badges.push(h("span", { class: "badge", text: sourceLang }));
    if (cached) badges.push(h("span", { class: "badge badge-accent", text: "Cached" }));
    this.badgesEl.replaceChildren(...badges);
  }

  setTranslation(header) {
    if (this.cancelled) return;
    this.translationEl.textContent = header.directTranslation || "—";
    if (header.word && header.word !== this.word) this.wordEl.textContent = header.word;

    const meta = [];
    if (header.lemma && header.lemma.toLowerCase() !== (header.word ?? this.word).toLowerCase()) {
      meta.push(h("span", { text: `from ${header.lemma}` }));
    }
    if (header.partOfSpeech) meta.push(h("span", { class: "pos", text: header.partOfSpeech }));
    if (header.pronunciation) meta.push(h("span", { class: "pron", text: header.pronunciation }));
    this.metaEl.replaceChildren(...meta);

    this.renderBadges({ cached: header.cached === true, sourceLang: header.sourceLang });
    if (header.provider) this.providerEl.textContent = [header.provider, header.model].filter(Boolean).join(" · ");
    this.renderExtras(header);

    if (!this.explanationText) {
      this.explanationEl.replaceChildren();
      this.explanationEl.classList.add("is-streaming");
    }
  }

  renderExtras({ literalVsContextual, grammarNote }) {
    const cards = [];
    if (literalVsContextual) {
      cards.push(h("div", { class: "note-card" }, h("p", { class: "section-label", text: "Literal vs. contextual" }), h("p", { text: literalVsContextual })));
    }
    if (grammarNote) {
      cards.push(h("div", { class: "note-card" }, h("p", { class: "section-label", text: "Grammar note" }), h("p", { text: grammarNote })));
    }
    this.extrasEl.replaceChildren(...cards);
  }

  appendDelta(delta) {
    if (!delta || this.cancelled) return;
    if (!this.explanationText) this.explanationEl.replaceChildren();
    this.explanationText += delta;
    this.explanationEl.textContent = this.explanationText;
    this.explanationEl.classList.add("is-streaming");
  }

  done(payload) {
    if (this.cancelled) return;
    this.payload = payload;
    this.setTranslation(payload);
    this.explanationText = payload.contextualExplanation || this.explanationText;
    this.settle();
    this.explanationEl.textContent = this.explanationText || "No further explanation needed.";
    this.saveBtn.disabled = false;
    this.copyBtn.disabled = false;
    this.syncSaved();
  }

  /** Leaves the busy state: no more shimmer, caret or Cancel button. */
  settle() {
    this.el.setAttribute("aria-busy", "false");
    this.cancelBtn.hidden = true;
    this.explanationEl.classList.remove("is-streaming");
    if (this.translationEl.querySelector(".skeleton")) this.translationEl.textContent = "—";
    if (!this.explanationText) this.explanationEl.replaceChildren();
  }

  /** User stopped the stream: keep whatever arrived, show a calm notice and Retry — never an error. */
  cancel() {
    if (this.cancelled || this.el.getAttribute("aria-busy") !== "true") return;
    this.cancelled = true;
    this.settle();
    this.errorEl.hidden = true;
    this.cancelledEl.hidden = false;
    this.retryBtn.hidden = !this.onRetry;
    this.saveBtn.disabled = !this.payload;
    this.copyBtn.disabled = !this.payload;
  }

  fail(message) {
    if (this.cancelled) return;
    this.settle();
    this.errorEl.textContent = message;
    this.errorEl.hidden = false;
  }

  syncSaved() {
    const saved = this.payload && state.saved.has(this.payload.id);
    this.saveBtn.classList.toggle("is-on", Boolean(saved));
    this.saveBtn.querySelector("span").textContent = saved ? "Saved" : "Save";
  }

  async toggleSave() {
    if (!this.payload) return;
    this.saveBtn.disabled = true;
    try {
      await toggleSavedForPayload(this.payload);
      this.syncSaved();
    } finally {
      this.saveBtn.disabled = false;
    }
  }

  async copy() {
    const p = this.payload;
    if (!p) return;
    const text = `${p.word} → ${p.directTranslation}${p.contextualExplanation ? `\n\n${p.contextualExplanation}` : ""}`;
    try {
      await copyText(text);
      toast("Copied");
    } catch (err) {
      toast(err.message);
    }
  }
}

async function toggleSavedForPayload(payload) {
  const existing = state.saved.get(payload.id);
  try {
    if (existing) {
      await api(`/api/v1/saved/${encodeURIComponent(existing.id)}`, { method: "DELETE" });
      state.saved.delete(payload.id);
      toast("Removed from Wordbook");
    } else {
      const saved = await api("/api/v1/saved", {
        method: "POST",
        body: {
          historyId: payload.id,
          word: payload.word,
          contextSentence: payload.contextSentence,
          sourceLang: payload.sourceLang,
          targetLang: payload.targetLang,
          directTranslation: payload.directTranslation,
          contextualExplanation: payload.contextualExplanation,
        },
      });
      state.saved.set(payload.id, saved);
      toast("Saved to Wordbook");
    }
  } catch (err) {
    toast(err.message);
  }
}

function mountResult(card) {
  const slot = $("#result-slot");
  slot.replaceChildren(card.el);
  const rect = card.el.getBoundingClientRect();
  if (rect.top > window.innerHeight * 0.7) card.el.scrollIntoView({ behavior: "smooth", block: "start" });
}

/** Streams a contextual translation into the configured target language (never chosen here). */
async function translate({ word, contextSentence = "" }) {
  const trimmed = word.trim();
  if (!trimmed) return;

  state.stream?.abort();
  const controller = new AbortController();
  state.stream = controller;

  const card = new ResultCard({
    word: trimmed,
    contextSentence,
    onCancel: cancelActiveTranslation,
    onRetry: () => translate({ word: trimmed, contextSentence }),
  });
  state.card = card;
  mountResult(card);

  try {
    await streamTranslate(
      { word: trimmed, contextSentence, contextType: "manual" },
      {
        meta: (d) => card.setMeta(d),
        translation: (d) => card.setTranslation(d),
        explanation_delta: (d) => card.appendDelta(typeof d === "string" ? d : d?.delta),
        done: (d) => card.done(d),
        error: (d) => card.fail(d?.error?.message ?? d?.message ?? "Translation failed."),
      },
      controller.signal
    );
  } catch (err) {
    if (err.name !== "AbortError") card.fail(err.message || "Could not reach the Translater backend.");
  } finally {
    if (state.stream === controller) state.stream = null;
    if (state.card === card) state.card = null;
  }
}

/** Stops the in-flight translation; the card keeps its partial text and offers Retry. */
function cancelActiveTranslation() {
  const card = state.card;
  state.stream?.abort();
  state.stream = null;
  state.card = null;
  card?.cancel();
}

/** Shows a stored payload (from History) without re-requesting it. */
function showPayload(payload) {
  const card = new ResultCard({ word: payload.word, contextSentence: payload.contextSentence });
  card.done(payload);
  showTab("translate");
  mountResult(card);
}

/* ============================================================
 * History
 * ============================================================ */

async function loadHistory() {
  const q = $("#history-search").value.trim();
  try {
    const [{ items }] = await Promise.all([
      api(`/api/v1/history?limit=100&q=${encodeURIComponent(q)}`),
      refreshSavedIndex(),
    ]);
    state.history = items;
  } catch (err) {
    toast(err.message);
    state.history = [];
  }
  if (state.historyEdit && !state.history.some((e) => e.id === state.historyEdit.id)) closeHistoryEditor();
  renderHistory();
}

/* ---------- Inline history editor ---------- */

function openHistoryEditor(entry) {
  closeHistoryEditor();
  state.historyEdit = {
    id: entry.id,
    draft: { word: entry.word, directTranslation: entry.directTranslation, contextSentence: entry.contextSentence ?? "" },
    controller: null,
    busy: null, // "save" | "retranslate" while a PATCH is in flight
    status: "",
    isError: false,
  };
  renderHistory();
  $(`#history-list [data-edit-id="${CSS.escape(entry.id)}"] input`)?.focus();
}

/** Closes the editor, aborting an in-flight save or re-translate. */
function closeHistoryEditor() {
  state.historyEdit?.controller?.abort();
  state.historyEdit = null;
}

async function submitHistoryEdit(entry, retranslate) {
  const edit = state.historyEdit;
  if (!edit || edit.id !== entry.id || edit.busy) return;

  const word = edit.draft.word.trim();
  const directTranslation = edit.draft.directTranslation.trim();
  const contextSentence = edit.draft.contextSentence.trim();
  const setStatus = (status, isError = false) => {
    edit.status = status;
    edit.isError = isError;
    renderHistory();
  };
  if (!word) return setStatus("The word can’t be empty.", true);
  if (!retranslate && !directTranslation) return setStatus("The translation can’t be empty.", true);

  const body = retranslate
    ? { word, contextSentence, retranslate: true }
    : { word, directTranslation, contextSentence, retranslate: false };
  const controller = new AbortController();
  edit.controller = controller;
  edit.busy = retranslate ? "retranslate" : "save";
  setStatus(retranslate ? "Re-translating…" : "Saving…");

  try {
    const updated = await api(`/api/v1/history/${encodeURIComponent(entry.id)}`, {
      method: "PATCH",
      body,
      signal: controller.signal,
    });
    state.history = state.history.map((e) => (e.id === updated.id ? updated : e));
    if (state.historyEdit === edit) state.historyEdit = null;
    renderHistory();
    toast(retranslate ? "Re-translated" : "Entry updated");
  } catch (err) {
    if (state.historyEdit !== edit) return; // editor was closed (aborted) meanwhile
    edit.controller = null;
    edit.busy = null;
    if (err.name === "AbortError") setStatus("Re-translate cancelled.");
    else setStatus(err.message || "Could not update this entry.", true);
  }
}

function historyEditor(entry) {
  const edit = state.historyEdit;
  const busy = Boolean(edit.busy);
  const input = (key, label, { multiline = false, maxlength } = {}) => {
    const control = h(multiline ? "textarea" : "input", {
      class: "input",
      name: key,
      maxlength: String(maxlength),
      rows: multiline ? "3" : undefined,
      type: multiline ? undefined : "text",
      autocapitalize: "off",
      spellcheck: "false",
      disabled: busy,
    });
    control.value = edit.draft[key] ?? "";
    control.addEventListener("input", () => (edit.draft[key] = control.value));
    return h("label", {}, h("span", { class: "field-label", text: label }), control);
  };

  const saveBtn = h("button", { type: "submit", class: "btn btn-primary btn-small", disabled: busy }, edit.busy === "save" ? "Saving…" : "Save");
  const retranslateBtn = h(
    "button",
    { type: "button", class: "btn btn-tinted btn-small", disabled: busy, onclick: () => submitHistoryEdit(entry, true) },
    edit.busy === "retranslate" ? "Re-translating…" : "Re-translate"
  );
  const cancelBtn = h(
    "button",
    {
      type: "button",
      class: "btn btn-plain btn-small btn-cancel-edit",
      onclick: () => {
        if (edit.busy === "retranslate") {
          edit.controller?.abort(); // keep the editor open so the user can adjust and retry
          return;
        }
        closeHistoryEditor();
        renderHistory();
      },
    },
    edit.busy === "retranslate" ? "Stop" : "Cancel"
  );

  return h(
    "form",
    {
      class: "history-edit-form",
      dataset: { editId: entry.id },
      "aria-busy": String(busy),
      onsubmit: (e) => {
        e.preventDefault();
        submitHistoryEdit(entry, false);
      },
      onkeydown: (e) => {
        if (e.key !== "Escape") return;
        e.preventDefault();
        cancelBtn.click();
      },
    },
    input("word", "Word", { maxlength: 200 }),
    input("directTranslation", "Translation", { maxlength: 500 }),
    input("contextSentence", "Context sentence", { multiline: true, maxlength: 4000 }),
    h("p", { class: `history-edit-status${edit.isError ? " is-error" : ""}`, role: "status", text: edit.status }),
    h("div", { class: "history-edit-actions" }, saveBtn, retranslateBtn, h("span", { class: "spacer" }), cancelBtn)
  );
}

function renderHistory() {
  const list = $("#history-list");
  list.replaceChildren(
    ...state.history.map((entry) => {
      const saved = state.saved.has(entry.id);
      const editing = state.historyEdit?.id === entry.id;
      return h(
        "li",
        { class: `list-item${editing ? " is-editing" : ""}` },
        h(
          "button",
          { type: "button", class: "item-main", onclick: () => showPayload(entry) },
          h(
            "div",
            { class: "item-top" },
            h("span", { class: "item-word", text: entry.word }),
            h("span", { class: "item-arrow", text: "→" }),
            h("span", { class: "item-translation", text: entry.directTranslation }),
            h("span", { class: "item-time", text: timeAgo(entry.createdAt) })
          ),
          entry.contextSentence ? h("div", { class: "item-context", text: entry.contextSentence }) : null
        ),
        editing ? historyEditor(entry) : null,
        h(
          "div",
          { class: "item-actions" },
          iconButton(
            "bookmark",
            saved ? "Saved" : "Save",
            async () => {
              await toggleSavedForPayload(entry);
              renderHistory();
            },
            saved ? "is-on" : ""
          ),
          iconButton("edit", "Edit", () => openHistoryEditor(entry)),
          iconButton("trash", "Delete", async () => {
            try {
              await api(`/api/v1/history/${encodeURIComponent(entry.id)}`, { method: "DELETE" });
              if (state.historyEdit?.id === entry.id) closeHistoryEditor();
              state.history = state.history.filter((e) => e.id !== entry.id);
              renderHistory();
            } catch (err) {
              toast(err.message);
            }
          })
        )
      );
    })
  );
  $("#history-empty").hidden = state.history.length > 0;
  $("#history-clear").disabled = state.history.length === 0;
}

async function clearHistory() {
  if (!confirm("Clear all history? Saved words stay in your Wordbook.")) return;
  try {
    await api("/api/v1/history", { method: "DELETE" });
    closeHistoryEditor();
    state.history = [];
    renderHistory();
    toast("History cleared");
  } catch (err) {
    toast(err.message);
  }
}

/* ============================================================
 * Wordbook
 * ============================================================ */

async function loadWordbook() {
  const q = $("#saved-search").value.trim();
  try {
    const { items } = await api(`/api/v1/saved?limit=200&q=${encodeURIComponent(q)}`);
    state.wordbook = items;
  } catch (err) {
    toast(err.message);
    state.wordbook = [];
  }
  renderWordbook();
}

function renderWordbook() {
  const list = $("#saved-list");
  list.replaceChildren(
    ...state.wordbook.map((item) => {
      const notes = h("textarea", { class: "item-notes", rows: "1", maxlength: "4000", placeholder: "Add a personal note…", "aria-label": `Notes for ${item.word}` });
      notes.value = item.notes ?? "";
      notes.addEventListener("change", async () => {
        const value = notes.value.trim();
        try {
          const updated = await api(`/api/v1/saved/${encodeURIComponent(item.id)}`, { method: "PATCH", body: { notes: value || null } });
          Object.assign(item, updated);
          toast("Note saved");
        } catch (err) {
          toast(err.message);
        }
      });

      return h(
        "li",
        { class: "list-item" },
        h(
          "div",
          { class: "item-main" },
          h(
            "div",
            { class: "item-top" },
            h("span", { class: "item-word", text: item.word }),
            h("span", { class: "item-arrow", text: "→" }),
            h("span", { class: "item-translation", text: item.directTranslation }),
            h("span", { class: "item-time", text: timeAgo(item.createdAt) })
          ),
          item.contextSentence ? h("div", { class: "item-context", text: item.contextSentence }) : null,
          item.contextualExplanation ? h("div", { class: "item-context", text: item.contextualExplanation }) : null
        ),
        notes,
        h(
          "div",
          { class: "item-actions" },
          iconButton("open", "Look up again", () => {
            showTab("translate");
            translate({ word: item.word, contextSentence: item.contextSentence });
          }),
          iconButton("trash", "Delete", async () => {
            try {
              await api(`/api/v1/saved/${encodeURIComponent(item.id)}`, { method: "DELETE" });
              state.wordbook = state.wordbook.filter((s) => s.id !== item.id);
              if (item.historyId) state.saved.delete(item.historyId);
              renderWordbook();
            } catch (err) {
              toast(err.message);
            }
          })
        )
      );
    })
  );
  $("#saved-empty").hidden = state.wordbook.length > 0;
}

/* ============================================================
 * Settings
 * ============================================================ */

let settingsPicker = null;

function setSegmented(container, value) {
  for (const seg of $$(".segment", container)) {
    const active = seg.dataset.value === value;
    seg.classList.toggle("is-active", active);
    seg.setAttribute("aria-checked", String(active));
    seg.setAttribute("role", "radio");
  }
}

function renderSettings() {
  const s = state.settings;
  if (!s) return;
  $("#settings-lang-value").textContent = s.targetLanguage;
  setSegmented($("#provider-seg"), s.provider);
  setSegmented($("#style-seg"), s.explanationStyle);
  $("#fallback-toggle").checked = s.fallbackToOllama;
  $("#gemini-key-hint").textContent = s.hasGeminiApiKey ? (s.geminiApiKeyHint ?? "Saved") : "Not set";
  $("#gemini-key-clear").hidden = !s.hasGeminiApiKey;
  settingsPicker?.render();
  renderModelSelects();
}

function fillSelect(select, current, models, extra = []) {
  const options = [...extra, ...models];
  if (current && !options.some((o) => o.id === current)) options.unshift({ id: current, displayName: current });
  select.replaceChildren(
    ...options.map((m) =>
      h("option", { value: m.id, selected: m.id === current }, m.recommended ? `${m.displayName} ★` : m.displayName)
    )
  );
  select.value = current ?? "";
}

function renderModelSelects() {
  const s = state.settings;
  if (!s) return;
  const providers = state.status?.providers ?? {};
  fillSelect($("#gemini-model"), s.geminiModel, providers.gemini?.models ?? []);
  fillSelect($("#ollama-model"), s.ollamaModel, providers.ollama?.models ?? [], [{ id: "auto", displayName: "Automatic (best installed)" }]);
}

const PROVIDER_LABEL = { gemini: "Gemini", ollama: "Ollama", mock: "Mock" };

function renderHealth() {
  const dot = $("#health-dot");
  const title = $("#health-title");
  const detail = $("#health-detail");
  dot.className = "health-dot";

  const status = state.status;
  if (!status || status.error) {
    dot.classList.add("is-bad");
    title.textContent = "Backend unreachable";
    detail.textContent = status?.error ?? "";
    return;
  }

  const active = status.activeProvider;
  const health = status.providers?.[active];
  const label = PROVIDER_LABEL[active] ?? active;

  if (active === "mock") {
    dot.classList.add("is-warn");
    title.textContent = "Mock engine";
    detail.textContent = "Demo answers. Add a Gemini key or start Ollama for real translations.";
  } else if (health?.available) {
    dot.classList.add("is-ok");
    title.textContent = `${label} ready`;
    detail.textContent = health.activeModel ?? "";
  } else {
    dot.classList.add("is-bad");
    title.textContent = `${label} unavailable`;
    detail.textContent = health?.reason ?? "";
  }
}

function bindSettings() {
  settingsPicker = mountLanguagePicker($('[data-lang-picker="settings"]'), {
    getValue: () => state.settings?.targetLanguage,
    onSelect: async (name) => {
      await patchSettings({ targetLanguage: name });
      toggleSettingsPicker(false);
    },
  });

  $("#settings-lang-toggle").addEventListener("click", () => {
    toggleSettingsPicker($("#settings-lang-host").hidden);
  });

  for (const [id, key] of [["#provider-seg", "provider"], ["#style-seg", "explanationStyle"]]) {
    $(id).addEventListener("click", async (e) => {
      const seg = e.target.closest(".segment");
      if (!seg || seg.dataset.value === state.settings?.[key]) return;
      await patchSettings({ [key]: seg.dataset.value });
      if (key === "provider") loadStatus();
    });
  }

  $("#fallback-toggle").addEventListener("change", (e) => patchSettings({ fallbackToOllama: e.target.checked }));
  $("#gemini-model").addEventListener("change", (e) => patchSettings({ geminiModel: e.target.value }).then(loadStatus));
  $("#ollama-model").addEventListener("change", (e) => patchSettings({ ollamaModel: e.target.value }).then(loadStatus));

  $("#gemini-key-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    const input = $("#gemini-key-input");
    const key = input.value.trim();
    if (!key) return input.focus();
    await patchSettings({ geminiApiKey: key });
    input.value = "";
    loadStatus();
  });
  $("#gemini-key-clear").addEventListener("click", async () => {
    if (!confirm("Remove the stored Gemini API key?")) return;
    await patchSettings({ geminiApiKey: null });
    loadStatus();
  });
  $("#health-refresh").addEventListener("click", loadStatus);
  $("#server-origin").textContent = location.host;
}

function toggleSettingsPicker(open) {
  $("#settings-lang-host").hidden = !open;
  $("#settings-lang-toggle").setAttribute("aria-expanded", String(open));
  if (open) settingsPicker?.render();
}

/* ============================================================
 * Onboarding
 * ============================================================ */

const onboarding = { language: null, picker: null };

function openOnboarding() {
  onboarding.language = state.settings?.targetLanguage || guessDeviceLanguage() || "English";
  onboarding.picker = mountLanguagePicker($('[data-lang-picker="onboarding"]'), {
    getValue: () => onboarding.language,
    onSelect: (name) => (onboarding.language = name),
  });
  $("#onboarding").hidden = false;
  $("#app").setAttribute("aria-hidden", "true");
  renderOnboardingEngines();
}

function renderOnboardingEngines() {
  if ($("#onboarding").hidden) return;
  const s = state.settings;
  const geminiBadge = $("#ob-gemini-badge");
  if (s?.hasGeminiApiKey) {
    geminiBadge.className = "badge badge-ok";
    geminiBadge.textContent = `Key saved ${s.geminiApiKeyHint ?? ""}`.trim();
  } else {
    geminiBadge.className = "badge badge-accent";
    geminiBadge.textContent = "Free key";
  }

  const ollama = state.status?.providers?.ollama;
  const badge = $("#ob-ollama-badge");
  const detail = $("#ob-ollama-detail");
  if (!state.status) {
    badge.className = "badge";
    badge.textContent = "Checking…";
  } else if (ollama?.available) {
    badge.className = "badge badge-ok";
    badge.textContent = "Ready";
    detail.textContent = `${ollama.activeModel ?? "A local model"} is ready — works offline, free forever.`;
  } else {
    const recommended = ollama?.models?.find((m) => m.recommended)?.id ?? "qwen3.5:9b";
    badge.className = "badge badge-warn";
    badge.textContent = ollama?.reason?.includes("no models") ? "No model" : "Not running";
    detail.textContent = `Install Ollama on your Mac from ollama.com, then run “ollama pull ${recommended}”. Optional if you use Gemini.`;
  }
}

async function finishOnboarding() {
  const button = $("#ob-start");
  const errorEl = $("#ob-error");
  const language = onboarding.language?.trim();
  if (!language) {
    errorEl.textContent = "Choose the language you want translations in.";
    errorEl.hidden = false;
    return;
  }
  const patch = { onboardingCompleted: true, targetLanguage: language };
  const key = $("#ob-gemini-key").value.trim();
  if (key) patch.geminiApiKey = key;

  button.disabled = true;
  errorEl.hidden = true;
  try {
    await patchSettings(patch, { quiet: true });
    $("#onboarding").hidden = true;
    $("#app").removeAttribute("aria-hidden");
    $("#ob-gemini-key").value = "";
    toast(`Translating into ${language}`);
    loadStatus();
    $("#word-input").focus({ preventScroll: true });
  } catch (err) {
    errorEl.textContent = err.message;
    errorEl.hidden = false;
  } finally {
    button.disabled = false;
  }
}

/* ============================================================
 * Boot
 * ============================================================ */

function bindTranslate() {
  for (const seg of $$('#view-translate .segmented .segment')) {
    seg.addEventListener("click", () => setMode(seg.dataset.mode));
  }
  $("#word-form").addEventListener("submit", (e) => {
    e.preventDefault();
    $("#word-input").blur();
    translate({ word: $("#word-input").value, contextSentence: $("#context-input").value.trim() });
  });
  $("#reader-start").addEventListener("click", startReader);
  $("#reader-edit").addEventListener("click", () => {
    $("#reader-compose").hidden = false;
    $("#reader-view").hidden = true;
    $("#reader-input").focus();
  });
  $("#reader-text").addEventListener("click", onTokenTap);
  document.addEventListener("keydown", (e) => {
    if (e.key === "Escape" && state.tab === "translate" && state.card) cancelActiveTranslation();
  });
}

async function boot() {
  for (const tab of $$(".tab")) tab.addEventListener("click", () => showTab(tab.dataset.tab));
  bindTranslate();
  bindSettings();
  $("#history-search").addEventListener("input", debounce(loadHistory, 220));
  $("#saved-search").addEventListener("input", debounce(loadWordbook, 220));
  $("#history-clear").addEventListener("click", clearHistory);
  $("#ob-start").addEventListener("click", finishOnboarding);

  try {
    await loadSettings();
  } catch (err) {
    const slot = $("#result-slot");
    slot.replaceChildren(
      h(
        "article",
        { class: "card result" },
        h("h2", { class: "result-word", text: "Can’t reach your Mac" }),
        h("p", { class: "result-error", text: `${err.message}. Make sure the Translater backend is running with HOST=0.0.0.0 and this phone is on the same Wi‑Fi.` })
      )
    );
    return;
  }

  if (!state.settings.onboardingCompleted) openOnboarding();
  loadStatus();
  refreshSavedIndex();
}

boot();
