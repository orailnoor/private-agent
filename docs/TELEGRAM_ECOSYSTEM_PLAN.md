# Feature Specification: Unified Auto-Persona Routing & Full Telegram Ecosystem Integration (Issue #6)

**Branch:** `feature/issue-6-telegram-ecosystem`  
**Issue:** [#6 — Task request from telegram should automatically assume right persona](https://github.com/nozelrosario/private-ai-agent/issues/6)  
**Target:** Unified Auto-Persona Selection, Interactive Telegram Inline Keyboard Confirmation, Full Persona/Skill/Routine Ecosystem Routing, Rich Text & Outbound Media Sharing (Screenshots, Photos, Videos, Documents)

---

## 1. Executive Summary & Motivation

Currently, incoming Telegram commands handled by `TelegramService` (`lib/services/telegram_service.dart`) and `MacroForegroundService.kt` have several architectural limitations:
1. **Static Persona Binding**: Requests always use `PersonaService().getActivePersona()` (defaulting to `general_assistant`), and `ActionHandler` / `TaskExecutor` / `SkillRouterService` have no per-request `overridePersona` parameter — so scoped skills, persona instructions, and 3-tier `PersonaMemory` are not dynamically matched to the requested task.
2. **No Interactive Persona Confirmation**: `MacroForegroundService.kt` only polls `allowed_updates: ["message"]` (no `callback_query` support), preventing inline-button persona confirmation or alternate persona selection in Telegram.
3. **Disconnected Ecosystem**: `AiService._systemPrompt` is unaware of `CustomSkill`s and `AutonomousRoutine`s; Telegram routines only work via `/macros` and `/run`; `TelegramService` shares `_aiService._conversationHistory` with `HomeScreen`; `/stop` does not cancel interactive `ActionHandler` tasks; and `onConfirmationRequired` is not wired for `CustomSkill` confirmation gates over Telegram.
4. **Limited Outbound Responses & Media**: `_sendMessage` does not chunk responses over Telegram's 4096-character limit; `TaskExecutor` returns a brief 1-sentence `reasoning` on completion rather than extracted answers; and there is no support for sending Accessibility screenshots (`ScreenAutomationService.takeScreenshot`), local photos, videos, or documents back to Telegram.

This feature unifies **Auto-Select Persona Routing** across **UI Chat, Floating Overlay, and Telegram**, adds **Interactive Telegram Inline Keyboard Confirmation & Skill Checkpoints**, connects **Personas, Scoped Skills, Autonomous Routines, and Device Actions** through an **Ecosystem Router**, and upgrades Telegram outbound capabilities for **full text responses and media sharing**.

---

## 2. Core Design Decisions

| Component | Design Decision | Rationale |
|---|---|---|
| **Persona Selection Scope** | **Unified Auto-Select by default** across `HomeScreen`, `OverlayApp`, and `TelegramService`, falling back to `isDefault` (`General Assistant`); manual pin via UI chips or `/persona` | Prevents stale manual persona state from misrouting unrelated requests while preserving manual pinning when desired. |
| **Per-Request Propagation** | Pass resolved `AgentPersona` (`overridePersona`) through `ActionHandler.execute` → `TaskExecutor.executeTask` → `SkillRouterService.routeTaskWithSkills` & `PersonaMemoryService` | Ensures scoped skills, instructions, temperature, and 3-tier memory apply strictly to the selected persona without mutating unrelated UI state. |
| **Telegram Confirmation UX** | **Inline Keyboard** (`✅ Use <Persona>`, buttons for other personas, `❌ Cancel`) + text reply fallback; **2-minute safe cancel timeout** (with optional Settings toggle to auto-proceed) | Gives remote users clear control when a persona is auto-determined while skipping confirmation when a persona is explicitly specified or pinned. |
| **Ecosystem Routing** | Unified **Ecosystem / Persona Router** covering Personas, Scoped `CustomSkill`s, `AutonomousRoutine`s, Direct Device Actions, Media Actions, and Memory-backed Chat | Lets natural-language requests seamlessly leverage all app capabilities instead of falling back blindly to generic `open_app` or plain chat. |
| **Telegram Controls & Isolation** | Isolated Telegram chat history; rich slash commands (`/help`, `/personas`, `/persona`, `/skills`, `/routines`, `/run`, `/stop`, `/status`, `/history`, `/screenshot`); unified `/stop` cancelling both routines and `ActionHandler` tasks; inline `onConfirmationRequired` checkpoints | Fixes shared history leakage, exposes full ecosystem management over Telegram, and enforces `CustomSkill` safety gates remotely. |
| **Rich Text & Media Sharing** | 4096-char message chunking; `TaskExecutor` optional `final_response` field; multipart `sendPhoto`, `sendVideo`, `sendDocument` (50MB Bot API check); `/screenshot` + screenshot action; Android `MediaStore` lookup + runtime media permissions | Enables returning complete extracted answers, live Accessibility screenshots, and device photos/videos/files directly in Telegram. |
| **Access Control & Settings** | Zero-config access (no Chat ID allowlist friction) + concurrency busy guard + `SettingsScreen` toggles (auto-proceed on confirmation timeout, attach final screenshot on task complete) | Keeps personal bot setup effortless while preventing overlapping execution races and giving control over confirmation timeouts/screenshots. |

---

## 3. Architecture & Runtime Flows

### 3.1 Unified Persona & Ecosystem Router (`lib/services/persona_router_service.dart`)
Given `(String request, List<AgentPersona> personas, List<CustomSkill> skills, List<AutonomousRoutine> routines)`:
1. **Explicit Override Check**:
   - Check if `PersonaService` is in pinned mode (not `auto`), or if the user explicitly specified a persona in the request (`/persona <name> <task>`, `@PersonaName ...`, or explicit phrasing). If matched, mark `wasAutoSelected = false`.
2. **Fast Deterministic Pre-Check + LLM Routing**:
   - For trivial greetings/acks without action intent, fall back immediately to the `isDefault` persona (`General Assistant`) with zero extra latency.
   - Otherwise call `AiService.sendStructuredJsonRequest` with compact summaries of all live `AgentPersona`s (name, description, scoped skills) and `AutonomousRoutine`s (name, description, linked `personaId`) to determine:
     - `intent_type`: `'routine'` | `'skill_or_task'` | `'direct_action'` | `'media_share'` | `'chat'`
     - `persona_id`: best matching persona ID (falling back to `isDefault` persona if none clearly fits)
     - `confidence`: `0.0..1.0`
     - `rationale`: concise 1-sentence reason
     - `matched_routine_id`: optional `AutonomousRoutine.id` if request intends to run/toggle a routine
     - `routine_action`: `'run'` | `'enable'` | `'disable'` (optional)

### 3.2 Telegram Inline Keyboard & Callback Pipeline
- **Native Kotlin (`MacroForegroundService.kt` & `MainActivity.kt`)**:
  - Update `pollTelegramUpdates` to request `"allowed_updates": ["message", "callback_query"]`.
  - Parse incoming `callback_query` updates (`callback_query.id`, `from`/`message.chat.id`, `message.message_id`, `data`) and dispatch via `MainActivity` queue & `MethodChannel` (`onTelegramCallbackQuery` + pending queue drain on cold start).
  - Handle non-text/command continuity safely while deduplicating via `update_id`.
- **Dart (`RoutineSchedulerService` & `TelegramService`)**:
  - Add `sendMessageWithKeyboard`, `editMessageText`, `answerCallbackQuery`, and `sendChatAction`.
  - When `PersonaRouterService` auto-selects a persona for an actionable Telegram request (or specialized non-default persona):
    - Send Inline Keyboard confirmation prompt with:
      - `✅ Use <Suggested Persona>` (`persona_confirm:<requestId>:<personaId>`)
      - Alternate persona buttons (`persona_pick:<requestId>:<otherId>`)
      - `❌ Cancel` (`persona_cancel:<requestId>`)
    - Also accept matching text replies (`yes`, `approve`, `cancel`, `no`, or a persona name) while pending.
    - Wait up to **2 minutes**:
      - Default: cancel safely and notify user on timeout.
      - Optional Settings toggle (`telegram_persona_auto_proceed_timeout`): auto-proceed with the LLM's suggested persona when timeout expires.
  - **Unified Confirmation Checkpoints**:
    - Upgrade `TelegramService.requestConfirmation` to send Inline Keyboard `✅ Approve` / `❌ Reject` buttons (retaining `YES` / `NO` text fallback).
    - Wire `onConfirmationRequired: requestConfirmation` directly into `_actionHandler.execute(...)` inside `TelegramService` so `CustomSkill` confirmation steps work seamlessly over Telegram.

### 3.3 Full App Ecosystem & Isolated History
- **Per-Request `overridePersona` Propagation**:
  - `ActionHandler.execute(..., AgentPersona? persona)` passes `persona` to `TaskExecutor.executeTask(..., overridePersona: persona)`.
  - `TaskExecutor._executeTaskInternal`: resolves `effectivePersona = sandboxPersona ?? overridePersona ?? (PersonaService().isAutoPersonaMode ? defaultFallback : PersonaService().getActivePersona())`.
  - When `overridePersona != null`, `SkillRouterService.routeTaskWithSkills` routes strictly against `overridePersona.assignedSkillIds` (fixing the bug where `routeTask` always queried the global active persona!).
  - `HomeScreen._sendMessage` and `OverlayApp._sendTask` also resolve via `PersonaRouterService` when `PersonaService().isAutoPersonaMode` is `true`, displaying which persona handled each UI Chat message.
- **Routine Execution & Toggling via Natural Language**:
  - If the router identifies `matched_routine_id`, Telegram executes `RoutineSchedulerService().triggerRoutine(id, isManual: true)` or toggles `RoutineService().toggleRoutine` + `syncAllSchedules` cleanly (using the routine's linked `personaId`).
- **Isolated Telegram Conversation History**:
  - Maintain a dedicated `_telegramConversationHistory` inside `TelegramService` (passed into `AiService.sendMessage(..., historyOverride: _telegramConversationHistory)` or stateless prompt builder) so Telegram exchanges never overwrite or mix with `HomeScreen` chat history, while still reading & learning into `PersonaMemoryService` (`source: 'telegram'`).
- **Slash Commands**:
  - `/help`: List commands & usage examples (including `@PersonaName` / `/persona <name> <task>`).
  - `/personas`: Show all personas, current mode (`Auto` or pinned persona), and inline buttons to pin or switch to `Auto`.
  - `/persona <name|auto> [optional task]`: Pin a persona, switch back to `auto`, or run one-shot task with `<name>` immediately.
  - `/skills`: List enabled `CustomSkill`s with categories & parameters.
  - `/routines` / `/macros`: List `AutonomousRoutine`s with inline `▶ Run` / `⏸ Toggle` actions.
  - `/run <name>` / `/macro <name>`: Run a routine immediately.
  - `/stop`: Cancel BOTH `RoutineSchedulerService().cancelActiveRoutine()` AND `_actionHandler.cancelTask()` (and any pending persona/checkpoint prompt).
  - `/status`: Report Accessibility service state, Shizuku status, Background Listener state, active persona mode, and running task/routine status.
  - `/history`: Show recent runs from `TaskHistoryLogger.readHistory()`.
  - `/screenshot`: Capture current screen via `ScreenAutomationService.takeScreenshot()` and upload via `sendPhoto`.

### 3.4 Rich Outbound Responses & Media Sharing
- **4096-Char Message Chunking**:
  - Split messages exceeding 4096 chars on newline/whitespace boundaries into sequential `sendMessage` calls, validating HTTP 200 & JSON `ok == true` (with automatic plain-text retry if Markdown formatting fails).
- **Full Extracted Answers from `TaskExecutor`**:
  - Update `_taskSystemPrompt` in `lib/services/task_executor.dart` to accept optional `"final_response": "complete answer or extracted information for the user"` alongside `"reasoning"`.
  - When `action == 'done'` or `is_complete == true`, return `final_response` when non-empty (falling back to `reasoning` / `'Done.'`), enabling full multi-sentence/structured answers for screen-reading requests.
- **Screenshots & Local Media (`Images`, `Videos`, `Documents`)**:
  - Add multipart upload helpers to `TelegramService`: `sendPhotoBytes`, `sendPhotoFile`, `sendVideoFile`, `sendDocumentFile` (checking Telegram's 50MB Bot API upload limit with a clear error message if exceeded).
  - Add new actions in `ActionHandler` & `AiService._systemPrompt`:
    - `take_screenshot`: Captures JPEG via `ScreenAutomationService.takeScreenshot()`, optionally returning base64/path so `TelegramService` uploads it directly via `sendPhotoBytes`.
    - `send_media`: Searches/retrieves matching local photo, video, or document from Android `MediaStore` (`Images`, `Video`, `Downloads`) or an explicit path via native `MainActivity.kt` MethodChannel (`queryDeviceMedia`, `readMediaFile`) and sends it via `sendPhotoFile` / `sendVideoFile` / `sendDocumentFile`.
  - Declare Android permissions in `AndroidManifest.xml` (`READ_MEDIA_IMAGES`, `READ_MEDIA_VIDEO`, `READ_EXTERNAL_STORAGE` with `android:maxSdkVersion="32"`) and prompt/check via `permission_handler` when media access is requested.
  - Optional `SettingsScreen` toggle (`Attach screenshot after Telegram tasks`) automatically captures & sends a post-task screenshot when enabled.

### 3.5 Zero-Config Access, Concurrency Guard & Settings
- Keep zero-config Telegram bot access (no Chat ID allowlist required).
- Add a concurrency busy guard in `TelegramService` (`_isExecutingCommand`) and against `RoutineSchedulerService().isRoutineRunning` so overlapping requests receive a clear busy message with `/stop` option instead of colliding.
- Expose Settings controls in `SettingsScreen` (`Telegram Remote Access` card):
  - `Auto-proceed on persona confirmation timeout` (default `false` — safe cancel after 2 minutes)
  - `Attach final screenshot on Telegram tasks` (default `false`)

---

## 4. Key Codebase Touchpoints

- **Native Android**:
  - `android/app/src/main/AndroidManifest.xml` (`READ_MEDIA_IMAGES`, `READ_MEDIA_VIDEO`, `READ_EXTERNAL_STORAGE` maxSdk 32)
  - `android/app/src/main/kotlin/com/orailnoor/privateagent/MacroForegroundService.kt` (`allowed_updates: ["message", "callback_query"]` + callback dispatch)
  - `android/app/src/main/kotlin/com/orailnoor/privateagent/MainActivity.kt` (callback queue/MethodChannel + `MediaStore` query/file read channels)
- **Models & Services**:
  - `lib/services/persona_service.dart` (`isAutoPersonaMode` state + persistence, default `true`, persona lookup helpers)
  - `lib/services/persona_router_service.dart` *(new — unified LLM + fast-path persona & ecosystem router)*
  - `lib/services/ai_service.dart` (ecosystem-aware routing hints, isolated history support in `sendMessage`)
  - `lib/services/action_handler.dart` (accept `AgentPersona? persona` & `TelegramMediaCallback` / screenshot & `send_media` actions)
  - `lib/services/task_executor.dart` (`overridePersona` propagation, `SkillRouterService.routeTaskWithSkills` scoped routing, `final_response` extraction on completion)
  - `lib/services/routine_scheduler_service.dart` (`onTelegramCallbackQueryCallback` & pending callback drain)
  - `lib/services/screen_automation_service.dart` (`getPendingTelegramCallbacks`, `queryDeviceMedia`, `readFileBytes` bridges)
  - `lib/services/telegram_service.dart` (inline keyboards, callback resolution, persona confirmation flow, ecosystem routing, chunked `sendMessage`, multipart `sendPhoto`/`sendVideo`/`sendDocument`, rich slash commands, unified `/stop`, concurrency guard, isolated history)
- **UI**:
  - `lib/screens/home_screen.dart` (`Auto` chip in `_buildPersonaSelectorBar`, per-message persona badge, unified routing via `PersonaRouterService`)
  - `lib/overlay_main.dart` (resolve persona via `PersonaRouterService` when in `Auto` mode)
  - `lib/screens/skills_personas_screen.dart` (show `Auto-Select` status / toggle cleanly alongside manual pin)
  - `lib/screens/settings_screen.dart` (timeout auto-proceed & attach screenshot toggles in Telegram card)
- **Tests**:
  - `test/telegram_ecosystem_test.dart` *(new — `PersonaRouterService` auto-detection & explicit override, Telegram inline keyboard confirmation & timeout/cancel/auto-proceed, ecosystem routing to routines/skills/actions, 4096-char message chunking, `TaskExecutor` `overridePersona` & `final_response` extraction, `/stop` cancellation, multipart media payload limits & upload handling)*

---

## 5. Acceptance Criteria

- [ ] **Unified Auto-Select Mode**: `Auto` persona routing is default across Telegram, `HomeScreen` UI Chat, and `OverlayApp`, falling back to `isDefault` (`General Assistant`) when appropriate, while UI chips and `/persona` still support manual pinning.
- [ ] **Telegram Persona Confirmation**: Unspecified Telegram requests determine the best persona via LLM and send an Inline Keyboard (`✅ Use <Persona>`, alternative personas, `❌ Cancel`, plus text fallback) with a 2-minute safe cancel timeout (and Settings toggle to auto-proceed on timeout).
- [ ] **End-to-End Persona & Skill Enforcement**: Selected `overridePersona` propagates through `ActionHandler` → `TaskExecutor` → `SkillRouterService` and `PersonaMemoryService`, and `requiresConfirmation` skill checkpoints trigger Inline Keyboard approval on Telegram.
- [ ] **Routine & Slash Command Integration**: Natural-language requests can match/run/toggle `AutonomousRoutine`s; `/help`, `/personas`, `/persona`, `/skills`, `/routines`/`/macros`, `/run`, `/stop` (cancelling both routines and active tasks), `/status`, `/history`, and `/screenshot` all work reliably.
- [ ] **Isolated History & Concurrency**: Telegram uses isolated conversation history (without mixing with `HomeScreen`) and guards against concurrent execution collisions.
- [ ] **Rich Text & Media Sharing**: Responses > 4096 chars auto-chunk cleanly; `TaskExecutor` supports full `final_response` extraction; `/screenshot`, `take_screenshot`, and `send_media` (via Android `MediaStore` + multipart `sendPhoto`/`sendVideo`/`sendDocument` with 50MB check) deliver images, videos, and files to Telegram.
- [ ] **Unit Tests**: `test/telegram_ecosystem_test.dart` covers routing, confirmation callbacks & timeouts, ecosystem dispatch, chunking, full answer extraction, and media uploads.
