# PrivateAgent: Master Technical Knowledge Base

> **Version:** `1.0.7+2032` (`pubspec.yaml`)  
> **Repository:** `nozelrosario/private-ai-agent`  
> **Target Platform:** Android 8.0+ (API 26 to API 35+)  
> **Framework:** Flutter (Dart SDK `^3.10.3`) + Native Android Kotlin  

---

## Table of Contents

1. [System Overview & Core Philosophy](#1-system-overview--core-philosophy)
2. [Architecture & Runtime Flow](#2-architecture--runtime-flow)
3. [Complete File-by-File Inventory](#3-complete-file-by-file-inventory)
4. [Subsystems Deep-Dive](#4-subsystems-deep-dive)
5. [Native MethodChannel & EventChannel API Reference](#5-native-methodchannel--eventchannel-api-reference)
6. [File System & Storage Locations](#6-file-system--storage-locations)

---

## 1. System Overview & Core Philosophy

**PrivateAgent** is a privacy-first autonomous Android mobile automation agent. It enables any OpenAI-compatible LLM (DeepSeek, NVIDIA NIM, Groq, Ollama, LM Studio, OpenRouter, or custom self-hosted endpoints) to perceive live Android UI hierarchies, route across specialized agent personas with persistent 3-tier memory, execute deterministic or LLM-guided multi-step tasks, and run 24/7 in the background via exact alarms, native Android event listeners, and Telegram remote control.

### Key Architectural Pillars
1. **Screen Perception & Coordinate Geometry:** Inspects `AccessibilityWindowInfo` / `AccessibilityNodeInfo` trees, filters out invisible/off-screen elements and PrivateAgent's own overlay controls, calculates bounding-box center coordinates, and dispatches native clicks, text input, scrolls, and swipes.
2. **Persistent Headless Runtime (`AgentEngineManager` + `AgentRuntimeService`):** Maintains a single shared cached `FlutterEngine` (`"private_agent_engine"`) initialized inside `MacroForegroundService` so Telegram commands, persona routing, and scheduled/event-driven routines execute deterministically even when `MainActivity` is closed or the device is locked.
3. **Unified Auto-Select Persona Routing (`PersonaRouterService`):** Defaults to `Auto` mode across App Chat, Telegram, and Floating Overlay, resolving the best `AgentPersona` and ecosystem intent (`routine`, `skill_or_task`, `direct_action`, `media_share`, or `chat`), while supporting manual chip pinning and `@PersonaName` / `/persona` overrides.
4. **3-Tier Stateful Persona Memory (`PersonaMemoryService`):** Stores per-persona Core Semantic Facts, Contact/Entity Profiles, and Episodic Logs in atomic JSON files, injecting screen-aware memory with zero extra LLM calls and consolidating episodes via periodic LLM reflection and condensation.
5. **Custom Skills, AI Composer & Evaluation Workbench:** Supports parameterized SOP recipes (`CustomSkill`), composable `use_skill` sub-skills, Teach-by-Demonstration (`TeachModeService`), AI skill/persona generation & enhancement (`LlmComposerService`), isolated draft staging with 1-step rollback, and a 3-tab Evaluation Workbench (`EvaluationWorkbenchScreen`).
6. **Scalable Multi-Trigger Autonomous Routines (`TriggerRegistry` + Native Listeners):** Extends routines from single schedules to declarative multi-trigger OR matching across `time_interval`, `time_daily`, `new_notification`, `boot_completed`, `incoming_call`, and `new_sms`, with native `TriggerIndexPrefs` pre-filtering, `{{trigger.*}}` templating, FNV-1a anti-looping deduplication, and active-user gating.
7. **Unified FIFO Queue & Multi-Surface Emergency Stop (`TaskQueueService` + Native Stop Pill):** Serializes all UI-control tasks (`maxQueueSize = 25`) with cancellable startup jitter (`500–2500ms`) and renders a draggable edge-docked **`⏹ Stop`** pill via `TYPE_ACCESSIBILITY_OVERLAY`.
8. **Unified Transfer Hub (`TransferBundle`):** Replicates Skills, Personas, Routines, and Persona Memories across devices via `privateagent_bundle_v1` JSON bundles with recursive dependency resolution, diff previews, and `Skip` / `Clone` / `Overwrite` resolution.

---

## 2. Architecture & Runtime Flow

```mermaid
flowchart TD
    subgraph Inputs["Input & Event Sources"]
        Chat["App Chat / Voice / Overlay"]
        TG["Telegram Poller (MacroForegroundService)"]
        Events["Native Listeners & Exact Alarms (Notif / SMS / Call / Boot / Timer)"]
    end

    Chat --> Router["PersonaRouterService (Auto / Pin / @Override)"]
    TG --> Engine["AgentEngineManager (Persistent FlutterEngine) + AgentRuntimeService"]
    Events --> PreFilter["TriggerIndexPrefs Pre-Filter"] --> Engine
    Engine --> Router
    Engine --> Sched["RoutineSchedulerService + TriggerRegistry"]

    Router --> Queue["TaskQueueService (Global FIFO + 500-2500ms Jitter)"]
    Sched --> Queue

    Queue --> Exec["TaskExecutor"]

    subgraph Execution["Cognitive & Memory Layer"]
        Exec <--> SM["SkillMemoryService (Jaccard Fast-Replay)"]
        Exec <--> SR["SkillRouterService (Scoped CustomSkills)"]
        Exec <--> PM["PersonaMemoryService (3-Tier Facts, Profiles, Episodes)"]
        Exec <--> Ledger["RoutineLedgerService (24h FNV-1a Dedupe)"]
        Exec <--> Rec["RecoveryEngine (Self-Healing)"]
        Exec <--> AI["AiService (String-Aware JSON Repair & Retry)"]
    end

    Exec --> Bridge["MainActivity MethodChannel (com.privateagent/accessibility)"]
    Bridge <--> AAS["AgentAccessibilityService (UI Tree, Gestures, Keep-Awake, Stop Pill)"]
    Exec --> Shizuku["ShizukuService / OS Intents"]
```

---

## 3. Complete File-by-File Inventory

### 3.1 Root & CI Configuration
- `pubspec.yaml`: Project metadata (`version: 1.0.7+2032`, Dart SDK `^3.10.3`), dependencies (`http`, `speech_to_text`, `flutter_tts`, `installed_apps`, `url_launcher`, `android_intent_plus`, `flutter_contacts`, `permission_handler`, `shared_preferences`, `path_provider`, `flutter_local_notifications`, `volume_controller`, `screen_brightness`, `shizuku_api`, `share_plus`, `intl`, `flutter_overlay_window`, `flutter_markdown`), and path override for `./local_plugins/flutter_overlay_window`.
- `analysis_options.yaml`: Standard Flutter lint rules (`package:flutter_lints/flutter.yaml`).
- `devtools_options.yaml`: Flutter DevTools extension preferences.
- `test_parse.dart`: Standalone utility script used for testing JSON extraction edge cases.
- `.github/workflows/android-release.yml`: GitHub Actions CI/CD workflow running `flutter test`, decoding `KEYSTORE_BASE64`, building universal & split-ABI APKs for `beta` (`develop`) and `stable` (`v*` tags), verifying signatures via `apksigner`, generating `SHA256SUMS.txt`, and publishing GitHub Releases/Pre-releases.

### 3.2 Application Entry Points & Config (`lib/`)
- `lib/main.dart`: Declares `main()` and `@pragma("vm:entry-point") void overlayMain()`. Initializes theme (`ValueNotifier<ThemeMode>`), checks `onboarding_completed`, initializes `AgentRuntimeService().ensureInitialized()` (up to 8s timeout) when onboarding is complete, and launches `PrivateAgentApp`.
- `lib/overlay_main.dart`: Standalone widget tree (`OverlayApp`) for the floating overlay isolate. Integrates `PersonaService`, `PersonaMemoryService`, `PersonaRouterService`, `TaskQueueService`, `TaskExecutor`, speech recognition, and file-based atomic message handoff (`ChatHistoryService`).
- `lib/config/feature_flags.dart`: Static compile-time toggles (`FeatureFlags.floatingOverlayEnabled = false`).
- `lib/config/flavor_config.dart`: Runtime Android flavor inspection via `appFlavor`, exposing `isBeta`, `packageName` (`com.orailnoor.privateagent` vs `com.orailnoor.privateagent.beta`), and `appName` (`PrivateAgent` vs `PrivateAgent Beta`).

### 3.3 Data Models (`lib/models/`)
- `lib/models/agent_action.dart`: `AgentAction` (`action`, `params`, `response`) and `availableActions`.
- `lib/models/agent_persona.dart`: `PersonaMemoryConfig` (`enabled`, `maxPromptChars`, `maxCoreFacts`, `maxEntityProfiles`, `maxEpisodes`, `condenseThreshold`) and `AgentPersona` (`id`, `name`, `description`, `avatarIcon`, `systemPromptModifier`, `assignedSkillIds`, `isDefault`, `temperatureOverride`, `draftOfPersonaId`, `enhancementRationale`, `previousVersionSnapshot`, `memoryConfig`).
- `lib/models/autonomous_routine.dart`: `RoutineExecutionMode` (`autonomous`, `supervised`), `ScheduleType` (`interval`, `dailyTime`), `RoutineSchedule` (legacy compatibility + `.toRoutineTrigger()`), `RoutineGuardrails` (`maxStepsPerRun`, `maxDurationSeconds`, `pauseOnConsecutiveFailures`), and `AutonomousRoutine` (`triggers`, `activeUserPolicy`, `effectiveTriggers`, automatic migration from `schedule` in `fromJson`).
- `lib/models/chat_message.dart`: `ChatMessage` (includes optional `personaName` badge and `AgentActionResult`) and `AgentActionResult` (`actionType`, `success`, `details`, `metadata` for media/screenshots).
- `lib/models/custom_skill.dart`: `SkillActionTypes` (12 canonical action types + legacy alias normalizer), `SkillParameter`, `RecipeStep` (supports `referencedSkillId`, `parameterMappings`, `requiresConfirmation`, `confirmationMessage`), and `CustomSkill` (includes `draftOfSkillId`, `enhancementRationale`, `previousVersionSnapshot`, `referencedSkillIds`).
- `lib/models/persona_memory.dart`: `PersonaCoreFact`, `PersonaEntityProfile`, `PersonaEpisode`, `PersonaMemoryState`, and `MemoryCondensationResult`.
- `lib/models/routine_ledger_entry.dart`: `RoutineLedgerEntry` with deterministic FNV-1a `computeHash(sender, snippet)` for 24h reply deduplication.
- `lib/models/routine_trigger.dart`: `isHourInActiveWindow()`, `RoutineActiveUserPolicy` (`postpone5m`, `skip`, `runImmediately`), `TriggerQueuePolicy` (`skipIfQueuedOrRunning`, `allowStack`, `replacePending`), `BuiltinTriggerTypes`, `RoutineTrigger`, `TriggerEvent`, and `TriggerSimulationResult`.
- `lib/models/saved_skill.dart`: `ActionStep` and `SavedSkill` (`isReliable` threshold: `successCount >= 1` and failure rate `< 30%`).
- `lib/models/transfer_bundle.dart`: `ImportConflictAction` (`overwrite`, `clone`, `skip`), `TransferBundle` (`schema: 'privateagent_bundle_v1'`, `skills`, `personas`, `routines`, `personaMemories`), `DependencyResolutionResult`, `ImportItemReview<T>`, `ImportMissingDependency`, `ImportReviewPlan` (`overwriteReplacesMemory`), and `ImportApplyResult`.

### 3.4 Utilities (`lib/utils/`)
- `lib/utils/json_helpers.dart`: `JsonHelpers` (`asString`, `asOptionalText`, `asTextBlock`, `asBool`, `asInt`, `asDouble`, `asStringList`) preventing runtime cast exceptions when LLMs return unexpected scalar/boolean/list types.

### 3.5 Core Services (`lib/services/`)
- `lib/services/action_handler.dart`: Executes single-step actions (`open_app`, `launch_package`, `make_call`, `send_sms`, `search_contact`, `set_alarm`, `set_timer`, `set_volume`, `set_brightness`, `run_adb_command`, `send_email`, `open_url`, `read_screen`, `click_element`, `type_on_screen`, `scroll_screen`, `press_back`, `lock_screen`, `take_screenshot`, `send_media`) and queues `execute_task` onto `TaskQueueService` with optional `AgentPersona` override.
- `lib/services/agent_runtime_service.dart`: Process-level singleton owning `AiService`, `ActionHandler`, and `TelegramService`, initializing all services (`CustomSkillService`, `PersonaService`, `PersonaMemoryService`, `RoutineService`, `RoutineLedgerService`, `RoutineSchedulerService`, `TelegramService`), buffering Telegram messages while UI is detached, draining pending native triggers, and starting `MacroForegroundService`.
- `lib/services/ai_service.dart`: OpenAI-compatible HTTP client (`/chat/completions`, streaming & stateless `sendTaskMessage`, `sendStructuredJsonRequest` with `parseRetries` and `8192` token escalation, `/models` querying with `nvidiaFreeChatModels` filtering, `<think>` stripping, and string-aware JSON extraction/sanitization/truncation repair).
- `lib/services/alarm_service.dart`: Native Android alarm and timer intent launcher.
- `lib/services/app_launcher_service.dart`: Installed app lookup (`installed_apps`), fuzzy app name matching, package launching, and URL launching.
- `lib/services/chat_history_service.dart`: Stores `chat_history_sessions.json` and manages atomic `.tmp` → `.json` overlay handoff packets in `overlay_chat_handoff/`.
- `lib/services/communication_service.dart`: `tel:`, `sms:`, and `mailto:` intent handling.
- `lib/services/contacts_service.dart`: Reads and formats device contacts via `flutter_contacts`.
- `lib/services/custom_skill_service.dart`: CRUD for `custom_skills.json`, draft isolation (`saveDraft`, `promoteDraft`, `promoteDraftAsNew`, `discardDraft`, `rollbackSkill`), recursive composable sub-skill expansion (`resolveExpandedSteps` with cycle protection), and reference checks (`findReferencesToSkill`).
- `lib/services/evaluation_service.dart`: Computes `EvaluationDiffResult` (field/parameter/skill/step diffs), simulates `SkillDryRunComparison` and `PersonaDryRunComparison` (`simulateSkillDryRun`, `simulatePersonaDryRun`) with read-only memory preview.
- `lib/services/llm_composer_service.dart`: Catalog-aware AI generation and enhancement (`generateSkillFromDescription`, `enhanceSkill`, `refineSkillDraft`, `generatePersonaFromDescription`, `enhancePersona`, `refinePersonaDraft`) with duplicate detection, failure trace context, and `8192` token headroom.
- `lib/services/notification_service.dart`: Local task completion/cancellation/error notifications via `flutter_local_notifications` (guarded for headless/test environments).
- `lib/services/persona_memory_service.dart`: Per-persona 3-tier memory persistence (`persona_memories/<personaId>.json` via atomic `.tmp` + rename and mtime checks), zero-LLM screen-aware `buildPromptContext()`, async `recordExecution()`, LLM & deterministic fallback `condenseMemory()`, and `mergeMemory()` / `replaceMemory()`.
- `lib/services/persona_router_service.dart`: Unified Auto-Select & Ecosystem Router (`resolveRequest`) supporting `@PersonaName` / phrase overrides, pinned mode, trivial greeting fast-path, LLM catalog classification (`routine`, `skill_or_task`, `direct_action`, `media_share`, `chat`), and keyword fallback.
- `lib/services/persona_service.dart`: CRUD for `personas.json`, default personas (`general_assistant`, `messaging_specialist`, `device_operator`, `media_agent`), `isAutoPersonaMode` state (`auto_persona_mode`), `pinPersona()`, draft isolation/promotion/rollback, and memory cleanup on delete/reset.
- `lib/services/recovery_engine.dart`: Diagnoses failed screen actions (`wait`, `press_back` for keyboards, `scroll`, `press_home`).
- `lib/services/routine_ledger_service.dart`: 24-hour FNV-1a deduplication ledger (`routine_ledger.json`, max 500 entries).
- `lib/services/routine_scheduler_service.dart`: Handles native `MethodChannel` callbacks (`onRoutineTriggered`, `onTriggerEvent`, `onRoutineStopped`, `onTelegramMessageReceived`, `onTelegramCallbackReceived`), `buildNativeTriggerIndex()`, `handleTriggerEvent()` (filter matching, active window, per-trigger cooldown, `TriggerQueuePolicy`), `TaskQueueService` enqueuing, `RoutineActiveUserPolicy` gating, wake/relock lifecycle, and pending trigger draining.
- `lib/services/routine_service.dart`: CRUD for `autonomous_routines.json`, neutral handling of `'postponed'`/`'skipped'` in `recordRunResult()` so active-user gating never trips `pauseOnConsecutiveFailures`, and import/export helpers.
- `lib/services/screen_automation_service.dart`: Dart bridge over `MethodChannel('com.privateagent/accessibility')` for screen dumps, compressed descriptions, gestures, screenshots, keyguard/wake/keep-awake/Stop-pill state, native trigger index sync, SAF/MediaStore file & media access, runtime app version info (`getAppVersionInfo` / `AppVersionInfo`), and runtime permission checks.
- `lib/services/shizuku_service.dart`: Elevated ADB shell command execution via `shizuku_api`.
- `lib/services/skill_memory_service.dart`: JSONL persistence (`skills_memory.jsonl`) and Jaccard similarity fast-replay matching (`> 0.6`).
- `lib/services/skill_router_service.dart`: Routes tasks against scoped `CustomSkill`s (`routeTaskWithSkills`, prioritizing user-created skills over system templates, with keyword fallback) and extracts parameter values.
- `lib/services/system_control_service.dart`: Programmatic media volume (`volume_controller`) and screen brightness (`screen_brightness`) adjustments.
- `lib/services/task_executor.dart`: Core multi-step autonomous execution loop for both `executeTask()` (ad-hoc/sandbox/recipe tasks) and `executeAutonomousRoutine()` (scheduled/event routines with `TRIGGER EVENT` + `{{trigger.*}}` injection, dual-stage LLM evaluator, ledger context, unlock skill replay, keep-awake, cancellable delays/AI races, `final_response` extraction, and `PersonaMemoryService` observation buffering).
- `lib/services/task_history_logger.dart`: Appends structured execution records (`goal`, `status`, `total_tokens`, `steps_taken`, `trace`, `timestamp`) to `task_history.jsonl` and computes analytics.
- `lib/services/task_queue_service.dart`: Global serialized FIFO execution queue (`maxQueueSize = 25`), randomized startup jitter (`500–2500ms`), zone-based re-entrancy guard, `cancelCurrent()`, `cancelQueuedTask()`, `cancelQueuedTasksForRoutine()`, `cancelAll()`, `addStopObserver()`, and native Stop overlay synchronization.
- `lib/services/teach_mode_service.dart`: Streams `EventChannel('com.privateagent/accessibility_events')` into editable `RecipeStep` drafts.
- `lib/services/telegram_service.dart`: Full Telegram Bot API client—isolated conversation history, persona confirmation inline keyboards (`pc:` / `pp:` / `px:`) with 2-min timeout, skill checkpoint approvals (`confirm_approve:` / `confirm_reject:`), natural-language & slash stop handling, 4096-char chunking, multipart `sendPhoto`/`sendVideo`/`sendDocument` (50 MB cap), slash command suite (`/help`, `/personas`, `/persona`, `/skills`, `/routines`, `/macros`, `/run`, `/macro`, `/queue`, `/stop`, `/stop all`, `/screenshot`, `/history`, `/status`), and `notifyRoutineActivity()`.
- `lib/services/transfer_bundle_service.dart`: Dependency resolution (`resolveExportDependencies`), `buildBundleAsync()`, `analyzeBundleJson()` conflict & diff analysis, and `applyImportPlan()` handling `Skip` / `Clone` (with memory ID remapping) / `Overwrite` (`Replace` or `Merge` memory) plus `RoutineSchedulerService.syncAllSchedules()`.
- `lib/services/trigger_registry.dart`: Declarative `TriggerDescriptor` registry for `time_interval`, `time_daily`, `new_notification`, `boot_completed`, `incoming_call`, and `new_sms`, including form field schemas, payload documentation, permission mapping, `matchesTextFilter()`, `renderTemplate()` (`{{trigger.*}}`), `buildPromptContextBlock()`, and `simulateEvaluation()`.
- `lib/services/voice_service.dart`: `speech_to_text` and `flutter_tts` wrapper.

### 3.6 UI Screens & Widgets (`lib/screens/` & `lib/widgets/`)
- `lib/screens/home_screen.dart`: Main Chat/Agent workspace with mode switcher, `Auto` + Persona selector chips, Active Routines banner, drawer with past chat sessions and About & Updates shortcut, voice input, real-time Stop control, and per-message persona badges.
- `lib/screens/onboarding_screen.dart`: 3-step setup wizard (*Welcome → Permissions → AI Setup*), including "Restricted setting" Accessibility guidance, optional routine trigger permissions, and provider quick-setup cards (`DeepSeek`, `Groq`, `NVIDIA`, `Ollama`, `Local Server`, `Custom`).
- `lib/screens/settings_screen.dart`: Comprehensive settings for Theme, AI Engine Configuration (`Local Server`, `Ollama Cloud`, `DeepSeek`, `Groq`, `NVIDIA`, `Custom` + `/models` Fetch), Tuning & Boundaries, Behavior & Extensions, Telegram Remote Access (`Auto-Proceed After Persona Timeout`, `Attach Screenshot After Telegram Tasks`), 24/7 Background Service & Power (Battery Optimization, Alarms & Reminders, Full Screen Intent), Screen Control, App Permissions, Shizuku, Personas & Custom Skills + Transfer Hub shortcuts, and About & Updates summary card.
- `lib/screens/about_screen.dart`: Dedicated About, Releases, Documentation, and Credits screen displaying live Android version/build/channel metadata, direct GitHub Releases & Issues links, essential repository markdown guides, open-source licenses, and maintainer/upstream contributor GitHub attributions (`AboutProjectLinks`).
- `lib/screens/skills_personas_screen.dart`: 3-tab hub (*Agent Personas*, *Skills Library*, *Routines*) with category/status filters, AI draft indicators, 1-step rollback, memory summary pills, quick links to `PersonaMemoryScreen`, `AiComposerSheet`, `EvaluationWorkbenchScreen`, and `TransferHubScreen`.
- `lib/screens/persona_editor_screen.dart`: 2-tab (*Visual Studio* / *JSON Editor*) persona editor including temperature override, scoped skills, and **Memory & Guardrails** configuration (`enabled`, `maxPromptChars`, caps, `condenseThreshold`).
- `lib/screens/persona_memory_screen.dart`: 3-tab Memory Inspector (*Core Facts*, *Contacts / Entities*, *Episodic Log*) with search, manual CRUD/pinning, usage meters, **Condense Now**, and **Clear Memory**.
- `lib/screens/skill_editor_screen.dart`: 2-tab (*Visual Composer* / *JSON Editor*) skill studio supporting all 12 `SkillActionTypes`, parameter chips, composable `use_skill` parameter mappings, and confirmation checkpoint configuration.
- `lib/screens/routine_editor_screen.dart`: 2-tab (*Visual Form* / *JSON Code*) routine studio with Quick Starter Templates, dynamic multi-trigger builder, installed-app multi-picker, inline lazy permission chips, `activeUserPolicy` selector, and **Test Trigger** Dry-Run Simulator.
- `lib/screens/evaluation_workbench_screen.dart`: 3-tab (*Diff & Audit*, *Dry-Run*, *Live Test*) candidate evaluation sandbox with Promote / Save as New / Discard actions.
- `lib/screens/transfer_hub_screen.dart`: 2-tab (*Export Bundle*, *Import Bundle*) unified bundle studio with dependency auto-inclusion, `Include Persona Memory` toggle, SAF/MediaStore file import/export, share sheet, diff inspection, and bulk/per-item conflict resolution.
- `lib/screens/task_history_screen.dart`: 2-tab (*History*, *Queue*) observability screen displaying success analytics, expandable step-by-step reasoning/evaluator timeline cards, 1-tap trace copy, live active/queued task cards, and per-task / **Clear All** cancellation.
- `lib/widgets/ai_composer_sheet.dart`: Bottom sheet for natural-language skill/persona creation, enhancement (with failure trace context), duplicate warnings, and multi-turn draft refinement.
- `lib/widgets/message_bubble.dart`: Markdown chat bubble widget displaying optional `personaName` chip and `AgentActionResult` status/details.

### 3.7 Android Native Implementation (`android/`)
- `android/app/src/main/kotlin/com/orailnoor/privateagent/AgentAccessibilityService.kt`: Extends `AccessibilityService`. Handles `dumpScreen()` (filtering `ownPackageName` and invisible/zero-size nodes), `clickByText()`, `clickAtCoordinates()`, `typeText()`, `pressEnter()`, `scroll()`, `swipe()`, `takeScreenshot()` (API 30+), `isUserActivelyInteracting()`, `keepAwakeOwners` invisible `1×1` `TYPE_ACCESSIBILITY_OVERLAY` window, and the draggable edge-docked native **`⏹ Stop`** pill (`updateStopOverlay()`).
- `android/app/src/main/kotlin/com/orailnoor/privateagent/AgentEngineManager.kt`: Singleton managing the shared cached `FlutterEngine` (`ENGINE_ID = "private_agent_engine"`), initializing Dart entrypoints headlessly and launching Activities across Android 14+ Background Activity Launch (BAL) boundaries (`launchActivitySafely()`).
- `android/app/src/main/kotlin/com/orailnoor/privateagent/AgentNotificationListenerService.kt`: `NotificationListenerService` filtering by `TriggerIndexPrefs`, ignoring own package, ongoing/foreground, and group-summary notifications (unless opted in), deduplicating 2s bursts, and dispatching `new_notification` events.
- `android/app/src/main/kotlin/com/orailnoor/privateagent/BootReceiver.kt`: Listens for `BOOT_COMPLETED`, `QUICKBOOT_POWERON`, and `MY_PACKAGE_REPLACED` to restore `MacroForegroundService` and `AgentEngineManager`; dispatches `boot_completed` trigger alarms **only** on real device boots (`isDeviceBoot`).
- `android/app/src/main/kotlin/com/orailnoor/privateagent/CallTriggerReceiver.kt`: Listens for `PHONE_STATE`, coalesces Android 9+ paired `RINGING` broadcasts (`300ms` settle window), differentiates `ringing` vs `missed_call` (`RINGING` → `IDLE` without `OFFHOOK`), resolves contact names when `READ_CONTACTS` is granted, and degrades cleanly when `READ_CALL_LOG` is denied.
- `android/app/src/main/kotlin/com/orailnoor/privateagent/SmsTriggerReceiver.kt`: Listens for `SMS_RECEIVED`, concatenates multi-part PDUs per sender, resolves contact names, and dispatches `new_sms` events.
- `android/app/src/main/kotlin/com/orailnoor/privateagent/TriggerIndexPrefs.kt`: Persists the active routine trigger subscription index (`enabled_event_types`, `notification_packages`, `boot_triggers`, `routine_active_user_policies`) in `PrivateAgentPrefs` for zero-wakeup pre-filtering.
- `android/app/src/main/kotlin/com/orailnoor/privateagent/MacroAlarmScheduler.kt`: Schedules `TRIGGER_ROUTINE` and `TRIGGER_EVENT` alarms via `AlarmManager.setExactAndAllowWhileIdle()` (with graceful fallback to `setAndAllowWhileIdle()` and `0–3000ms` bounded alarm jitter).
- `android/app/src/main/kotlin/com/orailnoor/privateagent/MacroWakeReceiver.kt`: Handles `TRIGGER_ROUTINE`, `TRIGGER_EVENT`, `STOP_ROUTINE`, and `STOP_BACKGROUND_SERVICE` broadcasts, enforcing `TriggerIndexPrefs` active-user policies (`postpone5m` preserving payload, `skip`, `runImmediately`), acquiring `WakeLock`, and booting `AgentEngineManager`.
- `android/app/src/main/kotlin/com/orailnoor/privateagent/MacroForegroundService.kt`: `START_STICKY` foreground service (`specialUse|dataSync`) running the 24/7 native Kotlin Telegram poller (`allowed_updates: ["message", "callback_query"]`), holding `PARTIAL_WAKE_LOCK` + `WIFI_MODE_FULL_HIGH_PERF` + execution `SCREEN_BRIGHT_WAKE_LOCK`, handling native emergency stop intents, and managing dual notification channels (`CHANNEL_ID` low-importance listener & `EXECUTION_CHANNEL_ID` high-priority `fullScreenIntent` wakeup).
- `android/app/src/main/kotlin/com/orailnoor/privateagent/MainActivity.kt`: Hosts `AgentEngineManager`'s cached engine (`shouldDestroyEngineWithHost() = false`), registers `MethodChannel("com.privateagent/accessibility")` and `EventChannel("com.privateagent/accessibility_events")`, handles lockscreen flags (`setShowWhenLocked`, `setTurnScreenOn`, `dismissKeyguardWithCallback`), persists ACK queues (`pending_routines`, `pending_routine_queue`, `pending_trigger_events`, `pending_telegram_queue`, `pending_telegram_callbacks`, `pending_stop`), and implements SAF JSON picker, MediaStore Downloads export, and MediaStore media query/cache helpers.
- `android/app/src/main/kotlin/com/orailnoor/privateagent/Test.kt`: Minimal Accessibility `ACTION_IME_ENTER` compile check utility.
- `android/app/src/main/AndroidManifest.xml`, `android/app/src/main/res/xml/accessibility_service_config.xml`, `android/app/build.gradle.kts`, and `android/app/src/beta/res/mipmap-*/`.

### 3.8 Local Plugins (`local_plugins/`)
- `local_plugins/flutter_overlay_window/`: Vendored overlay window plugin with `OverlayMain` platform channel bridging.
- `local_plugins/agent_native/`: Unused standalone plugin scaffold.

### 3.9 Automated Test Suite (`test/`)
8 test files totaling 94 unit and widget tests:
- `test/ai_service_test.dart`: String-aware `extractJsonObject()`, syntax/truncation repair, structured JSON retry, and `filterNvidiaFreeModels()`.
- `test/autonomous_routines_test.dart`: `AutonomousRoutine` / `RoutineSchedule` serialization, `RoutineLedgerEntry` FNV-1a hashing, and `TaskHistoryLogger` trace formatting.
- `test/custom_skills_and_personas_test.dart`: `CustomSkill`, `RecipeStep`, `SkillActionTypes`, and `AgentPersona` scoping.
- `test/llm_composer_and_transfer_test.dart`: Draft isolation, in-place promotion, 1-step rollback, composable `use_skill` expansion & cycle detection, `LlmComposerService` JSON coercion, `EvaluationService` diffs/dry-runs, and `TransferBundleService` v1 export/import.
- `test/persona_memory_test.dart`: 3-tier memory serialization, atomic cross-isolate persistence, budgeted query + screen-dump retrieval, reflection parsing, LLM + offline condensation guardrails, pinned-fact protection, lifecycle cleanup, and `TransferBundle` memory replication.
- `test/routine_triggers_test.dart`: Legacy schedule migration, `TriggerRegistry` schemas/matchers/extensibility/`{{trigger.*}}` templating, `RoutineSchedulerService` cooldowns/queue policies/active-user gating, `TaskExecutor` trigger prompt injection, and `RoutineEditorScreen` widget tests.
- `test/task_queue_and_stop_test.dart`: `TaskQueueService` FIFO serialization, stacking & startup jitter, `RoutineSchedulerService` queue integration, Telegram natural-language stop / `/stop all` / `/queue`, `TaskExecutor` cancellable delays & Stop overlay state sync, `TaskHistoryScreen` Queue tab widget tests, and `AgentRuntimeService` headless initialization.
- `test/telegram_ecosystem_test.dart`: `PersonaService` Auto/Pin lookup, `PersonaRouterService` determination, Telegram 4096-char chunking, multipart upload checks, inline keyboard confirmation & timeouts, slash commands, `ActionHandler` media actions, and `TaskExecutor` scoped skills + `final_response`.

---

## 4. Subsystems Deep-Dive

### 4.1 Accessibility Hierarchy, Screen Compression & Native Floating Stop Pill
- **Bounds & Gestures:** `AgentAccessibilityService.dumpScreen()` inspects `windows` (or `rootInActiveWindow`), skips any window belonging to `ownPackageName`, filters `!isVisibleToUser` or zero-size rectangles, and records `[left, top, right, bottom]` bounds. `clickAtCoordinates(x, y)` dispatches a 100ms `GestureDescription` stroke.
- **Screen Compression (`ScreenAutomationService.getCompressedScreenDescription`):** Strips status bar noise (battery, clock, Do Not Disturb, signal icons, internal stop labels), truncates labels over 50 chars, converts class names (`TextView` → `text`, `Button` → `btn`, `Switch` → `toggle`, `EditText` → `input`), highlights keyword matches with `*`, and outputs compact lines like `[12]* btn "Send" [tap] center:(940,1850)`.
- **Floating Stop Pill (`updateStopOverlay`):** Renders an interactive `TYPE_ACCESSIBILITY_OVERLAY` window (`FLAG_NOT_FOCUSABLE | FLAG_LAYOUT_IN_SCREEN`) docked to the screen edge. Tapping expands/collapses or invokes `MainActivity.dispatchEmergencyStop(context, clearQueue = false)`. Showing it does not require `SYSTEM_ALERT_WINDOW`, and `ownPackageName` filtering prevents the LLM from perceiving it.

### 4.2 Persistent Headless Engine & Lockscreen Lifecycle
1. `MainActivity.provideFlutterEngine()` attaches to `AgentEngineManager.getOrCreateEngine()`, and `shouldDestroyEngineWithHost()` returns `false` so closing the UI Activity leaves the Dart engine running inside `MacroForegroundService`.
2. When a background routine or Telegram command runs while the screen is off or locked:
   - `MacroForegroundService.triggerFullScreenWakeup()` posts a silent `PRIORITY_MAX` notification with a BAL-opted-in `fullScreenIntent`.
   - `MainActivity.onCreate()` sets `setShowWhenLocked(true)` and `setTurnScreenOn(true)` before `super.onCreate()`.
   - `TaskExecutor` / `RoutineSchedulerService` acquires `AgentAccessibilityService` keep-awake ownership (`keepAwakeOwners`: `fgs_execution`, `task_executor`, `routine_executor`, `telegram_service`, `routine_scheduler`), creating an invisible `1×1` `FLAG_KEEP_SCREEN_ON` overlay across external apps.
   - If Keyguard dismissal or `unlockSkillId` needs access to the OS lockscreen, `setShowWhenLocked(false)` temporarily uncovers the lockscreen during `dismissKeyguard()` / swipe.
   - In `finally` (deferred if `TaskQueueService().hasQueuedTasks` is true), the engine presses Home, calls `lockScreen()` if `wasLockedInitially == true`, releases keep-awake owners, and returns `MacroForegroundService` to low-power listener mode.

### 4.3 LLM Action Grammar, String-Aware JSON Repair & NVIDIA NIM
`TaskExecutor._taskSystemPrompt` instructs the LLM to output:
```json
{
  "action": "click_text | click_at | type_text | press_enter | scroll | swipe | press_back | press_home | open_app | lock_screen | wait | done",
  "params": {},
  "reasoning": "1-sentence justification",
  "is_complete": false,
  "final_response": "optional complete extracted answer when completing informational tasks"
}
```
`AiService.extractJsonObject()` handles messy LLM output by:
1. Stripping `<think>...</think>` reasoning blocks.
2. Scanning fenced (` ```json `) blocks, unclosed fences, and top-level `{...}` objects using string-aware brace tracking (`_sliceBalancedJsonObject`).
3. Sanitizing JS `//` / `/* */` comments, trailing commas, unescaped newlines/control characters, and invalid escape sequences (`_sanitizeJsonSyntax`).
4. Repairing truncated tails and mismatched container closers (`}` closing unclosed `[` arrays in LIFO order via `_repairTruncatedOrMismatchedJson`).
5. Escalating `minMaxTokens` up to `8192` on `length` truncation retries inside `sendStructuredJsonRequest()`.
6. Automatically raising `_effectiveMaxTokens` to `4096` for NVIDIA NIM's reasoning default (`z-ai/glm-5.2`) and intersecting `/models` against `AiService.nvidiaFreeChatModels`.

### 4.4 Skill Memory & Self-Healing Recovery
- **`SkillMemoryService` (`skills_memory.jsonl`):** Records successful `ActionStep` sequences. Incoming prompts remove stop words and compute Jaccard similarity $J(A, B) = |A \cap B| / |A \cup B|$. Matches $> 0.6$ with `isReliable == true` (`successCount >= 1` and failure rate $< 30\%$) replay directly without LLM tokens.
- **`RecoveryEngine`:** Intervenes when repeated actions fail—issuing `wait` on loading screens, `press_back` if a soft keyboard (`gboard`/`keyboard`) covers targets, `scroll` on scrollable views, or `press_home` when app launch fails.

### 4.5 Custom Skills, AI Composer & Evaluation Workbench
- **Composable Sub-Skills:** Steps with `action_type_hint: "use_skill"` and `referenced_skill_id` expand recursively via `CustomSkillService.resolveExpandedSteps()` with `parameter_mappings` substitution and cycle detection.
- **Draft Isolation & Rollback:** `LlmComposerService` generates new skills/personas or enhances existing ones into isolated drafts (`draftOfSkillId` / `draftOfPersonaId`) stored in `custom_skills.json` / `personas.json` but excluded from live routing until promoted. `promoteDraft()` saves the previous live item into `previousVersionSnapshot` for 1-step `rollbackSkill()` / `rollbackPersona()`.
- **Evaluation Sandbox:** `EvaluationWorkbenchScreen` passes `sandboxSkill`, `sandboxPersona`, and `sandboxParameters` to `TaskExecutor.executeTask()`. Sandbox mode disables `SkillMemoryService` reads/writes and keeps `PersonaMemoryService` strictly read-only.

### 4.6 Unified Auto-Select Persona Routing (`PersonaRouterService`)
1. Checks for explicit prefixes (`@PersonaName ...`, `use <Persona> to ...`, `/persona <name> <task>`).
2. If `!forceAuto && !PersonaService().isAutoPersonaMode`, uses the pinned persona.
3. Fast-paths trivial greetings (`hi`, `hello`, `thanks`, etc.) to `getDefaultFallbackPersona()`.
4. Otherwise sends the live persona + scoped skill + routine catalog to `AiService.sendStructuredJsonRequest()` (`temperatureOverride: 0.15`) to classify `persona_id`, `confidence`, `rationale`, `intent_type` (`routine | skill_or_task | direct_action | media_share | chat`), `matched_routine_id`, and `routine_action` (`run | enable | disable`), with deterministic keyword fallback if offline.

### 4.7 3-Tier Persona Memory Architecture (`PersonaMemoryService`)
- **Tier 1 (`PersonaCoreFact`):** `rule | preference | fact | pattern`, `importance: 1..5`, `isPinned`.
- **Tier 2 (`PersonaEntityProfile`):** `name`, `aliases`, `channel`, `preferences`, `summary`, `interactionCount`, `lastInteractionAt`, `isPinned`.
- **Tier 3 (`PersonaEpisode`):** `source` (`routine | task | chat | telegram`), `goalOrQuery`, `entities`, `summary`, `replySnippet`, `outcome`, `isCondensed`.
- **Defaults (`PersonaMemoryConfig`):** `enabled: true`, `maxPromptChars: 2400` (clamped `400..12000`), `maxCoreFacts: 25`, `maxEntityProfiles: 60`, `maxEpisodes: 30`, `condenseThreshold: 15`.
- **Execution Flow:** `buildPromptContext()` allocates ~1200 chars to Tier 1 (pinned first, then importance/recency), scores Tier 2 by name/alias overlap against `queryText` + live `screenContent` (top 5), and fills remaining budget with scored Tier 3 episodes (top 5). Post-run `recordExecution()` skips trivial/no-op runs and reflects asynchronously over buffered step observations, triggering `condenseMemory()` when `uncondensedEpisodeCount >= condenseThreshold`.

### 4.8 Autonomous Routines & Scalable Multi-Trigger System
- **Native Pre-Filtering (`TriggerIndexPrefs`):** Dart syncs `buildNativeTriggerIndex()` to `PrivateAgentPrefs` whenever routines change. Native receivers (`AgentNotificationListenerService`, `SmsTriggerReceiver`, `CallTriggerReceiver`, `BootReceiver`) discard unrelated events in Kotlin without waking `FlutterEngine`.
- **Templating & Prompt Context:** `TriggerRegistry.renderTemplate()` replaces `{{trigger.<key>}}` placeholders (including smart cross-schema fallbacks like `text` ↔ `big_text`/`body` and `sender` ↔ `contact_name`/`phone_number`/`title`), and `buildPromptContextBlock()` injects a bounded `TRIGGER EVENT` digest into `TaskExecutor`.
- **Cooldowns, Queue & Active-User Gating:**
  - `RoutineTrigger.cooldownSeconds` deduplicates rapid events per `(routineId, triggerId)`.
  - `TriggerQueuePolicy` handles collisions (`skipIfQueuedOrRunning`, `allowStack`, `replacePending` via `TaskQueueService.cancelQueuedTasksForRoutine()`).
  - `RoutineActiveUserPolicy` (`postpone5m`, `skip`, `runImmediately`) is enforced natively in `MacroWakeReceiver` and before execution in `RoutineSchedulerService`. Postponed alarms preserve `triggerType` and `triggerPayloadJson`, and `'postponed'` / `'skipped'` statuses never increment `consecutiveFailures`.
- **Anti-Looping Ledger:** `RoutineLedgerService` stores FNV-1a hashes of `(sender, snippet)` for 24 hours in `routine_ledger.json` (max 500 entries).

### 4.9 Unified Serialized FIFO Queue (`TaskQueueService`)
- All UI automation enters `TaskQueueService.enqueue()` tagged with `QueuedTaskSource` (`routineScheduled`, `routineManual`, `telegram`, `homeChat`, `overlay`, `externalTrigger`), capped at `maxQueueSize = 25`.
- Enforces `500–2500ms` cancellable startup jitter (`defaultRandomStartupDelay()`) plus zone-reentrant inline execution (`_activeTaskZoneKey`) when nested helpers call inside the active task zone.
- `cancelCurrent()` aborts startup jitter, calls `active.onCancel`, notifies stop observers (`addStopObserver`), and advances to the next queued item. `cancelAll()` clears the queue and cancels the active task.

### 4.10 Telegram Ecosystem Integration
- **Native Poller (`MacroForegroundService`):** Long-polls `getUpdates` (`timeout: 20`, `allowed_updates: ["message", "callback_query"]`), persists `last_dispatched_update_id`, answers callbacks immediately, and dispatches emergency stop commands directly if Dart isn't attached yet.
- **Interactive Confirmations & Timeouts:** `_promptPersonaConfirmation()` displays inline persona pickers (`pc:`, `pp:`, `px:`) with a 2-minute timer (safe cancel by default, or auto-proceed if `telegram_auto_proceed_persona_timeout` is enabled). `requestConfirmation()` handles `CustomSkill` `requires_confirmation` and `supervised` routine gates (`confirm_approve:` / `confirm_reject:`).
- **Rich Output & Media:** `chunkMessage()` splits replies over 4096 chars cleanly on paragraph/line/space boundaries and retries without `parse_mode` on Markdown errors. `take_screenshot` uploads Base64 JPEG screenshots (`sendPhotoBytes`), while `send_media` queries Android `MediaStore` (`queryDeviceMedia` + `copyMediaToCache`) and uploads via `sendPhoto` / `sendVideo` / `sendDocument` up to Telegram's 50 MB limit.

### 4.11 Unified Transfer Hub (`privateagent_bundle_v1`)
`TransferBundleService` resolves transitive dependencies (`Routine` → `Persona` + `unlockSkillId` → `assignedSkillIds` → recursive `referencedSkillIds`), omits transient draft/rollback snapshots, optionally embeds `persona_memories`, and analyzes conflicts during import with `Skip`, `Clone` (remapping cloned persona IDs onto bundled memories), and `Overwrite` (`overwriteReplacesMemory` Replace vs Merge).

### 4.12 Dual-Channel Flavors & Release Signing
- `android/app/build.gradle.kts` defines `stable` (`com.orailnoor.privateagent`) and `beta` (`com.orailnoor.privateagent.beta` via `applicationIdSuffix = ".beta"`), setting `appLabel`, `accessibilityLabel`, and `${applicationId}.shizuku` manifest placeholders dynamically.
- Release signing resolves CI environment variables (`KEYSTORE_PATH`, `KEYSTORE_PASSWORD`, `KEY_ALIAS`, `KEY_PASSWORD`), then `android/key.properties`, then local debug fallback (strictly forbidden when `CI == "true"`).

---

## 5. Native MethodChannel & EventChannel API Reference

### `MethodChannel("com.privateagent/accessibility")` (Dart → Kotlin)

| Category | Method Names |
| :--- | :--- |
| **Diagnostics & Settings** | `ping`, `logToNative`, `getAppVersionInfo`, `isServiceRunning`, `openAccessibilitySettings`, `openAppDetailsSettings`, `checkOverlayPermission`, `requestOverlayPermission`, `checkNativePermissions`, `requestNativePermissions` |
| **Screen Reading & Input** | `dumpScreen`, `takeScreenshot`, `clickByText`, `clickAt`, `typeText`, `pressEnter`, `scroll`, `swipe`, `pressBack`, `pressHome`, `openNotifications`, `getCurrentPackage`, `showToast`, `moveTaskToBack`, `launchPackage` |
| **Lockscreen & Keep-Awake** | `isKeyguardLocked`, `isScreenInteractive`, `isUserInteracting`, `wakeScreen`, `dismissKeyguard`, `setKeepScreenOn`, `setShowWhenLocked`, `setTaskKeepAwake`, `lockScreen`, `canUseFullScreenIntent`, `requestFullScreenIntentPermission`, `acquireWakeLock`, `releaseWakeLock` |
| **Stop Overlay & Background FGS** | `updateStopOverlay`, `showMacroOverlay`, `hideMacroOverlay`, `startBackgroundService`, `stopBackgroundService`, `isBackgroundServiceRunning`, `startRoutineForegroundService`, `stopRoutineForegroundService`, `requestIgnoreBatteryOptimizations`, `isIgnoringBatteryOptimizations` |
| **Alarms, Triggers & Queues** | `markDartReady`, `consumePendingStop`, `scheduleRoutineAlarm`, `cancelRoutineAlarm`, `canScheduleExactAlarms`, `requestExactAlarmPermission`, `getPendingRoutine`, `getPendingRoutines`, `getPendingRoutineTriggers`, `getPendingTriggerEvents`, `syncTriggerIndex`, `isNotificationAccessEnabled`, `openNotificationAccessSettings` |
| **Telegram Poller & Queues** | `getPendingTelegramMessage`, `getPendingTelegramMessages`, `getPendingTelegramCallbacks`, `reloadTelegramPoller` |
| **Storage & MediaStore** | `pickJsonFile`, `saveJsonFileToDownloads`, `queryDeviceMedia`, `copyMediaToCache` |

### `MethodChannel("com.privateagent/accessibility")` (Kotlin → Dart)
- `onRoutineTriggered` (`routine_id`, `trigger_type`, `trigger_payload_json`)
- `onTriggerEvent` (`event_id`, `trigger_type`, `payload`, `received_at`)
- `onRoutineStopped` (`clearQueue`)
- `onBackgroundServiceStopped`
- `onTelegramMessageReceived` (`chatId`, `text`, `messageId`)
- `onTelegramCallbackReceived` (`callbackId`, `chatId`, `messageId`, `data`)

### `EventChannel("com.privateagent/accessibility_events")` (Kotlin → Dart)
Streams manual touch/scroll events (`{"type": "click", "text": ..., "x": ..., "y": ...}` and `{"type": "scroll"}`) for `TeachModeService`, excluding `ownPackageName` interactions.

---

## 6. File System & Storage Locations

### Application Sandbox (`getApplicationDocumentsDirectory()`, e.g. `/data/user/0/<packageId>/app_flutter/`)
- `custom_skills.json`: All `CustomSkill` recipes and isolated AI skill drafts.
- `personas.json`: All `AgentPersona` definitions, `memory_config` guardrails, and isolated AI persona drafts.
- `persona_memories/<personaId>.json`: Atomic 3-tier `PersonaMemoryState` files per persona.
- `autonomous_routines.json`: Configured `AutonomousRoutine` definitions, `RoutineTrigger` lists, and failure/run counters.
- `routine_ledger.json`: 24-hour anti-looping FNV-1a deduplication ledger (bounded to 500 entries).
- `skills_memory.jsonl`: Recorded UI macro `SavedSkill` sequences for Jaccard fast-replay.
- `task_history.jsonl`: Append-only execution trace records with token counts, step reasoning, and evaluator outcomes.
- `chat_history_sessions.json`: Saved conversational chat sessions from `HomeScreen`.
- `overlay_chat_handoff/<microsecond>.json`: Atomic handoff packets passed from `OverlayApp` isolate to `HomeScreen`.

### Android Preferences
- `FlutterSharedPreferences`: API credentials (`api_key`, `api_base_url`, `api_model`, `api_max_steps`, `api_disable_max_steps`, `api_temperature`, `api_max_tokens`, `api_use_screen_compression`, `api_use_system_prompt`), `active_persona_id`, `auto_persona_mode`, `themeMode`, `onboarding_completed`, `background_service_enabled`, Telegram settings (`telegram_bot_token`, `telegram_enabled`, `telegram_last_chat_id`, `telegram_auto_proceed_persona_timeout`, `telegram_attach_task_screenshot`).
- `PrivateAgentPrefs` (Native Kotlin): `active_trigger_index` (`TriggerIndexPrefs`), `alarm_keys_<routineId>`, `last_dispatched_update_id`, Call state machine keys (`call_last_state`, `call_ringing_number`, `call_was_offhook`, `call_ringing_emitted`), and persistent cold-start ACK queues (`pending_routines`, `pending_routine_queue`, `pending_trigger_events`, `pending_telegram_queue`, `pending_telegram_callbacks`, `pending_stop`).
