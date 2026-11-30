# Feature Specification: Persona Memory Architecture & State Replication (Issue #11)

**Branch:** `feature/issue-11-persona-memory`  
**Issue:** [#11 — Enhance persona with memory](https://github.com/nozelrosario/private-ai-agent/issues/11)  
**Target:** Stateful Personas, 3-Tier Memory (Core Facts, Contact/Entity Profiles, Episodic Log), Bounded Retrieval & Periodic Condensation, Cross-Device Import/Export Replication

---

## 1. Executive Summary & Motivation

Currently, an `AgentPersona` (`lib/models/agent_persona.dart`) acts as a stateless configuration bundle consisting of a `systemPromptModifier`, `temperatureOverride`, and `assignedSkillIds`. While `SkillMemoryService` handles UI action-step fast-replay (`skills_memory.jsonl`) and `RoutineLedgerService` handles 24-hour anti-looping deduplication (`routine_ledger.json`), personas themselves retain zero semantic or interpersonal state across runs.

Enhancing personas with **persistent, structured, bounded memory** makes them stateful and context-aware across executions:
- A business auto-responder persona remembers past quotes, promises, and communication preferences for specific contacts (e.g., Alice prefers concise quotes; Bob already received yesterday's pricing breakdown).
- Rules, preferences, or facts learned during a Chat or Telegram turn inform future Autonomous Routines (and vice versa).
- Strict character/count guardrails and periodic LLM condensation prevent prompt bloat on small mobile/NIM models (`3B`/`8B`/`9B`).
- Full memory state can optionally travel inside `TransferBundle` exports (`privateagent_bundle_v1`) for clean cross-device replication.

---

## 2. Core Design Decisions

| Component | Design Decision | Rationale |
|---|---|---|
| **Memory Tiers** | **3-Tier Model**: Core Semantic Facts + Contact/Entity Profiles + Episodic Execution Log | Keeps general rules/knowledge, per-contact relationship state, and recent run history cleanly separated while keeping `SkillMemoryService` & `RoutineLedgerService` specialized. |
| **Execution Surfaces** | Read & learn across **all live surfaces** (`TaskExecutor` routines & tasks, `HomeScreen` & `TelegramService` chat, `OverlayApp`); **Sandbox Evaluations stay read-only** | Unified persona state whether invoked via scheduled routine, chat, voice, overlay, or Telegram; prevents evaluation dry-runs from polluting live memory. |
| **Learning Timing** | **Selective, non-blocking post-execution LLM reflection** over buffered step observations/trace (+ deterministic episode fallback) | Captures multi-contact interactions across steps 1–10 without bloating every step's action JSON schema, and skips no-op routine runs or trivial chat turns. |
| **Retrieval & Injection** | **Deterministic budgeted retrieval** matching **user prompt + live screen dump** | Zero extra LLM calls; dynamically surfaces a contact's profile and history mid-run the moment their name appears on screen (e.g., WhatsApp inbox). |
| **Guardrails & Condensation** | Sensible defaults + optional **per-persona overrides** (`memoryConfig`), pinned-fact protection, threshold-triggered LLM condensation + deterministic pruning fallback | Bounds prompt token overhead and disk growth even offline or on small-context models. |
| **Storage & Lifecycle** | Separate per-persona atomic files (`persona_memories/<personaId>.json`), **enabled by default**, preserved across prompt edits/draft promotions/rollbacks, deleted with persona | Keeps `personas.json` lean, isolates memory from `previousVersionSnapshot` prompt rollbacks, and protects concurrent writes between main and overlay isolates. |
| **Import / Export** | Backward-compatible `persona_memories` payload in `TransferBundle` (`privateagent_bundle_v1`) with Export toggle (default `ON`) | Enables full state replication across devices while letting users toggle memory `OFF` when sharing clean persona templates publicly. |
| **UI / UX** | **Memory & Guardrails** card in `PersonaEditorScreen` + dedicated **3-tab Memory Inspector** from Persona cards & Editor | Lets users inspect, search, pre-seed/edit/pin facts & contact profiles, trigger **Condense Now**, or **Clear Memory** without cluttering the Persona JSON config editor. |

---

## 3. Three-Tier Memory Architecture

```
┌─────────────────────────────────────────────────────────────────────────┐
│                    PersonaMemoryState (per personaId)                   │
├─────────────────────────────────────────────────────────────────────────┤
│ Tier 1: Core Semantic Facts (List<PersonaCoreFact>)                     │
│  - Durable rules, pricing/FAQ facts, user preferences, learned patterns │
│  - Supports user `isPinned` flag (never auto-pruned or overwritten)     │
├─────────────────────────────────────────────────────────────────────────┤
│ Tier 2: Contact / Entity Profiles (List<PersonaEntityProfile>)          │
│  - Keyed by normalized entity name/identifier + aliases/channel         │
│  - Tone/interaction preferences, relationship summary, last seen        │
├─────────────────────────────────────────────────────────────────────────┤
│ Tier 3: Episodic Execution Log (List<PersonaEpisode>)                   │
│  - Timestamped runs (routine / task / chat / telegram)                  │
│  - Goal/query, entities involved, reply/action summary, outcome         │
│  - Tracks `isCondensed` flag; older batches condense into Tiers 1 & 2   │
└─────────────────────────────────────────────────────────────────────────┘
```

### Relationship to Existing Services
- **`SkillMemoryService` (`skills_memory.jsonl`)**: Remains dedicated to Jaccard-matched UI `ActionStep` fast-replay.
- **`RoutineLedgerService` (`routine_ledger.json`)**: Remains dedicated to 24h hash-based anti-looping deduplication in `TaskExecutor.executeAutonomousRoutine`. Persona Memory complements it with rich semantic/contact context across all execution modes.

---

## 4. Data Models

### 4.1 Persona Config Extension (`lib/models/agent_persona.dart`)
Add optional `memoryConfig` (`PersonaMemoryConfig`) on `AgentPersona`:
- `enabled`: `bool` (default `true`)
- `maxPromptChars`: `int` (default `2400`)
- `maxCoreFacts`: `int` (default `25`)
- `maxEntityProfiles`: `int` (default `60`)
- `maxEpisodes`: `int` (default `30`)
- `condenseThreshold`: `int` (default `15` uncondensed episodes)

Existing personas without `memory_config` in `personas.json` deserialize seamlessly with default values (`enabled: true`).

### 4.2 Memory State (`lib/models/persona_memory.dart`)
- **`PersonaCoreFact`**: `id`, `fact`, `category` (`rule` | `preference` | `fact` | `pattern`), `isPinned`, `importance` (`1–5`), `source`, `createdAt`, `updatedAt`.
- **`PersonaEntityProfile`**: `id`, `name`, `aliases`, `channel` (e.g., `whatsapp`, `telegram`, `email`, `general`), `preferences`, `summary`, `isPinned`, `interactionCount`, `lastInteractionAt`.
- **`PersonaEpisode`**: `id`, `timestamp`, `source` (`routine` | `task` | `chat` | `telegram`), `goalOrQuery`, `entities`, `summary`, `replySnippet`, `outcome` (`success` | `failed` | `cancelled` | `info`), `isCondensed`.
- **`PersonaMemoryState`**: `personaId`, `coreFacts`, `entityProfiles`, `episodes`, `lastCondensedAt`, `totalExecutionsRecorded`, `updatedAt`.

---

## 5. End-to-End Runtime Pipeline

### 5.1 Prompt-Time Retrieval (`PersonaMemoryService.buildPromptContext`)
Zero extra LLM calls. Given `(persona, queryText, screenContent?)`:
1. If `!persona.memoryConfig.enabled` or memory is empty, return empty string.
2. **Tier 1 (Core Facts)**: Include pinned facts first, then highest-importance/most recent facts up to the Tier 1 char budget (`~1,200` chars within total `maxPromptChars`).
3. **Tier 2 (Contact / Entity Profiles)**: Score profiles by exact/substring match of `name` and `aliases` against `queryText` + current `screenContent` (e.g., WhatsApp chat list or active thread), falling back to most recently interacted profiles if budget remains (up to top `5` profiles).
4. **Tier 3 (Episodic Log)**: Score episodes using entity overlap + keyword overlap + recency decay, selecting top `5` episodes within remaining `maxPromptChars`.
5. Render a compact, clearly delimited `PERSONA MEMORY` block.

### 5.2 Execution Surface Integration
- **`TaskExecutor.executeAutonomousRoutine`**:
  - Buffers concise step observations during the run (`click_text` targets, `type_text` replies, brief screen context snippets).
  - Re-builds dynamic `PERSONA MEMORY` per step using `routine.goalPrompt` + live `screenContent` so mid-run discovered contacts surface immediately.
  - Triggers selective post-run reflection upon completion.
- **`TaskExecutor.executeTask`**:
  - Re-builds dynamic `PERSONA MEMORY` per step using `userGoal` + live `screenContent`.
  - When `isSandboxMode == true` (`sandboxPersona` / `sandboxSkill` from `EvaluationWorkbenchScreen`), memory may be read for realistic previewing, while **all memory writes/reflections are strictly skipped**.
- **`HomeScreen._sendMessage` & `TelegramService._handleIncomingMessage`**:
  - Inject `PERSONA MEMORY` alongside `ACTIVE PERSONA INSTRUCTIONS` when calling `AiService.sendMessage` / `sendMessageStream`.
  - **Runtime Fix**: Wire `PersonaService().getActivePersona()` (`systemPromptModifier` + `temperatureOverride` + memory) into `TelegramService._handleIncomingMessage` (currently missing), and ensure `OverlayApp._initializeServices()` in `lib/overlay_main.dart` initializes `PersonaService()` so floating overlay tasks use the active persona and its memory.

### 5.3 Selective Non-Blocking Reflection (`PersonaMemoryService.recordExecution`)
- Runs asynchronously after returning the final response/result so user-facing latency is unaffected.
- **Skip Gate**: Skips LLM reflection on trivial chat acknowledgments (e.g., short greetings/acks) or no-op routine runs (e.g., `"no unread messages"`, zero actions taken).
- **Buffered Reflection Call**: Uses `AiService.sendStructuredJsonRequest` with:
  - Persona name/role
  - Execution source, goal/prompt, outcome, and buffered step observations (`contacts`, `replies`, `screen snippets`, `reasoning`)
  - Compact digest of current Core Facts & matched Entity Profiles (to avoid duplicates and update existing profiles rather than creating duplicates)
- **Structured Output**:
  - `should_remember` (`bool`)
  - `episode`: concise summary, `entities`, `reply_snippet`
  - `entity_updates`: upserted contact profiles (`name`, `channel`, `preferences`, `summary`)
  - `fact_updates`: new/updated core facts (with optional replacement target for contradictions)
- **Offline / Error Fallback**: Deterministically records a concise `PersonaEpisode` from the goal/reply/outcome without failing the task.

### 5.4 Guardrails & Periodic Condensation (`PersonaMemoryService.condenseMemory`)
- **Trigger**: Runs automatically (non-blocking) after `recordExecution` when `uncondensedEpisodes.length >= config.condenseThreshold`, or when Tier 1/Tier 2 exceeds character/count limits; also invokable manually via **Condense Now** in UI.
- **LLM Consolidation**:
  - Merges older uncondensed episodes into updated, deduplicated Core Facts and Contact/Entity Profiles.
  - Newer observations supersede contradictory older non-pinned facts.
  - **Pinned Protection**: Facts and profiles marked `isPinned == true` are preserved verbatim.
  - Marks processed episodes `isCondensed = true` and trims oldest condensed episodes beyond `config.maxEpisodes`.
- **Deterministic Fallback**: If offline or LLM fails, preserves all pinned items and trims oldest/lowest-importance unpinned entries so hard caps (`maxCoreFacts`, `maxEntityProfiles`, `maxEpisodes`, `maxPromptChars`) are always enforced.

---

## 6. Storage & Cross-Isolate Safety

- **Location**: `<ApplicationDocumentsDirectory>/persona_memories/<personaId>.json` (configurable `directoryProvider` and `skipDiskIo` for unit tests, mirroring `PersonaService`).
- **Atomic Writes**: Write to `<personaId>.json.tmp` with `flush: true` and rename over `<personaId>.json` (matching `ChatHistoryService` overlay handoff) so main UI isolate and `overlay_main.dart` isolate never corrupt files.
- **Staleness Check**: Compare file modification timestamp before read/write across isolates.
- **Persona Lifecycle**:
  - `PersonaService.enhancePersona` / `saveDraft` / `promoteDraft` / `rollbackPersona`: Memory remains keyed to the live `personaId` and is **not** overwritten by prompt rollbacks.
  - `PersonaService.promoteDraftAsNew`: Creates a new `personaId` with empty memory.
  - `PersonaService.deletePersona`: Deletes `persona_memories/<personaId>.json`.
  - `PersonaService.resetToDefaults`: Optionally clears default persona memories cleanly.

---

## 7. Import / Export & State Replication (`TransferBundle`)

- Extend `TransferBundle` (`lib/models/transfer_bundle.dart`, schema `'privateagent_bundle_v1'`) with an optional field:
  - `'persona_memories'`: `List<PersonaMemoryState>` (or map keyed by `persona_id`), defaulting to empty when absent so older v1 bundles remain 100% compatible.
- **`TransferHubScreen` Export Tab**:
  - Add **"Include Persona Memory"** toggle (default `ON` for cross-device state replication; toggle `OFF` to share clean persona templates without private contact data).
  - Show included memory counts in export summary.
- **`TransferBundleService` Import Review & Apply**:
  - Show memory stats (`X facts • Y contacts • Z episodes`) in `ImportItemReview<AgentPersona>` subtitle and `diffLines`.
  - Add an overwrite memory mode toggle in import review (**Replace local memory [Default]** vs **Merge with local memory**).
  - On **Clone**: Remap imported memory's `personaId` to the newly generated cloned persona ID.
  - On **Overwrite**: Apply imported memory using selected Replace or Merge strategy.
  - On **Skip**: Leave local memory untouched.

---

## 8. UI / UX Design

1. **`SkillsPersonasScreen` (Personas Tab)**:
   - Show compact memory status pill on each Persona card (e.g., `12 facts • 5 contacts • 9 episodes` or `Memory Off`).
   - Add quick **Memory** button on each Persona card opening the Memory Inspector directly.
2. **`PersonaEditorScreen`**:
   - Add a **Memory & Guardrails** card in the Visual Studio tab:
     - `Memory Enabled` switch
     - Prompt Memory Budget (`maxPromptChars`), Core Facts cap, Entity Profiles cap, Episodes cap, Auto-Condense threshold
     - Quick button to open **Memory Inspector**
3. **Dedicated 3-Tab `PersonaMemoryScreen` / Inspector**:
   - **Tab 1 — Core Facts**: Search/filter, add manual fact, edit, pin/unpin toggle, delete.
   - **Tab 2 — Contacts / Entities**: Search, add/edit contact profile (name, aliases, channel, preferences, summary, pin), delete.
   - **Tab 3 — Episodic Log**: Chronological execution history (`routine` / `task` / `chat` / `telegram` badges, entities, reply snippet, outcome, condensed indicator), delete individual episodes.
   - Top actions / summary bar: Memory usage meter against guardrails, **Condense Now** (with summary feedback), and **Clear Memory** confirmation dialog.

---

## 9. Key Codebase Touchpoints

- **Models**:
  - `lib/models/agent_persona.dart` (`PersonaMemoryConfig` on `AgentPersona`)
  - `lib/models/persona_memory.dart` *(new)*
  - `lib/models/transfer_bundle.dart` (optional `personaMemories` payload)
- **Services**:
  - `lib/services/persona_memory_service.dart` *(new — storage, retrieval, reflection, condensation, merge/replace)*
  - `lib/services/persona_service.dart` (cleanup memory on `deletePersona` / `resetToDefaults`)
  - `lib/services/task_executor.dart` (dynamic screen-aware injection, observation buffering, selective reflection in `executeTask` & `executeAutonomousRoutine`; read-only in sandbox)
  - `lib/services/ai_service.dart` (compose `memoryContext` into prompt cleanly)
  - `lib/services/telegram_service.dart` (wire active persona + memory into incoming Telegram chat)
  - `lib/services/transfer_bundle_service.dart` (bundle export toggle, import diff & Clone/Overwrite memory mapping)
- **UI & Entrypoints**:
  - `lib/screens/persona_memory_screen.dart` *(new — 3-tab Memory Inspector)*
  - `lib/screens/persona_editor_screen.dart` (Memory & Guardrails card)
  - `lib/screens/skills_personas_screen.dart` (Memory status badge & Inspector action)
  - `lib/screens/transfer_hub_screen.dart` (`Include Persona Memory` export toggle & import replace/merge control)
  - `lib/screens/home_screen.dart` (inject memory in chat & trigger selective reflection)
  - `lib/overlay_main.dart` (initialize `PersonaService` & `PersonaMemoryService` in overlay isolate)
- **Tests**:
  - `test/persona_memory_test.dart` *(new — serialization, budgeted retrieval & screen matching, selective reflection parsing, condensation & pinned-fact protection, deterministic fallback pruning, lifecycle cleanup, TransferBundle v1 backward compatibility & Clone/Overwrite/Merge import)*

---

## 10. Acceptance Criteria

- [ ] `AgentPersona` includes `PersonaMemoryConfig` (enabled by default) with per-persona guardrail overrides and backward-compatible JSON serialization.
- [ ] `PersonaMemoryService` manages 3-tier per-persona memory (`Core Facts`, `Contact/Entity Profiles`, `Episodic Log`) using atomic file writes safe across main and overlay isolates.
- [ ] Prompt-time retrieval injects bounded `PERSONA MEMORY` matching both user prompt and live screen dump without extra LLM calls.
- [ ] All live execution surfaces (`TaskExecutor` routines & tasks, `HomeScreen` chat, `TelegramService` chat, and `OverlayApp`) read & learn via selective, non-blocking reflection; `EvaluationWorkbenchScreen` sandbox runs remain strictly read-only.
- [ ] Periodic LLM condensation merges older episodes into Tiers 1 & 2, respects `isPinned` protection, enforces hard size caps, and falls back deterministically when offline.
- [ ] `TransferBundle` (`privateagent_bundle_v1`) & `TransferHubScreen` support optional memory export (default `ON`), diff previews, `Clone` ID remapping, and `Overwrite` replace/merge modes.
- [ ] `SkillsPersonasScreen`, `PersonaEditorScreen`, and the 3-tab Memory Inspector allow full inspection, manual seeding/editing/pinning, `Condense Now`, and `Clear Memory`.
- [ ] Unit tests cover all models, retrieval scoring, condensation guardrails, lifecycle cleanup, and import/export bundle replication.
