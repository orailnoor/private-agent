# PrivateAgent: Master Technical Knowledge Base

> **Version:** `1.1.0+2033` (`pubspec.yaml`)  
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
6. **Scalable Multi-Trigger Autonomous Routines & Global Priority Sequencing (`TriggerRegistry` + `RoutineService` + Native Listeners):** Extends routines from single schedules to declarative multi-trigger OR matching across `time_interval`, `time_daily`, `new_notification`, `boot_completed`, `incoming_call`, and `new_sms`, with native `TriggerIndexPrefs` pre-filtering, canonical `#1..#N` global execution priority (`reorderRoutines` / `getPriorityRank`), `{{trigger.*}}` templating, 5-tier `RoutineTelegramNotifyLevel` (`off`, `hitlOnly`, `basic`, `important`, `detailed`), persona-scoped skill injection, FNV-1a anti-looping deduplication, and lockscreen-aware active-user gating.
7. **Agentic Human-in-the-Loop (`ask_human` & `notify_user`) & Origin-Aware Channel Routing:** Exposes dynamic `notify_user` (non-blocking progress alert) and `ask_human` (`confirm`, `choice`, `text` with screenshot + `sensitive: true` log/memory redaction) tools inside `TaskExecutor`, routing local UI runs strictly to `InAppHitlService` and automated routines / Telegram runs strictly to `TelegramService` multi-checkpoint queues.
8. **Barrier-Safe Priority & FIFO Queue with HITL Suspend/Yield & Multi-Surface Stop (`TaskQueueService` + Native Stop Pill):** Serializes UI-control tasks (`maxQueueSize = 25`) with cancellable startup jitter (`500–2500ms`), keeps interactive tasks (`homeChat`, `telegram`, `routineManual`, `overlay`) strictly FIFO as queue barriers while sorting automated routines (`routineScheduled`, `externalTrigger`) by global `(priorityRank, enqueueSeq)` behind earlier barriers (including idle startup burst settling and live reprioritization), suspends blocking `ask_human` tasks into `waitingTasks` while releasing wake/overlay locks so other runs proceed immediately, resumes answered runs via `_resumeQueue` ahead of unstarted queued items, renders an edge-docked draggable **`⏹ Stop`** pill via `TYPE_ACCESSIBILITY_OVERLAY`, and cleanly returns completed background/criteria runs Home with wake-locks and overlay released (`isBusyBeyondCurrentTask`).
9. **Unified Transfer Hub (`TransferBundle`):** Replicates Skills, Personas, Routines, and Persona Memories across devices via `privateagent_bundle_v1` JSON bundles with recursive dependency resolution, diff previews (including `telegramNotifyLevel`), and `Skip` / `Clone` / `Overwrite` resolution.
10. **Unified Native Device Tools, Scoped Storage + SAF & Origin-Channel Media Delivery (#34):** Exposes 29 structured phone/hardware/scoped-storage tools (`AgentToolRegistry` + `DeviceToolsService` over `com.privateagent/device_tools`) across UI-enabled and Accessibility-disabled runs, strictly respects Play-Store Scoped Storage (`filesDir/agent_workspace/`, `MediaStore`, user-granted SAF folders—zero `MANAGE_EXTERNAL_STORAGE`), enforces background hardware & HITL safety gates (`HardwareSettingsService`), and routes captured photos/clips/files directly back to the originating channel (Telegram multipart upload or In-App `MessageBubble` attachment card) instead of stalling on Android's Share Sheet.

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

    Router --> Queue["TaskQueueService (Priority + FIFO Barriers + Suspend/Yield + isBusyBeyondCurrentTask)"]
    Sched --> Queue

    Queue --> Exec["TaskExecutor + HITL Tools + OriginChannel Delivery"]

    subgraph Execution["Cognitive, Tooling, HITL & Memory Layer"]
        Exec <--> SM["SkillMemoryService (Jaccard Replay; Skips Dynamic Tools & HITL)"]
        Exec <--> SR["SkillRouterService (Scoped CustomSkills)"]
        Exec <--> PM["PersonaMemoryService (3-Tier Facts, Profiles, Episodes)"]
        Exec <--> Ledger["RoutineLedgerService (24h FNV-1a Dedupe)"]
        Exec <--> Rec["RecoveryEngine (Self-Healing + Type Wait)"]
        Exec <--> AI["AiService (String-Aware JSON Repair & Retry)"]
        Exec <--> HITL["InAppHitlService / TelegramService + HitlSettingsService"]
        Exec <--> Tools["AgentToolRegistry (29 Tools) + DeviceToolsService + HardwareSettings"]
    end

    Exec --> Bridge["MainActivity MethodChannel (com.privateagent/accessibility)"]
    Bridge <--> AAS["AgentAccessibilityService (UI Tree, Gestures, Keep-Awake, Stop Pill)"]
    Tools --> DeviceBridge["MainActivity MethodChannel (com.privateagent/device_tools)"]
    DeviceBridge <--> Helpers["Native Helpers (Camera2, Scoped File/SAF, Hardware, Comms)"]
    Exec --> Shizuku["ShizukuService / OS Intents"]
```

---

## 3. Complete File-by-File Inventory

### 3.1 Root & CI Configuration
- `pubspec.yaml`: Project metadata (`version: 1.1.0+2033`, Dart SDK `^3.10.3`), dependencies (`http`, `speech_to_text`, `flutter_tts`, `installed_apps`, `url_launcher`, `android_intent_plus`, `flutter_contacts`, `permission_handler`, `shared_preferences`, `path_provider`, `flutter_local_notifications`, `volume_controller`, `screen_brightness`, `shizuku_api`, `share_plus`, `intl`, `flutter_overlay_window`, `flutter_markdown`), and path override for `./local_plugins/flutter_overlay_window`.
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
- `lib/models/agent_tool.dart`: `ToolSafetyLevel` (`safe`, `confirmOverwriteOutsideWorkspace`, `confirmDestructive`, `confirmExternalSend`), `TaskOriginChannel` (`homeChat`, `telegram`, `overlay`, `routineManual`, `routineAutomated`), `TaskOriginContext`, `TaskAttachment`, and `AgentToolDefinition`.
- `lib/models/autonomous_routine.dart`: `RoutineExecutionMode` (`autonomous`, `supervised`), `RoutineTelegramNotifyLevel` (`off`, `hitlOnly`, `basic`, `important`, `detailed`), `ScheduleType` (`interval`, `dailyTime`), `RoutineSchedule` (legacy compatibility + `.toRoutineTrigger()`), `RoutineGuardrails` (`maxStepsPerRun` `1..100`, `maxDurationSeconds` `60..3600` [1–60 min], `pauseOnConsecutiveFailures`), and `AutonomousRoutine` (`triggers`, `activeUserPolicy`, `telegramNotifyLevel`, `effectiveTriggers`, automatic migration from `schedule` in `fromJson`).
- `lib/models/chat_message.dart`: `ChatMessage` (includes optional `personaName`, `attachments` (`List<TaskAttachment>`), and `AgentActionResult`) and `AgentActionResult` (`actionType`, `success`, `details`, `metadata` for media/screenshots/attachments).
- `lib/models/custom_skill.dart`: `SkillActionTypes` (43 canonical action types spanning UI automation, scoped file/media, Camera2/audio/torch/hardware, telemetry/location, and comms/OS + legacy alias normalizer), `SkillParameter`, `RecipeStep` (supports `referencedSkillId`, `parameterMappings`, `requiresConfirmation`, `confirmationMessage`), and `CustomSkill` (includes `draftOfSkillId`, `enhancementRationale`, `previousVersionSnapshot`, `referencedSkillIds`).
- `lib/models/hitl_request.dart`: Shared Human-in-the-Loop contracts — `HumanInputType` (`confirm`, `choice`, `text`), `HumanInputRequest`, `HumanInputResponse` (with `toPromptResult(redactSensitive: ...)`), `HumanNotificationRequest`, and `HitlSuspendWaiter` typedef.
- `lib/models/persona_memory.dart`: `PersonaCoreFact`, `PersonaEntityProfile`, `PersonaEpisode`, `PersonaMemoryState`, and `MemoryCondensationResult`.
- `lib/models/routine_ledger_entry.dart`: `RoutineLedgerEntry` with deterministic FNV-1a `computeHash(sender, snippet)` for 24h reply deduplication.
- `lib/models/routine_trigger.dart`: `isHourInActiveWindow()`, `RoutineActiveUserPolicy` (`postpone5m`, `skip`, `runImmediately`), `TriggerQueuePolicy` (`skipIfQueuedOrRunning`, `allowStack`, `replacePending`), `BuiltinTriggerTypes`, `RoutineTrigger`, `TriggerEvent`, and `TriggerSimulationResult`.
- `lib/models/saved_skill.dart`: `ActionStep` and `SavedSkill` (`isReliable` threshold: `successCount >= 1` and failure rate `< 30%`).
- `lib/models/transfer_bundle.dart`: `ImportConflictAction` (`overwrite`, `clone`, `skip`), `TransferBundle` (`schema: 'privateagent_bundle_v1'`, `skills`, `personas`, `routines`, `personaMemories`), `DependencyResolutionResult`, `ImportItemReview<T>`, `ImportMissingDependency`, `ImportReviewPlan` (`overwriteReplacesMemory`), and `ImportApplyResult`.

### 3.4 Utilities (`lib/utils/`)
- `lib/utils/json_helpers.dart`: `JsonHelpers` (`asString`, `asOptionalText`, `asTextBlock`, `asBool`, `asInt`, `asDouble`, `asStringList`) preventing runtime cast exceptions when LLMs return unexpected scalar/boolean/list types.

### 3.5 Core Services (`lib/services/`)
- `lib/services/action_handler.dart`: Executes single-step UI/system actions and delegates 29 native file, media, camera/hardware, telemetry, and comms/OS tools to `AgentToolRegistry` while queueing `execute_task` onto `TaskQueueService` with `TaskOriginContext` and optional `AgentPersona` override.
- `lib/services/agent_runtime_service.dart`: Process-level singleton owning `AiService`, `ActionHandler`, and `TelegramService`, initializing all services (`CustomSkillService`, `PersonaService`, `PersonaMemoryService`, `RoutineService`, `RoutineLedgerService`, `RoutineSchedulerService`, `TelegramService`) and non-destructive built-in skill/persona upgrade syncs, buffering Telegram messages while UI is detached, draining pending native triggers, and starting `MacroForegroundService`.
- `lib/services/agent_tool_registry.dart`: Unified catalog, dynamic prompt builder, `ToolSafetyLevel` / `HardwareSettingsService` gatekeeper, `latest_capture` resolver, and dispatcher for all 29 native file/media, hardware, telemetry, and comms/OS tools shared across `AiService`, `ActionHandler`, `TaskExecutor`, `SkillActionTypes`, and `LlmComposerService`.
- `lib/services/ai_service.dart`: OpenAI-compatible HTTP client (`/chat/completions`, streaming & stateless `sendTaskMessage`, `sendStructuredJsonRequest` with `parseRetries` and `8192` token escalation, `/models` querying with `nvidiaFreeChatModels` filtering, `<think>` stripping, string-aware JSON extraction/sanitization/truncation repair, and live tool-catalog prompt injection).
- `lib/services/alarm_service.dart`: Native Android alarm and timer intent launcher.
- `lib/services/app_launcher_service.dart`: Installed app lookup (`installed_apps`), fuzzy app name matching, package launching, and URL launching.
- `lib/services/chat_history_service.dart`: Stores `chat_history_sessions.json` and manages atomic `.tmp` → `.json` overlay handoff packets in `overlay_chat_handoff/`.
- `lib/services/communication_service.dart`: `tel:`, `sms:`, and `mailto:` intent handling.
- `lib/services/contacts_service.dart`: Reads and formats device contacts via `flutter_contacts`.
- `lib/services/custom_skill_service.dart`: CRUD for `custom_skills.json`, non-destructive `syncBuiltInTemplates()` / `dismissed_builtin_skill_ids` tracking on upgrades (including 8 built-in device/file/hardware skills), draft isolation (`saveDraft`, `promoteDraft`, `promoteDraftAsNew`, `discardDraft`, `rollbackSkill`), recursive composable sub-skill expansion (`resolveExpandedSteps` with cycle protection), and reference checks (`findReferencesToSkill`).
- `lib/services/device_tools_service.dart`: Dart bridge over `MethodChannel('com.privateagent/device_tools')` for scoped workspace + SAF + MediaStore file operations (`listFiles`, `fileExists`, `readFile`, `writeFile`, `deleteFile`, `queryDeviceMedia`, `copyMediaToCache`, `openFileWithSystem`, `addSafFolder`, `getSafFolders`, `removeSafFolder`), Camera2 capture (`takePhoto`), microphone recording (`recordAudio`, `stopAudioRecording`), flashlight (`toggleFlashlight`), device status/location (`getDeviceStatus`, `getLocation`), clipboard, ringer/DND, quick-settings panels, notifications buffer, SMS, and call logs.
- `lib/services/evaluation_service.dart`: Computes `EvaluationDiffResult` (field/parameter/skill/step diffs), simulates `SkillDryRunComparison` and `PersonaDryRunComparison` (`simulateSkillDryRun`, `simulatePersonaDryRun`) with read-only memory preview.
- `lib/services/hardware_settings_service.dart`: Persists and manages privacy guardrails for automated background routines (`allowBackgroundCamera`, `allowBackgroundMic`, `allowBackgroundLocation`) alongside runtime camera/mic/location/SMS/call-log/notification-policy access checks.
- `lib/services/hitl_settings_service.dart`: Persists and clamps Human-in-the-Loop settings (`hitl_timeout_minutes` `5..300`, default `10`; `hitl_allow_screenshots` default `true`).
- `lib/services/in_app_hitl_service.dart`: Root `NavigatorState` (`navigatorKey`) in-app HITL coordinator managing `InAppPendingPromptInfo`, global dialogs with **Answer Later** deferral, `pendingNotifier` updates, pre-foreground screenshots, and `agent_hitl_channel` notifications.
- `lib/services/llm_composer_service.dart`: Catalog-aware AI generation and enhancement (`generateSkillFromDescription`, `enhanceSkill`, `refineSkillDraft`, `generatePersonaFromDescription`, `enhancePersona`, `refinePersonaDraft`) with duplicate detection, failure trace context, and `8192` token headroom.
- `lib/services/notification_service.dart`: Local task completion/cancellation/error notifications and `showHitlPromptNotification()` (`agent_hitl_channel` with tap `payload` callback) via `flutter_local_notifications` (guarded for headless/test environments).
- `lib/services/persona_memory_service.dart`: Per-persona 3-tier memory persistence (`persona_memories/<personaId>.json` via atomic `.tmp` + rename and mtime checks), zero-LLM screen-aware `buildPromptContext()`, async `recordExecution()`, LLM & deterministic fallback `condenseMemory()`, and `mergeMemory()` / `replaceMemory()`.
- `lib/services/persona_router_service.dart`: Unified Auto-Select & Ecosystem Router (`resolveRequest`) supporting `@PersonaName` / phrase overrides, pinned mode, trivial greeting fast-path, LLM catalog classification (`routine`, `skill_or_task`, `direct_action`, `media_share`, `chat`), and keyword fallback.
- `lib/services/persona_service.dart`: CRUD for `personas.json`, default personas (`general_assistant`, `messaging_specialist`, `device_operator`, `media_agent`), `syncDefaultPersonaSkillLinks()` non-destructive skill assignment sync on upgrades, `isAutoPersonaMode` state (`auto_persona_mode`), `pinPersona()`, draft isolation/promotion/rollback, and memory cleanup on delete/reset.
- `lib/services/recovery_engine.dart`: Diagnoses failed screen actions (`wait` in place on `type_text` failures so chat/input focus stays intact, `press_back` for keyboards, `scroll`, `press_home`).
- `lib/services/routine_ledger_service.dart`: 24-hour FNV-1a deduplication ledger (`routine_ledger.json`, max 500 entries).
- `lib/services/routine_scheduler_service.dart`: Handles native `MethodChannel` callbacks (`onRoutineTriggered`, `onTriggerEvent`, `onRoutineStopped`, `onTelegramMessageReceived`, `onTelegramCallbackReceived`), `buildNativeTriggerIndex()`, `handleTriggerEvent()` (evaluating enabled routines in canonical `#1..#N` priority order with filter matching, active window, per-trigger cooldown, and `TriggerQueuePolicy`), `TaskQueueService` enqueuing (passing `priorityRank` for automated sources and `null` for manual runs) & Suspend/Yield HITL bridging with isolated `_RoutineRunContext` instances, `RoutineActiveUserPolicy` gating, wake/deferred-relock lifecycle, and deterministic teardown (`isBusyBeyondCurrentTask`, `releaseWakeLock`, `stopExecutionMode` synchronous FGS exit, `pressHome()` return for criteria-triggered runs, conditional `lockScreen()`, and Stop pill dismissal).
- `lib/services/routine_service.dart`: CRUD and canonical sequence authority for `autonomous_routines.json` (`#1..#N` / 0-based `getPriorityRank()`), `reorderRoutines()` (atomic persistence, concurrent add/delete ID reconciliation, `routinesChangedNotifier` updates, and live `TaskQueueService.reprioritizePendingRoutines()` sync), pause rank retention, deletion rank compaction, append-to-bottom for new/net-new imported routines vs local-slot preservation on `applyImportedRoutines()` overwrites, and neutral handling of `'postponed'`, `'skipped'`, `'cancelled'`, `'max_steps'`, and `'hitl_timeout'` in `recordRunResult()`.
- `lib/services/screen_automation_service.dart`: Dart bridge over `MethodChannel('com.privateagent/accessibility')` for screen dumps, compressed descriptions, gestures, screenshots, foreground app activation (`bringAppToForeground`), keyguard/wake/keep-awake/`releaseWakeLock`/Stop-pill state, native trigger index sync, SAF/MediaStore file & media access, runtime app version info (`getAppVersionInfo` / `AppVersionInfo`), and runtime permission checks.
- `lib/services/shizuku_service.dart`: Elevated ADB shell command execution via `shizuku_api`.
- `lib/services/skill_memory_service.dart`: JSONL persistence (`skills_memory.jsonl`) and Jaccard similarity fast-replay matching (`> 0.6`).
- `lib/services/skill_router_service.dart`: Routes tasks against scoped `CustomSkill`s (`routeTaskWithSkills`, prioritizing user-created skills over system templates, tracking `llm_duration_ms`, with keyword fallback) and extracts parameter values.
- `lib/services/system_control_service.dart`: Programmatic media volume (`volume_controller`) and screen brightness (`screen_brightness`) adjustments.
- `lib/services/task_executor.dart`: Core multi-step autonomous execution loop for both `executeTask()` (ad-hoc/sandbox/recipe tasks) and `executeAutonomousRoutine()` (scheduled/event routines with `TRIGGER EVENT` + `{{trigger.*}}` injection), executing both UI actions and dynamic `AgentToolRegistry` native device/file tools (even when Accessibility Screen Control is disabled), enforcing `TaskOriginContext` media delivery (`deliver_media` to Telegram or In-App `TaskAttachment` cards), persona-scoped skill loading, dual-stage LLM evaluator, ledger context, unlock skill replay, dynamic `notify_user`/`ask_human` HITL tools with stopwatch suspension and `sensitive: true` secret redaction, prompt trace diagnostics (`injected_sections`, `llm_duration_ms`), keep-awake, cancellable delays/AI races, `final_response` extraction, `_usedDynamicTools` `SkillMemoryService` skip, and `PersonaMemoryService` observation buffering.
- `lib/services/task_history_logger.dart`: Appends structured execution records (`goal`, `status`, `total_tokens`, `steps_taken`, `llm_duration_ms`, `trace`, `timestamp`) to `task_history.jsonl` and computes analytics.
- `lib/services/task_queue_service.dart`: Global serialized priority & FIFO-barrier execution queue (`maxQueueSize = 25`) with `QueuedTaskSourceX.isAutomatedRoutine`, `QueuedTaskInfo.priorityRank`, monotonic `enqueueSeq` tie-breaking, `isBusyBeyondCurrentTask` (excluding the finishing routine's active slot during teardown), interactive-barrier-respecting `_insertQueueEntry()`, `reprioritizePendingRoutines()`, idle startup burst winner swap & `_resumeQueue` priority checks during randomized startup jitter (`500–2500ms`), `waitingTasks` Suspend & Yield pool (`yieldExecutionSlotForWait`, `reacquireExecutionSlotAfterWait`, `awaitWhileYieldingScreen`, `cancelWaitingTask`), `_resumeQueue` priority scheduling ahead of unstarted queued items, zone-reentrant inline execution, multi-owner keep-awake coordination, `cancelCurrent()`, `cancelQueuedTask()`, `cancelQueuedTasksForRoutine()`, `cancelAll()`, `addStopObserver()`, and native Stop overlay synchronization.
- `lib/services/teach_mode_service.dart`: Streams `EventChannel('com.privateagent/accessibility_events')` into editable `RecipeStep` drafts.
- `lib/services/telegram_service.dart`: Full Telegram Bot API client—isolated conversation history, persona confirmation inline keyboards (`pc:` / `pp:` / `px:`) with 2-min timeout, concurrent multi-checkpoint `_PendingCheckpoint` registry (`hitl_choice:`, `hitl_cancel:`, `confirm_approve:`, `confirm_reject:`, `reply_to_message.message_id` quote-reply resolution), screenshot gating (`allowHitlScreenshots`), `HITL Only` filtering, natural-language & slash stop handling, 4096-char chunking, multipart `sendPhoto`/`sendVideo`/`sendAudioFile`/`sendDocument` (50 MB cap) + `notifyRoutineMedia()` & `deliveredLive` deduplication, slash command suite (`/help`, `/personas`, `/persona`, `/skills`, `/routines`, `/macros`, `/run`, `/macro`, `/queue`, `/stop`, `/stop all`, `/screenshot`, `/history`, `/status`), and `notifyRoutineActivity()`.
- `lib/services/transfer_bundle_service.dart`: Dependency resolution (`resolveExportDependencies`), `buildBundleAsync()` (preserving canonical `RoutineService.getAllRoutines()` sequence order), `analyzeBundleJson()` conflict & diff analysis (including `telegramNotifyLevel`), and `applyImportPlan()` handling `Skip` / `Clone` (with memory ID remapping) / `Overwrite` (`Replace` or `Merge` memory), preserving local routine ranks on overwrite and appending net-new routines at `#N+1` before `RoutineSchedulerService.syncAllSchedules()`.
- `lib/services/trigger_registry.dart`: Declarative `TriggerDescriptor` registry for `time_interval`, `time_daily`, `new_notification`, `boot_completed`, `incoming_call`, and `new_sms`, including form field schemas, payload documentation, permission mapping, `matchesTextFilter()`, `renderTemplate()` (`{{trigger.*}}`), `buildPromptContextBlock()`, and `simulateEvaluation()`.
- `lib/services/voice_service.dart`: `speech_to_text` and `flutter_tts` wrapper.

### 3.6 UI Screens & Widgets (`lib/screens/` & `lib/widgets/`)
- `lib/screens/home_screen.dart`: Main Chat/Agent workspace with mode switcher, `Auto` + Persona selector chips, Active Routines banner, drawer with past chat sessions and About & Updates shortcut, voice input, real-time Stop control, in-app `InAppHitlService` prompt + live awaiting-reply banner (**Respond** / Queue shortcut), and per-message persona badges.
- `lib/screens/onboarding_screen.dart`: 3-step setup wizard (*Welcome → Permissions → AI Setup*), including "Restricted setting" Accessibility guidance, optional routine trigger permissions, and provider quick-setup cards (`DeepSeek`, `Groq`, `NVIDIA`, `Ollama`, `Local Server`, `Custom`).
- `lib/screens/settings_screen.dart`: Comprehensive settings for Theme, AI Engine Configuration (`Local Server`, `Ollama Cloud`, `DeepSeek`, `Groq`, `NVIDIA`, `Custom` + `/models` Fetch), Tuning & Boundaries, Behavior & Extensions, **Device Access, Scoped Folders (SAF) & Background Hardware** (SAF folder grants, background Camera/Microphone/Location privacy toggles, Notification/SMS/Call-Log/DND permissions), Telegram Remote Access (`Auto-Proceed After Persona Timeout`, **HITL Response Timeout (`ask_human`)** `5–300m`, **Allow HITL Screenshots**, `Attach Screenshot After Telegram Tasks`), 24/7 Background Service & Power (Battery Optimization, Alarms & Reminders, Full Screen Intent), Screen Control, App Permissions, Shizuku, Personas & Custom Skills + Transfer Hub shortcuts, and About & Updates summary card.
- `lib/screens/about_screen.dart`: Dedicated About, Releases, Documentation, and Credits screen displaying live Android version/build/channel metadata, direct GitHub Releases & Issues links, essential repository markdown guides, open-source licenses, and maintainer/upstream contributor GitHub attributions (`AboutProjectLinks`).
- `lib/screens/skills_personas_screen.dart`: 3-tab hub (*Agent Personas*, *Skills Library*, *Routines*) built with `compact_hub_ui.dart` responsive cards, category/status filters, global `#1..#N` sequence rank badges on routine cards (preserved under Search and `Enabled` / `Paused` filters), **Reorder** button & single-column `_RoutineReorderSheet` (`ReorderableListView`) drag-and-drop sequence modal, AI draft indicators, 1-step rollback, memory & `TG:` notify-level badges, quick links to `PersonaMemoryScreen`, `AiComposerSheet`, `EvaluationWorkbenchScreen`, and `TransferHubScreen`.
- `lib/screens/persona_editor_screen.dart`: 2-tab (*Visual Studio* / *JSON Editor*) persona editor including temperature override, scoped skills, and **Memory & Guardrails** configuration (`enabled`, `maxPromptChars`, caps, `condenseThreshold`).
- `lib/screens/persona_memory_screen.dart`: 3-tab Memory Inspector (*Core Facts*, *Contacts / Entities*, *Episodic Log*) with search, manual CRUD/pinning, usage meters, **Condense Now**, and **Clear Memory**.
- `lib/screens/skill_editor_screen.dart`: 2-tab (*Visual Composer* / *JSON Editor*) skill studio supporting all 43 `SkillActionTypes` (UI automation, scoped file/media, Camera2/hardware/telemetry, and comms/OS tools), parameter chips, composable `use_skill` parameter mappings, and confirmation checkpoint configuration.
- `lib/screens/routine_editor_screen.dart`: 2-tab (*Visual Form* / *JSON Code*) routine studio with read-only `Seq #N` header rank chip when editing an existing routine, Quick Starter Templates, dynamic multi-trigger builder, installed-app multi-picker, inline lazy permission chips, 5-level Telegram notification selector, extended `1–100` step / `1–60` min guardrails, `activeUserPolicy` selector, and **Test Trigger** Dry-Run Simulator.
- `lib/screens/evaluation_workbench_screen.dart`: 3-tab (*Diff & Audit*, *Dry-Run*, *Live Test*) candidate evaluation sandbox (including sandboxed HITL input support) with Promote / Save as New / Discard actions.
- `lib/screens/transfer_hub_screen.dart`: 2-tab (*Export Bundle*, *Import Bundle*) unified bundle studio with dependency auto-inclusion, `Include Persona Memory` toggle, SAF/MediaStore file import/export, share sheet, diff inspection, and bulk/per-item conflict resolution.
- `lib/screens/task_history_screen.dart`: 2-tab (*History*, *Queue*) observability screen displaying success analytics, expandable step-by-step reasoning/evaluator/prompt-trace timeline cards (`ask_human`/`notify_user` icons, per-step/total LLM latencies), 1-tap trace copy, live active/waiting (`Respond` / `Cancel` + expiry countdown)/queued task cards (with `Seq #N` priority badges on queued automated routines), and per-task / **Clear All** cancellation.
- `lib/widgets/ai_composer_sheet.dart`: Bottom sheet for natural-language skill/persona creation, enhancement (with failure trace context), duplicate warnings, and multi-turn draft refinement.
- `lib/widgets/compact_hub_ui.dart`: Responsive Hub design tokens and layout primitives (`HubPalette`, `HubLayout`, `CompactCard`, `CompactSectionCard`, `MicroMetaPill`, `CompactActionFooter`, `CompactStepperField`, `ResponsiveTwoColumnEditor`, `AppBarActionPill`).
- `lib/widgets/message_bubble.dart`: Markdown chat bubble widget displaying optional `personaName` chip, `AgentActionResult` status/details, and inline `_AttachmentCard` widgets (image preview, video/audio/document metadata, Open & explicit Share actions).

### 3.7 Android Native Implementation (`android/`)
- `android/app/src/main/kotlin/com/orailnoor/privateagent/AgentAccessibilityService.kt`: Extends `AccessibilityService`. Handles `dumpScreen()` (filtering `ownPackageName` and invisible/zero-size nodes), `clickByText()`, `clickAtCoordinates()`, `typeText()` (focus-window prioritization, explicit visible hint match → focused input node → visible fallback), `pressEnter()`, `scroll()`, `swipe()`, `takeScreenshot()` (API 30+), lockscreen-aware `isUserActivelyInteracting()`, `keepAwakeOwners` invisible `1×1` `TYPE_ACCESSIBILITY_OVERLAY` window (clearing `"routine_scheduler"` too when hiding), and the draggable edge-docked native **`⏹ Stop`** pill (`updateStopOverlay()`).
- `android/app/src/main/kotlin/com/orailnoor/privateagent/AgentEngineManager.kt`: Singleton managing the shared cached `FlutterEngine` (`ENGINE_ID = "private_agent_engine"`), initializing Dart entrypoints headlessly and launching Activities across Android 12–16 Background Activity Launch (BAL) boundaries (`launchActivitySafely()` & `launchActivityFromBackground()`).
- `android/app/src/main/kotlin/com/orailnoor/privateagent/AgentNotificationListenerService.kt`: `NotificationListenerService` maintaining a 50-item ring buffer + active status-bar cache for `read_notifications`, filtering by `TriggerIndexPrefs`, ignoring own package, ongoing/foreground, and group-summary notifications (unless opted in), deduplicating 2s bursts, and dispatching `new_notification` events.
- `android/app/src/main/kotlin/com/orailnoor/privateagent/BootReceiver.kt`: Listens for `BOOT_COMPLETED`, `QUICKBOOT_POWERON`, and `MY_PACKAGE_REPLACED` to restore `MacroForegroundService` and `AgentEngineManager`; dispatches `boot_completed` trigger alarms **only** on real device boots (`isDeviceBoot`).
- `android/app/src/main/kotlin/com/orailnoor/privateagent/CallTriggerReceiver.kt`: Listens for `PHONE_STATE`, coalesces Android 9+ paired `RINGING` broadcasts (`300ms` settle window), differentiates `ringing` vs `missed_call` (`RINGING` → `IDLE` without `OFFHOOK`), resolves contact names when `READ_CONTACTS` is granted, and degrades cleanly when `READ_CALL_LOG` is denied.
- `android/app/src/main/kotlin/com/orailnoor/privateagent/MacroAlarmScheduler.kt`: Schedules `TRIGGER_ROUTINE` and `TRIGGER_EVENT` alarms via `AlarmManager.setExactAndAllowWhileIdle()` (with graceful fallback to `setAndAllowWhileIdle()` and `0–3000ms` bounded alarm jitter).
- `android/app/src/main/kotlin/com/orailnoor/privateagent/MacroForegroundService.kt`: `START_STICKY` foreground service (`specialUse|dataSync`) running the 24/7 native Kotlin Telegram poller (`allowed_updates: ["message", "callback_query"]` + `reply_to_message.message_id` capture so quote-replied `"cancel"` reaches Dart checkpoints instead of triggering global stop), holding `PARTIAL_WAKE_LOCK` + `WIFI_MODE_FULL_HIGH_PERF` + execution `SCREEN_BRIGHT_WAKE_LOCK`, providing synchronous `endExecutionModeSync()` teardown alongside `stopExecutionMode`, handling native emergency stop intents, and managing dual notification channels (`CHANNEL_ID` low-importance listener & `EXECUTION_CHANNEL_ID` high-priority `fullScreenIntent` wakeup).
- `android/app/src/main/kotlin/com/orailnoor/privateagent/MacroWakeReceiver.kt`: Handles `TRIGGER_ROUTINE`, `TRIGGER_EVENT`, `STOP_ROUTINE`, and `STOP_BACKGROUND_SERVICE` broadcasts, enforcing `TriggerIndexPrefs` active-user policies (`postpone5m` preserving payload, `skip`, `runImmediately`), acquiring `WakeLock`, and booting `AgentEngineManager`.
- `android/app/src/main/kotlin/com/orailnoor/privateagent/MainActivity.kt`: Hosts `AgentEngineManager`'s cached engine (`shouldDestroyEngineWithHost() = false`), registers `MethodChannel("com.privateagent/accessibility")`, `MethodChannel("com.privateagent/device_tools")`, and `EventChannel("com.privateagent/accessibility_events")`, handles lockscreen flags (`setShowWhenLocked`, `setTurnScreenOn`, `dismissKeyguardWithCallback`) and intent extra cleanup (`handleIntent()`), invokes `MacroForegroundService.endExecutionModeSync()`, persists ACK queues (`pending_routines`, `pending_routine_queue`, `pending_trigger_events`, `pending_telegram_queue` with `replyToMessageId`, `pending_telegram_callbacks`, `pending_stop`), and exposes SAF JSON picker + MediaStore helpers.
- `android/app/src/main/kotlin/com/orailnoor/privateagent/NativeCameraHelper.kt`: Background Camera2 still capture helper supporting `lens` (`back`/`front`), `flash` (`auto`/`on`/`off`), AE/AF settle, JPEG EXIF orientation, and `MediaStore` / app pictures saving.
- `android/app/src/main/kotlin/com/orailnoor/privateagent/NativeCommsQueryHelper.kt`: Scoped queries for `read_sms` (`Telephony.Sms`) and `read_call_log` (`CallLog.Calls`) enriched with `ContactsContract.PhoneLookup` names and permission-denied hints.
- `android/app/src/main/kotlin/com/orailnoor/privateagent/NativeFileStorageHelper.kt`: Play-Store-safe file and media manager strictly scoped to `filesDir/agent_workspace/`, `MediaStore` (`Images`, `Video`, `Audio`, `Downloads`), and user-granted SAF document trees (`saf://<alias>/...`), plus `FileProvider` `openFileWithSystem()`.
- `android/app/src/main/kotlin/com/orailnoor/privateagent/NativeHardwareHelper.kt`: Native hardware & telemetry helper implementing `MediaRecorder` audio capture (`record_audio`), `CameraManager.setTorchMode` (`toggle_flashlight`), battery/storage/RAM/volume/ringer/DND/network telemetry (`get_device_status`), `LocationManager` + `Geocoder` lookup (`get_location`), clipboard access, ringer/DND control, and Wi-Fi/Bluetooth panel intents.
- `android/app/src/main/kotlin/com/orailnoor/privateagent/SmsTriggerReceiver.kt`: Listens for `SMS_RECEIVED`, concatenates multi-part PDUs per sender, resolves contact names, and dispatches `new_sms` events.
- `android/app/src/main/kotlin/com/orailnoor/privateagent/Test.kt`: Minimal Accessibility `ACTION_IME_ENTER` compile check utility.
- `android/app/src/main/kotlin/com/orailnoor/privateagent/TriggerIndexPrefs.kt`: Persists the active routine trigger subscription index (`enabled_event_types`, `notification_packages`, `boot_triggers`, `routine_active_user_policies`) in `PrivateAgentPrefs` for zero-wakeup pre-filtering.
- `android/app/src/main/AndroidManifest.xml`, `android/app/src/main/res/xml/accessibility_service_config.xml`, `android/app/src/main/res/xml/file_paths.xml`, `android/app/build.gradle.kts`, and `android/app/src/beta/res/mipmap-*/`.

### 3.8 Local Plugins (`local_plugins/`)
- `local_plugins/flutter_overlay_window/`: Vendored overlay window plugin with `OverlayMain` platform channel bridging.
- `local_plugins/agent_native/`: Unused standalone plugin scaffold.

### 3.9 Automated Test Suite (`test/`)
14 test files totaling 169 unit and widget tests:
- `test/about_screen_test.dart`: `AboutScreen` summary card, live `getAppVersionInfo` display, repository docs/releases links, and credits attribution.
- `test/ai_service_test.dart`: String-aware `extractJsonObject()`, syntax/truncation/unquoted-string JSON repair, structured JSON retry, and `filterNvidiaFreeModels()`.
- `test/autonomous_routines_test.dart`: `AutonomousRoutine` / `RoutineSchedule` serialization, 5-level `RoutineTelegramNotifyLevel`, extended guardrails (`1–100` steps / `1–60m`), neutral `hitl_timeout`, global `reorderRoutines()` persistence/reload, paused rank retention, deletion compaction, concurrent add/delete reconciliation, `applyImportedRoutines()` overwrite/append placement, `RoutineLedgerEntry` FNV-1a hashing, and `TaskHistoryLogger` trace formatting.
- `test/compact_hub_ui_test.dart`: `CompactCard`, `CompactStepperField`, pill widgets, responsive hub UI layout behavior, global routine `#rank` badges under filtering, `_RoutineReorderSheet` drag-and-drop saving & live updates, and `RoutineEditorScreen` `Seq #N` rank chip.
- `test/custom_skills_and_personas_test.dart`: `CustomSkill`, `RecipeStep`, expanded `SkillActionTypes` device/file/delivery aliases & labels, and `AgentPersona` scoping.
- `test/device_tools_and_channel_delivery_test.dart`: `AgentToolRegistry` prompt generation & tool dispatch across all 29 native device/file/hardware/comms tools, HITL confirmation gates (`delete_file` & external overwrites), `HardwareSettingsService` background toggles, Telegram vs In-App vs WhatsApp origin-channel `TaskExecutor` delivery, Accessibility-disabled execution fallback, `SkillMemoryService` skip on dynamic tools, and non-destructive built-in skill/persona upgrade sync.
- `test/llm_composer_and_transfer_test.dart`: Draft isolation, in-place promotion, 1-step rollback, composable `use_skill` expansion & cycle detection, `LlmComposerService` JSON coercion, `EvaluationService` diffs/dry-runs, and `TransferBundleService` v1 export/import.
- `test/navigation_back_test.dart`: Android back-button integration across `HomeScreen`, Settings, Hub, and Editor routes.
- `test/persona_memory_test.dart`: 3-tier memory serialization, atomic cross-isolate persistence, budgeted query + screen-dump retrieval, reflection parsing, LLM + offline condensation guardrails, pinned-fact protection, lifecycle cleanup, and `TransferBundle` memory replication.
- `test/routine_skills_and_prompt_trace_test.dart`: Scoped routine skills, per-step/total `llm_duration_ms`, prompt trace diagnostics (`injected_sections`, `'hitl'`), dynamic HITL tool gating, `notify_user` / `ask_human` execution & `sensitive: true` secret redaction, recipe step preservation on HITL, `SkillMemoryService` skip on `ask_human`, and `type_text` wait-in-place recovery.
- `test/routine_triggers_test.dart`: Legacy schedule migration, `TriggerRegistry` schemas/matchers/extensibility/`{{trigger.*}}` templating, `RoutineSchedulerService` cooldowns/queue policies/active-user gating, multi-match `handleTriggerEvent` and out-of-order `drainPendingRoutines()` priority execution, `TransferBundle` export/import routine ordering, `TaskExecutor` trigger prompt injection, `HITL Only` selector, `RoutineEditorScreen` widget tests, and criteria-triggered routine closure (`isBusyBeyondCurrentTask`, Stop pill hide, Home return, conditional re-lock, queued burst defer, `skip` safety).
- `test/settings_screen_test.dart`: Settings scroll stability, accessibility status caching, `HitlSettingsService` timeout (`5–300m`) & screenshot toggle persistence, and Device Access & Storage (SAF) + background hardware toggle tests.
- `test/task_queue_and_stop_test.dart`: `TaskQueueService` priority ordering & interactive FIFO barriers (`homeChat` / `telegram` / `routineManual`), `allowStack` FIFO tie-breaking, idle startup burst priority arrival, live `reorderRoutines()` segment reprioritization, Suspend & Yield (`waitingTasks` / `_resumeQueue` precedence), isolated per-run HITL execution contexts, stacking & startup jitter, `RoutineSchedulerService` queue integration, Telegram natural-language stop / `/stop all` / `/queue`, `TaskExecutor` cancellable delays & Stop overlay state sync, `TaskHistoryScreen` Queue/Waiting & `Seq #N` badge widget tests, and `AgentRuntimeService` headless initialization.
- `test/telegram_ecosystem_test.dart`: `PersonaService` Auto/Pin lookup, `PersonaRouterService` determination, Telegram 4096-char chunking, multipart upload checks (including `sendAudioFile`, `notifyRoutineMedia`, and live `ActionHandler` attachment deduplication), concurrent `_PendingCheckpoint` HITL resolution (`confirm` / `choice` / `text` + `reply_to_message_id` swipe-replies), screenshot gating, `HITL Only` filter, inline keyboard confirmation & timeouts, slash commands, `ActionHandler` media actions, and `TaskExecutor` scoped skills + `final_response`.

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
   - In `finally` (checking `TaskQueueService().isBusyBeyondCurrentTask(currentTaskId)` instead of `hasQueuedTasks` / raw `isBusy`, which would still see the finishing task's own slot), if `executionStarted` ran, the scheduler hides the floating Stop pill (`updateStopOverlayState(visible: false)`), releases keep-awake + CPU wake locks, calls `MacroForegroundService.endExecutionModeSync()` to restore low-power listener mode without async race conditions, returns to the Android Home screen (`pressHome()`), and calls `lockScreen()` when `wasLockedInitially` (or `_deferredWasLockedInitially` from a `skip` defer) was `true`—allowing normal OS display timeout to turn off the screen.

### 4.3 LLM Action Grammar, Unified Tools, String-Aware JSON Repair & NVIDIA NIM
`TaskExecutor._buildTaskSystemPrompt()` starts from `_taskSystemPrompt` (or a tool-only variant when Accessibility Screen Control is disabled):
```json
{
  "action": "click_text | click_at | type_text | press_enter | scroll | swipe | press_back | press_home | open_app | lock_screen | wait | done | <tool_name>",
  "tool": "optional explicit tool name",
  "params": {},
  "tool_args": {},
  "reasoning": "1-sentence justification",
  "is_complete": false,
  "final_response": "optional complete extracted answer or file/media summary when complete"
}
```
Alongside UI actions, `AgentToolRegistry.buildPromptCatalogSection()` injects the live catalog of 29 native file/media, Camera2/audio/torch, telemetry/location, clipboard/control, and comms/OS tools plus the originating `TaskOriginContext` channel rule (preferring `deliver_media` over Share Sheet/WhatsApp unless explicitly requested). When an active HITL channel is available and permitted (`isHitlEnabled`), `_buildTaskSystemPrompt()` also dynamically injects `notify_user` and `ask_human` tool contracts so the LLM never invokes unavailable communication tools when Telegram is unconfigured or the routine sets `RoutineTelegramNotifyLevel.off`.

`AiService.extractJsonObject()` handles messy LLM output (including evaluator verdicts) by:
1. Stripping `<think>...</think>` reasoning blocks.
2. Scanning fenced (` ```json `) blocks, unclosed fences, and top-level `{...}` objects using string-aware brace tracking (`_sliceBalancedJsonObject`).
3. Sanitizing JS `//` / `/* */` comments, trailing commas, unescaped newlines/control characters, invalid escape sequences, and unescaped inner quotes or malformed key/value delimiters (`_sanitizeJsonSyntax`).
4. Repairing truncated tails and mismatched container closers (`}` closing unclosed `[` arrays in LIFO order via `_repairTruncatedOrMismatchedJson`).
5. Escalating `minMaxTokens` up to `8192` on `length` truncation retries inside `sendStructuredJsonRequest()`.
6. Automatically raising `_effectiveMaxTokens` to `4096` for NVIDIA NIM's reasoning default (`z-ai/glm-5.2`) and intersecting `/models` against `AiService.nvidiaFreeChatModels`.

### 4.4 Skill Memory & Self-Healing Recovery
- **`SkillMemoryService` (`skills_memory.jsonl`):** Records successful `ActionStep` sequences. Incoming prompts remove stop words and compute Jaccard similarity $J(A, B) = |A \cap B| / |A \cup B|$. Matches $> 0.6$ with `isReliable == true` (`successCount >= 1` and failure rate $< 30\%$) replay directly without LLM tokens. Skipping auto-save whenever `ask_human` ran or whenever dynamic native tools (`_usedDynamicTools`) ran prevents ephemeral human answers or dynamic file/sensor/media workflows from being memorized as rigid coordinate replays.
- **`RecoveryEngine`:** Intervenes when repeated actions fail—issuing `wait` on loading screens, `wait` in place after `type_text` failures (so focus stays on the open conversation instead of dismissing it with `press_back`), `press_back` if a soft keyboard (`gboard`/`keyboard`) covers targets, `scroll` on scrollable views, or `press_home` when app launch fails.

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

### 4.8 Autonomous Routines, Global Priority & Scalable Multi-Trigger System
- **Canonical Global Sequence Priority (`RoutineService` + `RoutineSchedulerService`):**
  - The canonical list order stored in `autonomous_routines.json` defines global rank `#1` (`getPriorityRank(id) == 0`, highest priority) through `#N` (`N - 1`).
  - `RoutineService.reorderRoutines(orderedIds)` persists reordered IDs atomically, appends any concurrently created routines missing from `orderedIds`, ignores deleted IDs, emits `routinesChangedNotifier`, and triggers `TaskQueueService.reprioritizePendingRoutines()`.
  - Pausing (`toggleRoutine`), searching, or filtering (`All` / `Enabled` / `Paused`) never alters a routine's global slot; deleting compacts remaining ranks; newly created/cloned routines append at `#N+1`.
  - When multiple routines match a single event in `RoutineSchedulerService.handleTriggerEvent()`, or when buffered native alarms/triggers drain at startup via `drainPendingRoutines()`, routines are evaluated and dispatched strictly in canonical `#1..#N` order.
- **Native Pre-Filtering (`TriggerIndexPrefs`):** Dart syncs `buildNativeTriggerIndex()` to `PrivateAgentPrefs` whenever routines change. Native receivers (`AgentNotificationListenerService`, `SmsTriggerReceiver`, `CallTriggerReceiver`, `BootReceiver`) discard unrelated events in Kotlin without waking `FlutterEngine`.
- **Templating, Scoped Skills & Prompt Context:** `TriggerRegistry.renderTemplate()` replaces `{{trigger.<key>}}` placeholders (including smart cross-schema fallbacks like `text` ↔ `big_text`/`body` and `sender` ↔ `contact_name`/`phone_number`/`title`), `buildPromptContextBlock()` injects a bounded `TRIGGER EVENT` digest into `TaskExecutor`, and `RoutineSchedulerService` wires the routine's persona-scoped `CustomSkill` recipes directly into autonomous execution.
- **Per-Routine Telegram Notification Levels (`RoutineTelegramNotifyLevel`):** Supports `off`, `hitlOnly` (suppresses routine start/step telemetry while permitting `ask_human`, `notify_user`, and supervised checkpoints), `basic`, `important`, and `detailed` (including per-step LLM latency).
- **Per-Run Isolated Contexts (`_RoutineRunContext`):** `RoutineSchedulerService` tracks active and suspended runs in a map keyed by `runId` instead of global singletons, allowing suspended HITL routines to pause and resume concurrently (even on the same routine) without overwriting active cancel handles or wake-lock owners.
- **Cooldowns, Queue & Active-User Gating:**
  - `RoutineTrigger.cooldownSeconds` deduplicates rapid events per `(routineId, triggerId)`.
  - `TriggerQueuePolicy` handles collisions (`skipIfQueuedOrRunning`, `allowStack`, `replacePending` via `TaskQueueService.cancelQueuedTasksForRoutine()`).
  - `RoutineActiveUserPolicy` (`postpone5m`, `skip`, `runImmediately`) checks unlocked interactive state (`isUserActivelyInteracting`) in `MacroWakeReceiver` and `RoutineSchedulerService`. Postponed alarms preserve `triggerType` and `triggerPayloadJson`, and `'postponed'` / `'skipped'` / `'cancelled'` / `'max_steps'` / `'hitl_timeout'` statuses never increment `consecutiveFailures`.
- **Anti-Looping Ledger:** `RoutineLedgerService` stores FNV-1a hashes of `(sender, snippet)` for 24 hours in `routine_ledger.json` (max 500 entries) and refreshes prior to step evaluation when a run resumes from a long HITL pause.
- **Routine Closure & Display Timeout:** `_executeQueuedRoutine` checks `TaskQueueService().isBusyBeyondCurrentTask` in its `finally` block so the last completed routine synchronously clears all keep-awake owners (`routine_executor`, `routine_scheduler`, `fgs_execution`), invokes `MacroForegroundService.endExecutionModeSync()`, hides the floating Stop overlay (`updateStopOverlay(visible: false)`), returns to the Home screen for criteria-triggered / Telegram runs (re-locking when initially locked, or preserving normal Android display timeout when unlocked).

### 4.9 Unified Priority & Barrier-Safe FIFO Queue & Suspend/Yield (`TaskQueueService`)
- All UI automation enters `TaskQueueService.enqueue()` tagged with `QueuedTaskSource` (`routineScheduled`, `routineManual`, `telegram`, `homeChat`, `overlay`, `externalTrigger`), capped at `maxQueueSize = 25`.
- **Interactive Barriers vs. Automated Priority:**
  - `QueuedTaskSourceX.isAutomatedRoutine` is `true` only for `routineScheduled` and `externalTrigger`. Interactive sources (`homeChat`, `telegram`, `routineManual`, `overlay`) set `priorityRank = null`, append strictly FIFO at the tail of `_queue`, and act as **queue barriers**.
  - Automated routines receive `priorityRank = RoutineService().getPriorityRank(routineId)` in `_enqueueRoutineNow()` and insert via `_insertQueueEntry()` into the contiguous automated segment behind the last earlier interactive barrier, ordered by `(priorityRank ascending, enqueueSeq ascending)`—preserving FIFO arrival order among equal ranks (such as `TriggerQueuePolicy.allowStack`).
  - Running tasks are never preempted mid-execution; however, while `_processQueue()` awaits cancellable startup jitter (`500–2500ms` via `defaultRandomStartupDelay()`), any higher-priority automated routine arriving in the same burst (or any `_resumeQueue` HITL resume) cleanly swaps ahead of the unstarted entry before execution launches.
  - Calling `TaskQueueService.reprioritizePendingRoutines(rankByRoutineId)` after reordering, saving, deleting, or importing routines updates `priorityRank` across `_queue`, `_waitingTasks`, and `_resumeQueue` and re-sorts each automated segment between interactive barriers live.
- Zone-reentrant inline execution (`_activeTaskZoneKey`) runs nested helpers inline to prevent self-deadlock.
- **Suspend & Yield (`waitingTasks` & `_resumeQueue`):** During blocking `ask_human` calls, `awaitWhileYieldingScreen()` calls `yieldExecutionSlotForWait()` → stores a `waitingTasks` entry (checkpoint ID, origin, question preview, expiry timestamp) → clears the Stop overlay & active wake-locks so queued or newly triggered tasks execute immediately → then calls `reacquireExecutionSlotAfterWait()` into `_resumeQueue` (prioritized before unstarted `_queue` entries, including higher-ranked automated items) once the user responds.
- `cancelCurrent()` aborts startup jitter, calls `active.onCancel`, notifies stop observers (`addStopObserver`), and advances to the next queued item. `cancelWaitingTask(id)` cancels a specific suspended task without disturbing the foreground run, and `cancelAll()` clears `_queue`, `_resumeQueue`, and `_waitingTasks`.

### 4.10 Telegram Ecosystem Integration
- **Native Poller (`MacroForegroundService`):** Long-polls `getUpdates` (`timeout: 20`, `allowed_updates: ["message", "callback_query"]`), persists `last_dispatched_update_id`, captures `reply_to_message.message_id`, answers callbacks immediately, and dispatches emergency stop commands directly when Dart isn't attached yet (forwarding quote-replied `"cancel"` messages to Dart so users can cancel individual open HITL prompts).
- **Interactive Confirmations & Concurrent HITL Checkpoints:** `_promptPersonaConfirmation()` displays inline persona pickers (`pc:`, `pp:`, `px:`) with a 2-minute timer (safe cancel by default, or auto-proceed if `telegram_auto_proceed_persona_timeout` is enabled). `requestConfirmation()` and `requestHumanInput()` register concurrent `_PendingCheckpoint` entries keyed by unique `reqId` and sent Telegram `message_id` (`confirm_approve:`, `confirm_reject:`, `hitl_choice:<id>:<idx>`, `hitl_cancel:<id>`), supporting swipe/quote-reply resolution via `replyToMessageId`, free-text/edit replies, and configurable `HitlSettingsService` timeouts (`5–300m`, default `10m`) + screenshot gating.
- **Rich Output & Media:** `chunkMessage()` splits replies over 4096 chars cleanly on paragraph/line/space boundaries and retries without `parse_mode` on Markdown errors. `take_screenshot` uploads Base64 JPEG screenshots (`sendPhotoBytes`), while `send_media` / `deliver_media` and `TaskAttachment` uploads route via `sendPhoto` / `sendVideo` / `sendAudio` (`sendAudioFile`) / `sendDocument` up to Telegram's 50 MB limit without duplicating live mid-task uploads (`deliveredLive: true`). Autonomous routines can emit media via `TelegramService.notifyRoutineMedia()` when `telegramNotifyLevel` permits.

### 4.11 Unified Transfer Hub (`privateagent_bundle_v1`)
`TransferBundleService` resolves transitive dependencies (`Routine` → `Persona` + `unlockSkillId` → `assignedSkillIds` → recursive `referencedSkillIds`), preserves canonical `RoutineService.getAllRoutines()` sequence order in exported `routines`, omits transient draft/rollback snapshots, optionally embeds `persona_memories`, and analyzes conflicts during import with `Skip`, `Clone` (remapping cloned persona IDs onto bundled memories), and `Overwrite` (`overwriteReplacesMemory` Replace vs Merge). During `applyImportedRoutines()`, overwritten routines keep their existing local priority slot while net-new or cloned routines append at `#N+1` in exported bundle order.

### 4.12 Dual-Channel Flavors & Release Signing
- `android/app/build.gradle.kts` defines `stable` (`com.orailnoor.privateagent`) and `beta` (`com.orailnoor.privateagent.beta` via `applicationIdSuffix = ".beta"`), setting `appLabel`, `accessibilityLabel`, and `${applicationId}.shizuku` manifest placeholders dynamically.
- Release signing resolves CI environment variables (`KEYSTORE_PATH`, `KEYSTORE_PASSWORD`, `KEY_ALIAS`, `KEY_PASSWORD`), then `android/key.properties`, then local debug fallback (strictly forbidden when `CI == "true"`).

### 4.13 Agentic Human-in-the-Loop (HITL) & Origin-Aware Channel Routing
- **HITL Actions (`notify_user` & `ask_human`):**
  - `notify_user` delivers non-blocking alerts (local `agent_hitl_channel` notification / chat bubble or Telegram message, with optional screenshot) and immediately resumes execution.
  - `ask_human` supports `confirm`, `choice` (up to 6 options plus free-text override), and `text` prompts, optional `include_screenshot: true` (respecting `HitlSettingsService.allowScreenshots`), and `sensitive: true`.
- **Origin-Aware Separation:**
  - Tasks started locally (`homeChat` or UI `routineManual`) route exclusively to `InAppHitlService`. Before bringing PrivateAgent foreground via `bringAppToForeground` (`AgentEngineManager.launchActivityFromBackground`), `HomeScreen` captures any requested screenshot and records the foreground package (`getCurrentPackage`), unlocks `HomeScreen` input if deferred via **Answer Later**, and relaunches the previous app (`launchPackage`) before taking the next screen dump upon resume.
  - Background automated routines and Telegram-initiated runs route exclusively to `TelegramService`, honouring per-routine `RoutineTelegramNotifyLevel`.
- **Resilience & Secret Redaction:**
  - `TaskExecutor` pauses `runStopwatch` during `ask_human` waits and injects `HUMAN REPLY: ... [Resumed after waiting <duration>]` or safe wrap-up guidance on timeout (`'hitl_timeout'`), keeping `'hitl_timeout'` neutral toward `pauseOnConsecutiveFailures`.
  - `_shouldAdvanceRecipeStep` does not prematurely advance a `CustomSkill` recipe step across HITL turns, and `unchangedScreenCount` does not falsely escalate recovery during prompt turns.
  - When `sensitive: true` is set, raw values (e.g., OTPs or passwords) are passed once to the immediate LLM decision and scrubbed (`_redactSensitiveText`) from `TaskHistoryLogger`, `PersonaMemoryService`, UI trace dialogs, and model history.

### 4.14 Native Device Tools, Scoped Storage + SAF & Origin-Channel Media Delivery (Issue #34)
- **Unified Tool Layer (`AgentToolRegistry`, `DeviceToolsService`, `lib/models/agent_tool.dart`):**
  - Exposes structured tools consistently across `AiService`, `ActionHandler`, `TaskExecutor` (`executeTask` and `executeAutonomousRoutine`, even when Accessibility Screen Control is disabled), `SkillActionTypes`, and `LlmComposerService`.
  - **Files & Media:** `list_files`, `read_file`, `write_file`, `delete_file`, `query_media`, `deliver_media` (`path: "latest_capture"` shortcut).
  - **Camera, Audio & Torch:** `take_photo` (primary Camera2 via `NativeCameraHelper` + AE/AF settle, with stock Camera + `MediaStore` fallback), `record_audio` (`NativeHardwareHelper`), `toggle_flashlight`, `take_screenshot`.
  - **Telemetry, Location, Clipboard & Controls:** `get_device_status`, `get_location` (`LocationManager` + `Geocoder`), `clipboard_read`, `clipboard_write`, `set_volume`, `set_brightness`, `set_alarm`, `set_timer`, `toggle_wifi`, `toggle_bluetooth`, `set_ringer_mode`, `set_dnd`.
  - **Personal Info & OS:** `read_notifications` (`AgentNotificationListenerService` 50-item ring buffer + active notifications), `read_sms`, `read_call_log` (`NativeCommsQueryHelper` with `PhoneLookup`), `list_installed_apps`, `search_contact`, `create_contact`, `run_adb_command`.
- **Play-Store-Safe Scoped Storage + SAF (No `MANAGE_EXTERNAL_STORAGE`):**
  - File operations in `NativeFileStorageHelper` are strictly scoped to the app workspace (`filesDir/agent_workspace/`), `MediaStore` collections (`Images`, `Video`, `Audio`, `Downloads`), and user-granted Storage Access Framework trees (`ACTION_OPEN_DOCUMENT_TREE` addressable as `saf://<alias>/...`). `MANAGE_EXTERNAL_STORAGE` is never requested.
- **Origin-Channel Delivery & UI Attachments:**
  - `TaskOriginContext` tags each task (`homeChat`, `telegram`, `overlay`, `routineManual`, `routineAutomated`). Generic requests such as "take a photo and share with me" deliver media directly back to the originating channel (`TelegramService` upload or In-App `MessageBubble` `_AttachmentCard` with image preview, Open, and Share buttons) instead of opening Android's Share Sheet or WhatsApp unless explicitly requested.
  - `SkillMemoryService` skips auto-recording rigid UI coordinate replays whenever dynamic tools (`_usedDynamicTools`) run during a task.
- **Safety Gates & Built-In Upgrade Sync (`HardwareSettingsService`):**
  - `delete_file` (outside `workspace/tmp/`) and overwriting existing files outside `workspace/` require `ask_human` confirmation. Automated background routines check `allowBackgroundCamera`, `allowBackgroundMic`, and `allowBackgroundLocation` toggles before hardware capture.
  - `CustomSkillService.syncBuiltInTemplates()` and `PersonaService.syncDefaultPersonaSkillLinks()` non-destructively add newly introduced built-in skills (`capture_and_share_photo`, `save_note_to_file`, `find_and_share_file`, `device_health_check`, `read_unread_notifications`, `record_and_share_audio`, `toggle_flashlight`, `share_current_location`) while preserving user customizations and honoring `dismissed_builtin_skill_ids`.

---

## 5. Native MethodChannel & EventChannel API Reference

### `MethodChannel("com.privateagent/accessibility")` (Dart → Kotlin)

| Category | Method Names |
| :--- | :--- |
| **Diagnostics & Settings** | `ping`, `logToNative`, `getAppVersionInfo`, `isServiceRunning`, `openAccessibilitySettings`, `openAppDetailsSettings`, `checkOverlayPermission`, `requestOverlayPermission`, `checkNativePermissions`, `requestNativePermissions` |
| **Screen Reading & Input** | `dumpScreen`, `takeScreenshot`, `clickByText`, `clickAt`, `typeText`, `pressEnter`, `scroll`, `swipe`, `pressBack`, `pressHome`, `openNotifications`, `getCurrentPackage`, `showToast`, `moveTaskToBack`, `bringAppToForeground`, `launchPackage` |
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
- `onTelegramMessageReceived` (`chatId`, `text`, `messageId`, `replyToMessageId`)
- `onTelegramCallbackReceived` (`callbackId`, `chatId`, `messageId`, `data`)

### `EventChannel("com.privateagent/accessibility_events")` (Kotlin → Dart)
Streams manual touch/scroll events (`{"type": "click", "text": ..., "x": ..., "y": ...}` and `{"type": "scroll"}`) for `TeachModeService`, excluding `ownPackageName` interactions.

### `MethodChannel("com.privateagent/device_tools")` (Dart → Kotlin)

| Category | Method Names |
| :--- | :--- |
| **Scoped Storage & SAF** | `listFiles`, `fileExists`, `readFile`, `writeFile`, `deleteFile`, `queryDeviceMedia`, `copyMediaToCache`, `openFileWithSystem`, `addSafFolder`, `getSafFolders`, `removeSafFolder` |
| **Camera, Audio & Hardware** | `takePhoto`, `recordAudio`, `stopAudioRecording`, `toggleFlashlight`, `getDeviceStatus`, `getLocation` |
| **Clipboard, Ringer, DND & Panels** | `clipboardRead`, `clipboardWrite`, `setRingerMode`, `setDnd`, `isNotificationPolicyAccessGranted`, `openNotificationPolicySettings`, `openWifiPanel`, `openBluetoothSettings` |
| **Notifications & Comms** | `readNotifications`, `readSms`, `readCallLog` |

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
- `agent_workspace/` (`filesDir/agent_workspace/`): Scoped read/write workspace (`captures/`, `tmp/`, notes, and agent files).

### Android Preferences
- `FlutterSharedPreferences`: API credentials (`api_key`, `api_base_url`, `api_model`, `api_max_steps`, `api_disable_max_steps`, `api_temperature`, `api_max_tokens`, `api_use_screen_compression`, `api_use_system_prompt`), `active_persona_id`, `auto_persona_mode`, `themeMode`, `onboarding_completed`, `background_service_enabled`, Telegram & HITL settings (`telegram_bot_token`, `telegram_enabled`, `telegram_last_chat_id`, `telegram_auto_proceed_persona_timeout`, `telegram_attach_task_screenshot`, `hitl_timeout_minutes`, `hitl_allow_screenshots`), Hardware & Built-in Sync settings (`allow_bg_camera`, `allow_bg_mic`, `allow_bg_location`, `builtin_skill_catalog_version`, `persona_skill_sync_version`, `dismissed_builtin_skill_ids`).
- `PrivateAgentPrefs` (Native Kotlin): `active_trigger_index` (`TriggerIndexPrefs`), `alarm_keys_<routineId>`, `last_dispatched_update_id`, Call state machine keys (`call_last_state`, `call_ringing_number`, `call_was_offhook`, `call_ringing_emitted`), persisted SAF folder grants (`saf_folder_grants`), and persistent cold-start ACK queues (`pending_routines`, `pending_routine_queue`, `pending_trigger_events`, `pending_telegram_queue`, `pending_telegram_callbacks`, `pending_stop`).
