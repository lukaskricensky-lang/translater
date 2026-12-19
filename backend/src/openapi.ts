export function buildOpenApiSpec() {
  return {
    openapi: "3.1.0",
    info: {
      title: "Translater Context Engine API",
      version: "0.1.0",
      description:
        "Local contextual translation, streaming explanation, history, saved words, and settings API.",
    },
    servers: [{ url: "http://127.0.0.1:8787" }],
    paths: {
      "/health": {
        get: {
          summary: "Service health and active provider status",
          responses: {
            "200": { description: "Healthy response" },
          },
        },
      },
      "/api/v1/openapi.json": {
        get: {
          summary: "OpenAPI 3.1 schema",
          responses: {
            "200": { description: "OpenAPI JSON document" },
          },
        },
      },
      "/api/v1/providers/status": {
        get: {
          summary: "Provider readiness and available models",
          responses: {
            "200": { description: "Provider status breakdown" },
          },
        },
      },
      "/api/v1/providers/gemini/models": {
        get: {
          summary: "List available Gemini models",
          responses: {
            "200": { description: "Gemini models list" },
            "503": { description: "Gemini unavailable or unconfigured" },
          },
        },
      },
      "/api/v1/providers/ollama/models": {
        get: {
          summary: "List locally installed Ollama models",
          responses: {
            "200": { description: "Ollama models list" },
            "503": { description: "Ollama unreachable" },
          },
        },
      },
      "/api/v1/translate": {
        post: {
          summary: "Translate a word or phrase inside its surrounding context",
          requestBody: {
            required: true,
            content: {
              "application/json": {
                schema: { $ref: "#/components/schemas/TranslateRequest" },
              },
            },
          },
          responses: {
            "200": {
              description: "Contextual translation payload",
              content: {
                "application/json": {
                  schema: { $ref: "#/components/schemas/TranslationPayload" },
                },
              },
            },
            "400": { description: "Validation error" },
            "429": { description: "Rate limit exceeded" },
            "503": { description: "No provider available" },
          },
        },
      },
      "/api/v1/translate/stream": {
        post: {
          summary:
            "Stream contextual translation over Server-Sent Events (meta, translation, explanation_delta, done, error)",
          requestBody: {
            required: true,
            content: {
              "application/json": {
                schema: { $ref: "#/components/schemas/TranslateRequest" },
              },
            },
          },
          responses: {
            "200": {
              description: "text/event-stream SSE response",
              content: {
                "text/event-stream": {
                  schema: { type: "string" },
                },
              },
            },
            "400": { description: "Validation error" },
          },
        },
      },
      "/api/v1/history": {
        get: {
          summary: "List translation history",
          parameters: [
            { name: "limit", in: "query", schema: { type: "integer", default: 50 } },
            { name: "offset", in: "query", schema: { type: "integer", default: 0 } },
            { name: "q", in: "query", schema: { type: "string" } },
          ],
          responses: {
            "200": { description: "Paginated history items and total count" },
          },
        },
        delete: {
          summary: "Clear all translation history",
          responses: {
            "200": { description: "Deleted count" },
          },
        },
      },
      "/api/v1/history/{id}": {
        patch: {
          summary: "Edit a history entry's word, context, or translation, optionally re-translating in place",
          parameters: [
            { name: "id", in: "path", required: true, schema: { type: "string" } },
          ],
          responses: {
            "200": {
              description: "Updated history entry",
              content: {
                "application/json": {
                  schema: { $ref: "#/components/schemas/TranslationPayload" },
                },
              },
            },
            "400": { description: "Validation error" },
            "404": { description: "History item not found" },
          },
        },
        delete: {
          summary: "Delete a single history entry",
          parameters: [
            { name: "id", in: "path", required: true, schema: { type: "string" } },
          ],
          responses: {
            "200": { description: "Deleted entry confirmation" },
            "404": { description: "History item not found" },
          },
        },
      },
      "/api/v1/saved": {
        get: {
          summary: "List saved vocabulary words",
          parameters: [
            { name: "limit", in: "query", schema: { type: "integer", default: 50 } },
            { name: "offset", in: "query", schema: { type: "integer", default: 0 } },
            { name: "q", in: "query", schema: { type: "string" } },
          ],
          responses: {
            "200": { description: "Paginated saved words and total count" },
          },
        },
        post: {
          summary: "Save a word to the vocabulary list",
          responses: {
            "201": {
              description: "Created saved word",
              content: {
                "application/json": {
                  schema: { $ref: "#/components/schemas/SavedWord" },
                },
              },
            },
          },
        },
      },
      "/api/v1/saved/{id}": {
        patch: {
          summary: "Update a saved word's notes or translation fields",
          parameters: [
            { name: "id", in: "path", required: true, schema: { type: "string" } },
          ],
          responses: {
            "200": {
              description: "Updated saved word",
              content: {
                "application/json": {
                  schema: { $ref: "#/components/schemas/SavedWord" },
                },
              },
            },
            "404": { description: "Saved word not found" },
          },
        },
        delete: {
          summary: "Delete a saved word",
          parameters: [
            { name: "id", in: "path", required: true, schema: { type: "string" } },
          ],
          responses: {
            "200": { description: "Deleted confirmation" },
            "404": { description: "Saved word not found" },
          },
        },
      },
      "/api/v1/settings": {
        get: {
          summary: "Read current application settings (API key masked)",
          responses: {
            "200": {
              description: "Application settings",
              content: {
                "application/json": {
                  schema: { $ref: "#/components/schemas/AppSettings" },
                },
              },
            },
          },
        },
        patch: {
          summary: "Update settings and/or store or clear Gemini API key",
          responses: {
            "200": {
              description: "Updated application settings",
              content: {
                "application/json": {
                  schema: { $ref: "#/components/schemas/AppSettings" },
                },
              },
            },
          },
        },
      },
    },
    components: {
      schemas: {
        TranslateRequest: {
          type: "object",
          required: ["word"],
          properties: {
            word: { type: "string", minLength: 1, maxLength: 200 },
            contextSentence: { type: "string", maxLength: 4000 },
            contextType: {
              type: "string",
              enum: ["video", "browser", "app", "manual", "ocr"],
              default: "manual",
            },
            sourceLang: { type: "string", default: "auto" },
            targetLang: { type: ["string", "null"] },
            forceRefresh: { type: "boolean", default: false },
          },
        },
        TranslationPayload: {
          type: "object",
          required: [
            "id",
            "word",
            "lemma",
            "partOfSpeech",
            "pronunciation",
            "sourceLang",
            "targetLang",
            "directTranslation",
            "literalVsContextual",
            "contextualExplanation",
            "grammarNote",
            "contextSentence",
            "contextType",
            "provider",
            "model",
            "cached",
            "createdAt",
          ],
          properties: {
            id: { type: "string" },
            word: { type: "string" },
            lemma: { type: ["string", "null"] },
            partOfSpeech: { type: ["string", "null"] },
            pronunciation: { type: ["string", "null"] },
            sourceLang: { type: "string" },
            targetLang: { type: "string" },
            directTranslation: { type: "string" },
            literalVsContextual: { type: ["string", "null"] },
            contextualExplanation: { type: "string" },
            grammarNote: { type: ["string", "null"] },
            contextSentence: { type: "string" },
            contextType: {
              type: "string",
              enum: ["video", "browser", "app", "manual", "ocr"],
            },
            provider: { type: "string", enum: ["gemini", "ollama", "mock"] },
            model: { type: "string" },
            cached: { type: "boolean" },
            createdAt: { type: "string", format: "date-time" },
          },
        },
        SavedWord: {
          type: "object",
          required: [
            "id",
            "historyId",
            "word",
            "contextSentence",
            "sourceLang",
            "targetLang",
            "directTranslation",
            "contextualExplanation",
            "notes",
            "createdAt",
          ],
          properties: {
            id: { type: "string" },
            historyId: { type: ["string", "null"] },
            word: { type: "string" },
            contextSentence: { type: "string" },
            sourceLang: { type: "string" },
            targetLang: { type: "string" },
            directTranslation: { type: "string" },
            contextualExplanation: { type: "string" },
            notes: { type: ["string", "null"] },
            createdAt: { type: "string", format: "date-time" },
          },
        },
        AppSettings: {
          type: "object",
          properties: {
            onboardingCompleted: { type: "boolean" },
            targetLanguage: { type: "string" },
            sourceLanguage: { type: "string" },
            provider: { type: "string", enum: ["auto", "gemini", "ollama", "mock"] },
            geminiModel: { type: "string" },
            ollamaModel: { type: "string" },
            ollamaBaseUrl: { type: "string" },
            fallbackToOllama: { type: "boolean" },
            explanationStyle: { type: "string", enum: ["concise", "detailed"] },
            shortcut: { type: "string" },
            boardSide: { type: "string", enum: ["left", "right"] },
            hasGeminiApiKey: { type: "boolean" },
            geminiApiKeyHint: { type: ["string", "null"] },
            updatedAt: { type: "string", format: "date-time" },
          },
        },
      },
    },
  };
}
