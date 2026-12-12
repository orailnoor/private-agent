# GitHub Issue #34 Architecture & Implementation Plan: Unified Native Phone, Hardware & Scoped File System Tools with Origin-Channel Media Delivery and Upgrade-Synced Built-in Skills

> **GitHub Issue:** [#34](https://github.com/nozelrosario/private-ai-agent/issues/34)  
> **Target Branch:** `develop`  
> **Feature Branch:** `feature/issue-34-device-tools-and-delivery`

---

## Feature Overview & Problem Statement

During remote testing over Telegram (*"click a photo via camera and share with me"*), PrivateAgent captured a photo using the Camera app, then tapped Android's Share button and paused with an `ask_human` prompt listing WhatsApp contacts from Android's system Share Sheet instead of reading the photo and sending it back over Telegram.

Four architectural gaps caused this failure and limited overall phone automation capabilities:

1. **Tool Split Between Single-Step (`ActionHandler`) and Multi-Step (`TaskExecutor`) Execution:**
   - `AiService._systemPrompt` (`lib/services/ai_service.dart`, lines 707–749) exposes `take_screenshot` and `send_media` only as single-step `ActionHandler` (`lib/services/action_handler.dart`, lines 172–256) actions.
   - Multi-step goals route to `execute_task` -> `TaskExecutor` (`lib/services/task_executor.dart`, lines 160–227), whose `_taskSystemPrompt` only knows accessibility UI gestures (`open_app`, `click_text`, `click_at`, `type_text`, `press_enter`, `scroll`, `swipe`, `press_back`, `press_home`, `lock_screen`, `wait`, `done`) and HITL prompts (`notify_user`, `ask_human`). It had **no** native tools to capture photos, read/write the filesystem, query `MediaStore`, inspect hardware state, or deliver outbound media mid-task.
2. **Missing Origin-Channel Delivery & Attachment Return Contract:**
   - `TaskExecutor.executeTask` and `TaskExecutor.executeAutonomousRoutine` only received `hitlChannelLabel` (`'Telegram'` or `'In-App'`) for HITL prompts and returned a plain `String` (`doneSummary`), with no structured media/file attachment payload.
   - `TelegramService._dispatchActionResultMedia` (`lib/services/telegram_service.dart`, lines 1425–1494 & 2095–2131) only ran for single-step `take_screenshot` / `send_media` results; `ActionHandler`'s `case 'execute_task':` returned only text with `metadata == null`, and `HomeScreen` / `MessageBubble` (`lib/widgets/message_bubble.dart`) did not render inline media/file attachment cards.
3. **Incomplete Native Device, File System & Hardware Bridges:**
   - `MainActivity.kt` supported `pickJsonFile`, `saveJsonFileToDownloads`, `queryDeviceMedia` (Images, Video, Downloads), and `copyMediaToCache`, but lacked general Scoped Storage + SAF file read/write/list/delete, `Camera2` direct capture, microphone recording, flashlight/torch, location, clipboard, SMS/call-log queries, device telemetry, and notification retrieval (`AgentAction.availableActions` in `lib/models/agent_action.dart`, line 28 listed `'read_notifications'` without an executor implementation).
4. **Built-in Skills Never Synced on Upgrade & Lacked Tool Action Support:**
   - `CustomSkillService.init()` (`lib/services/custom_skill_service.dart`, lines 94–118) only seeded `_getDefaultTemplates()` (`whatsapp_send`, `youtube_search`, `wifi_toggle`) on fresh installs when `custom_skills.json` did not exist; existing installations never received new built-in skills on upgrade, and `SkillActionTypes` (`lib/models/custom_skill.dart`, lines 5–38) lacked native tool step types.

---

## Important Architectural & Platform Constraints

- **Play-Store-Safe Manifest & Storage Boundary:** **`MANAGE_EXTERNAL_STORAGE` MUST NOT be added** to `android/app/src/main/AndroidManifest.xml`. File system access uses App Sandbox Workspace (`filesDir/agent_workspace/`), `MediaStore`, and user-approved persistent SAF trees (`ACTION_OPEN_DOCUMENT_TREE`).
- **Android 14+ Background Camera/Microphone Fallback:** Android 14+ restricts starting camera or microphone capture from a purely background service unless a foreground window or eligible foreground/BAL context exists. The fallback path uses `AgentEngineManager.launchActivityFromBackground` / `MacroForegroundService.triggerFullScreenWakeup` to briefly surface `MainActivity`, perform the capture, and restore/relock the screen afterward.

---

## Finalized Architecture & Design Decisions

| Area | Decision | Rationale & Minor Details |
|---|---|---|
| **Execution Architecture** | **Unified native tool layer across `TaskExecutor`, `ActionHandler`, `AiService` & `CustomSkills`** | A single `AgentToolRegistry` exposes all native tools across single-step actions, multi-step `TaskExecutor` loops (tasks + autonomous routines), `SkillActionTypes`, and `LlmComposerService`. |
| **Origin-Channel Delivery** | **Strict origin-channel default + `deliver_media` tool + In-App attachment cards** | The LLM is explicitly told the requesting channel (`Telegram`, `In-App Chat`, `Floating Overlay`, or `Autonomous Routine`). Generic *"share/send with me"* invokes `deliver_media` back to the same channel (Telegram upload or In-App preview/open/share card); external apps (WhatsApp, Gmail, Android Share Sheet) are ONLY used when explicitly named. |
| **Camera Capture** | **Native `Camera2` primary (`take_photo`) + Stock Camera UI & `MediaStore` fallback** | `take_photo` (front/back lens, flash mode) captures deterministically without OEM Camera UI fragility; falls back to launching Stock Camera + reading latest `MediaStore` DCIM image if `CAMERA` permission is missing or stock UI is explicitly requested. |
| **File System Scope** | **Play-Store-friendly Scoped Storage + SAF only (NO `MANAGE_EXTERNAL_STORAGE`)** | Reads/writes/lists across: (1) App Sandbox Workspace (`filesDir/agent_workspace/`), (2) `MediaStore` (`Images`, `Video`, `Audio`, `Downloads`), and (3) user-approved persistent SAF folders (`ACTION_OPEN_DOCUMENT_TREE` + `takePersistableUriPermission`). |
| **Phone & Hardware Suite** | **4 tool groups: Files/Media, Camera/Audio/Torch, Telemetry/Location/Clipboard/Toggles, Comms/Notifs/Apps** | Includes `list_files`, `read_file`, `write_file`, `delete_file`, `query_media`, `deliver_media`, `take_photo`, `record_audio`, `toggle_flashlight`, `get_device_status`, `get_location`, `clipboard_read`, `clipboard_write`, connectivity/ringer/DND controls, `read_notifications`, `read_sms`, `read_call_log`, `list_installed_apps`, `search_contacts`, `create_contact`, plus existing volume/brightness/alarm/timer/Shizuku controls inside multi-step tasks. *(Multimodal `inspect_image` is excluded from this issue scope.)* |
| **Safety & HITL Gates** | **Seamless user-requested reads/captures/origin-replies; confirm only destructive or third-party external actions + Settings toggles** | Avoids friction on requests like *"click a photo and share with me"*. Requires `ask_human` confirmation on `delete_file`, overwriting existing files in SAF/Downloads, and sending SMS/calls/emails/WhatsApp messages to third parties. Includes Settings toggles for background hardware access (`camera`, `mic`, `location`). |
| **Background Hardware UX** | **Silent background first + brief `MainActivity` foreground fallback + Settings Permissions & SAF Manager** | Attempts silent capture/query first; if Android 14+ blocks background camera/mic, briefly surfaces `MainActivity` via `AgentEngineManager.launchActivityFromBackground`, captures, and restores/relocks afterward. |
| **Tool Awareness & Built-in Skills** | **Full tool awareness for all Personas + non-destructive upgrade sync of new built-in `CustomSkill`s** | All Personas can inspect/invoke the unified tool catalog; `CustomSkillService` & `PersonaService` additively seed missing built-in system templates on upgrade without overwriting customized edits or resurrecting explicitly deleted built-ins. |

---

## System Flow Architecture

```mermaid
flowchart TD
    Origin["Request Origin: Telegram / HomeChat / Overlay / Routine"] --> Router["PersonaRouterService + TaskOriginContext"]
    Router --> Exec["ActionHandler / TaskExecutor (ad-hoc & routine)"]
    Exec <--> Registry["AgentToolRegistry (Unified Schemas & Prompt Builder)"]
    Registry -->|"UI Actions"| Acc["AgentAccessibilityService"]
    Registry -->|"File / Media / Camera / Hardware / OS"| Bridge["MethodChannel: com.privateagent/device_tools"]
    Bridge --> Native["Kotlin Helpers: FileStorage / Camera2 / Audio / Hardware / Comms / NotifBuffer"]
    Registry -->|"deliver_media / Attachment Collector"| Result["TaskExecutionResult (text + attachments)"]
    Result -->|"Origin = telegram"| TG["TelegramService (sendPhoto / sendVideo / sendAudio / sendDocument)"]
    Result -->|"Origin = home_chat / overlay"| UI["HomeScreen / MessageBubble (Image Preview + Open/Share Card)"]
    Result -->|"Origin = routine"| Sched["RoutineSchedulerService (Telegram if notifyLevel allows)"]
```

---

## Implementation Phases

### Phase 1: Android Manifest & Modular Native Kotlin Tool Layer
- `android/app/src/main/AndroidManifest.xml` & `android/app/src/main/res/xml/file_paths.xml` & `android/app/build.gradle.kts` (`documentfile`, `FileProvider`, Play-Store-safe permissions, optional `<uses-feature android:required="false" />`, `IMAGE_CAPTURE` query)
- `android/app/src/main/kotlin/com/orailnoor/privateagent/AgentNotificationListenerService.kt` (bounded 50-item notification ring buffer + `getRecentAndActiveNotifications`)
- `NativeFileStorageHelper.kt`, `NativeCameraHelper.kt`, `NativeHardwareHelper.kt`, `NativeCommsQueryHelper.kt`
- `MainActivity.kt` (`SAF_TREE_REQUEST_CODE`, `MethodChannel("com.privateagent/device_tools")` registered inside `registerAccessibilityChannel`, foreground elevation helper for hardware capture)

### Phase 2: Dart Models, Tool Bridge & Unified `AgentToolRegistry`
- `lib/models/agent_tool.dart` (`AgentToolDefinition`, `ToolSafetyLevel`, `TaskAttachment`, `TaskOriginContext`, `TaskExecutionResult`)
- `lib/services/device_tools_service.dart` (typed wrapper over `com.privateagent/device_tools` + service bridges + test overrides)
- `lib/services/agent_tool_registry.dart` (single catalog, prompt generators, safety/HITL gates, unified execution dispatcher)
- `lib/models/agent_action.dart`, `lib/models/custom_skill.dart`, `lib/models/chat_message.dart`

### Phase 3: Execution Loop, Channel Delivery & LLM Prompts
- `lib/services/task_executor.dart` (`originContext`, `onDeliverMedia`, native tool execution inside `executeTask` & `executeAutonomousRoutine`, `latest_capture`, `SkillMemoryService` skip guard, `lastTaskAttachments`)
- `lib/services/action_handler.dart`, `lib/services/ai_service.dart`, `lib/services/persona_router_service.dart`, `lib/services/llm_composer_service.dart`
- `lib/services/telegram_service.dart` (`sendAudioFile`, live deduplicated `onDeliverMedia`, `originContext`), `lib/services/agent_runtime_service.dart`, `lib/services/routine_scheduler_service.dart`, `lib/overlay_main.dart`

### Phase 4: Built-in Skills, Upgrade Sync & Settings/UI
- `lib/services/hardware_settings_service.dart`
- `lib/services/custom_skill_service.dart` & `lib/services/persona_service.dart` (8 built-in templates + non-destructive `syncBuiltInTemplates()` + additive persona linking)
- `lib/widgets/message_bubble.dart` & `lib/screens/home_screen.dart` (inline image/audio/document attachment cards with Open & Share buttons)
- `lib/screens/settings_screen.dart`, `lib/screens/onboarding_screen.dart`, `lib/screens/skill_editor_screen.dart`, `lib/screens/skills_personas_screen.dart`

### Phase 5: Automated Tests & Documentation
- `test/device_tools_and_channel_delivery_test.dart`
- Updates to `test/telegram_ecosystem_test.dart`, `test/custom_skills_and_personas_test.dart`, `test/settings_screen_test.dart`
- Documentation sync in `docs/KNOWLEDGE_BASE.md`
