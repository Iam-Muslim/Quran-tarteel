# Guides

New here? Do the [quick start](../README.md#quick-start) first; it is one class to copy.

| I want to... | Read |
| :--- | :--- |
| see every class, method, event and setting | [API guide](API_GUIDE.md) |
| show red words well | [Red words](SKIPPED_AND_MISMATCH_HANDLING.md) |
| show Tajweed mistakes, choose the checks | [Tajweed](TAJWEED_RULES_AND_GRADING.md) |
| search by voice, or follow a reader who jumps | [Voice search and jumps](VOICE_SEARCH_AND_REANCHOR.md) |
| start on the open page without choosing an ayah | [Hands-free start](HANDS_FREE_PAGE_REANCHOR.md) |
| make a finished app solid | [App checklist](AI_INTEGRATION_GUIDE.md) |

## How it fits together

```text
microphone ─► QuranLab SDK (TajweedClient ► TajweedModel ► TajweedSession)
                                  │ sounds, a few times a second
              ┌───────────────────┴───────────────────┐
              ▼                                       ▼
    TajweedSessionBinder                     TajweedTakeDecoder
              ▼                                       ▼
         QuranScorer                        VoiceSearchController
              ▼                                       ▼
  onEvent: words, ayahs, jumps            onSearchResult: which ayah
```

The comparison and the search run in the background, so your screen stays smooth. On the web they run in the page itself.

For work on the package itself, see [AGENTS.md](../AGENTS.md).
