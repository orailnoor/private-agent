# PrivateAgent

**PrivateAgent** is an open-source, privacy-first autonomous Android automation agent built with Flutter and native Android Kotlin. It connects any OpenAI-compatible LLM (DeepSeek, NVIDIA NIM free tier, Groq, Ollama, LM Studio, OpenRouter, or local servers) with Android's Accessibility framework, background services, and native event listeners so your phone can perceive screen layouts, execute multi-step workflows, remember persona-specific context, and react to schedules or live device events 24/7 — locally or remotely via Telegram.

---

## Table of Contents

- [Architecture & Persistent Headless Runtime](#architecture--persistent-headless-runtime)
- [Core Capabilities](#core-capabilities)
- [Feature Deep-Dives & Examples](#feature-deep-dives--examples)
  - [1. Unified Auto-Select Persona Routing](#1-unified-auto-select-persona-routing)
  - [2. 3-Tier Persona Memory & Guardrails](#2-3-tier-persona-memory--guardrails)
  - [3. Custom Skills, Composable Recipes, Teach Mode & AI Composer](#3-custom-skills-composable-recipes-teach-mode--ai-composer)
  - [4. Evaluation Workbench (Diff, Dry-Run & Live Sandbox)](#4-evaluation-workbench-diff-dry-run--live-sandbox)
  - [5. Autonomous Routines & Scalable Multi-Trigger System](#5-autonomous-routines--scalable-multi-trigger-system)
  - [6. Unified Priority & FIFO Queue, HITL Suspend & Yield & Emergency Stop](#6-unified-priority--fifo-queue-hitl-suspend--yield--emergency-stop)
  - [7. Agentic Human-in-the-Loop (HITL) Tools & Channel Routing](#7-agentic-human-in-the-loop-hitl-tools--channel-routing)
  - [8. Telegram Remote Ecosystem & Media Sharing](#8-telegram-remote-ecosystem--media-sharing)
  - [9. Unified Transfer Hub (Import / Export Bundles)](#9-unified-transfer-hub-import--export-bundles)
  - [10. Unified Native Phone, Hardware & Scoped File Tools + Origin Delivery](#10-unified-native-phone-hardware--scoped-file-tools--origin-delivery)
- [Installation & Release Channels](#installation--release-channels)
- [Setup Instructions (Including 100% Free Tier)](#setup-instructions-including-100-free-tier)
- [Knowledge Base & Technical Documentation](#knowledge-base--technical-documentation)
- [Testing](#testing)
- [Credits & Attribution](#credits--attribution)
- [License](#license)

---

## Architecture & Persistent Headless Runtime

PrivateAgent operates on a **Perception → Cognition → Action** feedback loop powered by a single persistent cached `FlutterEngine` (`AgentEngineManager`):

1. **Command or Trigger Arrives:** Issued via in-app Chat/Agent mode, voice dictation (`speech_to_text`), Telegram Bot polling, exact `AlarmManager` schedule, or a native Android event listener (`new_notification`, `new_sms`, `incoming_call`, `boot_completed`).
2. **Routing & Queue Serialization:** `PersonaRouterService` resolves the right `AgentPersona` and ecosystem intent (`routine`, `skill_or_task`, `direct_action`, `media_share`, or `chat`). UI-control tasks enter `TaskQueueService` (a global queue with `500–2500ms` randomized startup jitter that keeps interactive requests strictly FIFO while ordering automated routines by global `#1..#N` priority behind interactive barriers) so concurrent triggers never fight over the screen.
3. **Fast Replay or Scoped Skill Matching:** `SkillMemoryService` checks `skills_memory.jsonl` for reliable Jaccard-matched UI macros (zero token cost). Otherwise, `SkillRouterService` routes against the resolved persona's scoped `CustomSkill` recipes and extracts parameters.
4. **Dynamic Perception & Memory Injection:** `AgentAccessibilityService` traverses `AccessibilityWindowInfo` / `AccessibilityNodeInfo` hierarchies (filtering out PrivateAgent's own Stop pill and invisible nodes), computes exact bounding-box center coordinates, and compresses the UI dump. `PersonaMemoryService` injects relevant facts, contact profiles, and recent episodes matching both the task and live screen content.
5. **Resilient LLM Reasoning, Unified Native Tools & Recovery:** `AiService` calls your configured LLM endpoint, strips reasoning `<think>` tags, repairs malformed or truncated JSON (including unquoted strings/newlines) using string-aware bracket/escape recovery, and dispatches either screen actions (`click_text`, `click_at`, `type_text`, `press_enter`, `scroll`, `swipe`, `open_app`, `lock_screen`, etc.), dynamic `notify_user` / `ask_human` HITL checkpoints, or direct native hardware/storage tools via `AgentToolRegistry` (`com.privateagent/device_tools`)—even when Accessibility Screen Control is disabled.
6. **Persistent 24/7 Headless Execution & Clean Routine Closure:** `MacroForegroundService` (`specialUse|dataSync`) keeps a native Kotlin Telegram poller and `AgentEngineManager` alive even when `MainActivity` is closed or the screen is locked—handling wakeups, keyguard dismissal, cross-app `FLAG_KEEP_SCREEN_ON` overlays, and deterministic post-run closure (`isBusyBeyondCurrentTask`, `endExecutionModeSync`, hiding the floating Stop pill, returning criteria-triggered/Telegram runs to the Home screen, re-locking if initially locked, or allowing normal Android display timeout).

---

## Core Capabilities

- **Screen Reading & Coordinate Geometry:** Inspects Android UI trees and performs text-based clicks or `GestureDescription` coordinate taps when labels are missing.
- **Unified Auto-Select Persona Routing:** Automatically selects the best persona across App Chat, Telegram, and Overlay (`Auto` mode by default), with instant `@PersonaName` / `/persona` overrides and manual chip pinning.
- **3-Tier Stateful Persona Memory:** Per-persona Core Facts, Contact/Entity Profiles, and Episodic Execution Logs retrieved dynamically against live screen content and consolidated via periodic LLM condensation.
- **Custom Skills & Composable Sub-Skills:** Build deterministic SOP recipes with dynamic `{placeholders}`, selective `requires_confirmation` safety gates, and nested `use_skill` composition.
- **AI Skill & Persona Composer:** Generate new skills/personas or enhance existing ones from plain English, with duplicate warnings, isolated draft staging, and 1-step rollback.
- **Evaluation Workbench:** Inspect field/step diffs, run parameter extraction dry-runs, and execute live on-device sandbox tests without polluting live memory or settings.
- **Teach Mode (by Demonstration):** Capture real taps and scrolls via Android Accessibility events (`TYPE_VIEW_CLICKED`, `TYPE_VIEW_SCROLLED`) into editable skill drafts.
- **Agentic Human-in-the-Loop (HITL) Tools (`ask_human` & `notify_user`):** Lets the LLM pause on genuine ambiguity, missing 2FA/OTP details, or risky actions (`confirm`, `choice`, or free `text` input with optional screenshots and `sensitive: true` log/memory redaction) or emit non-blocking `notify_user` progress updates—automatically routed **In-App** for local runs or to **Telegram** for remote and background routine runs.
- **Autonomous Routines, Global Priority & Scalable Multi-Trigger Engine:** Combine time schedules (`time_interval`, `time_daily`) with event triggers (`new_notification`, `new_sms`, `incoming_call`, `boot_completed`), global `#1..#N` drag-and-drop sequence priority ordering, `{{trigger.*}}` prompt templates, cooldowns, active hours, 5-level `RoutineTelegramNotifyLevel` (`Off`, `HITL Only`, `Basic`, `Important`, `Detailed`), lockscreen-aware active-user gating, extended guardrails (`1–100` steps, `1–60` min), FNV-1a anti-looping deduplication, and clean post-run teardown (dismissing the Stop pill, releasing screen keep-awake locks, and returning to the Home screen).
- **Unified Native Device, Hardware & Scoped File System Tools (`AgentToolRegistry` + `com.privateagent/device_tools`):** Give the agent direct native tools for Play-Store-safe Scoped Storage + SAF (`workspace/`, `MediaStore`, `saf://<alias>/...`), `Camera2` still capture (`take_photo`), audio recording (`record_audio`), flashlight control (`toggle_flashlight`), battery/network telemetry (`get_device_status`), GPS/address lookup (`get_location`), clipboard, ringer/DND controls, contacts creation, and notification/SMS/call-log queries—plus origin-channel `deliver_media` so photos, audio clips, and files return directly to Telegram or In-App Chat without unwanted Share Sheets or external contact prompts.
- **Unified Priority & FIFO Queue, Suspend & Yield & Floating Stop Pill:** Serializes screen automation tasks, orders pending automated routines by global sequence rank behind any earlier interactive tasks (`Chat`, `Telegram`, `Manual Run`, `Overlay`), suspends long-waiting `ask_human` runs into `waitingTasks` while releasing wake/overlay locks so other tasks keep running, resumes answered runs ahead of unstarted queued items, and renders an edge-docked draggable **`⏹ Stop`** pill (`+N` queued badge) over any app without extra overlay permissions.
- **24/7 Telegram Ecosystem & Origin-Channel Media Delivery:** Native background polling with inline-keyboard confirmations, concurrent multi-checkpoint HITL routing via `reply_to_message` swipe-replies, full slash command suite (`/personas`, `/skills`, `/routines`, `/queue`, `/stop`, `/screenshot`), 4096-char chunking, extracted `final_response` summaries, and direct multipart `sendPhoto`/`sendVideo`/`sendAudio`/`sendDocument` delivery for captured photos, recordings, screenshots, and `MediaStore`/SAF files.
- **Unified Transfer Hub (`privateagent_bundle_v1`):** Selectively export/import Personas, Skills, Routines, and Persona Memories with automatic dependency resolution, conflict diffing, and `Skip` / `Clone` / `Overwrite` (`Replace` or `Merge` memory) strategies.
- **Dual-Channel Signed Builds:** Side-by-side `PrivateAgent` (`stable`) and `PrivateAgent Beta` (`beta`) installs with persistent keystore signing for seamless in-place updates.

---

## Feature Deep-Dives & Examples

### 1. Unified Auto-Select Persona Routing

By default, PrivateAgent operates in **Auto** mode across Home Chat, Floating Overlay, and Telegram (`PersonaService.isAutoPersonaMode = true`):

- **Fast-path greetings:** Short conversational messages (`"hi"`, `"thanks"`, `"ok"`) route directly to your default fallback persona (`General Assistant`) with zero extra routing LLM call.
- **Ecosystem determination:** Actionable requests are evaluated by `PersonaRouterService` against all live personas (descriptions + scoped skills) and `AutonomousRoutine`s, classifying the intent as `routine`, `skill_or_task`, `direct_action`, `media_share`, or `chat`.
- **Per-request scoping:** The chosen `AgentPersona` is passed cleanly as `overridePersona` through `ActionHandler` → `TaskExecutor` → `SkillRouterService` and `PersonaMemoryService`, ensuring only that persona's system prompt, temperature override, scoped skills, and memory apply—without mutating your global pinned selection.

**Ways to control persona selection:**
- **Auto-Select (Default):** Tap the **Auto** chip in the Home Screen persona bar or send `/persona auto` in Telegram.
- **Pin a Persona:** Tap any persona chip on the Home Screen, pick it in Settings, or send `/persona Messaging Agent` / tap its button under `/personas`.
- **One-Shot Inline Override (skips confirmation):**
  - `@Messaging Agent send WhatsApp to Alice saying I'm running 10 minutes late`
  - `Use Device Operator to turn off Wi-Fi`
  - `/persona Media & Entertainment play lo-fi beats on YouTube`

---

### 2. 3-Tier Persona Memory & Guardrails

Personas are stateful across **App Chat**, **Task Execution**, **Autonomous Routines**, **Overlay**, and **Telegram** (`PersonaMemoryService`), stored atomically per persona in `persona_memories/<personaId>.json`:

| Tier | Model | What It Stores | Example |
| :--- | :--- | :--- | :--- |
| **Tier 1: Core Facts** | `PersonaCoreFact` | Durable rules, preferences, facts, and patterns (`rule \| preference \| fact \| pattern`), importance `1–5`, and `isPinned` protection. | *"Always quote prices in USD and keep client replies under 2 sentences."* (`isPinned: true`) |
| **Tier 2: Contact / Entity Profiles** | `PersonaEntityProfile` | Normalized contact/entity name, aliases, channel (`whatsapp \| telegram \| email \| sms \| general`), preferences, relationship summary, and interaction count. | **Alice** (`whatsapp`): *"Prefers concise bullet updates; confirmed Friday 3 PM call."* |
| **Tier 3: Episodic Log** | `PersonaEpisode` | Timestamped run summaries (`routine \| task \| chat \| telegram`), involved entities, reply snippet, outcome, and `isCondensed` state. | `[routine] Replied to Alice's WhatsApp message regarding Friday schedule.` |

#### How Memory Works at Runtime
1. **Zero-LLM Screen-Aware Retrieval:** On every chat turn and every step of `TaskExecutor`, `buildPromptContext()` scores facts, contact profiles, and episodes against both your prompt **and** the live `screenContent` dump. If `"Alice"` appears on screen in your WhatsApp chat list, Alice's profile is injected immediately mid-run—within the persona's `maxPromptChars` budget (default `2400`).
2. **Selective Non-Blocking Reflection:** After a task, routine, or chat turn completes, `recordExecution()` runs asynchronously without delaying your reply. Trivial greetings and no-op routine checks (e.g., *"no unread messages"*) are skipped automatically.
3. **Periodic Condensation & Pin Protection:** When uncondensed episodes reach `condenseThreshold` (default `15`), `condenseMemory()` merges older episodes into deduplicated Tier 1 facts and Tier 2 profiles. Items marked `isPinned: true` are never overwritten or auto-pruned. If offline, a deterministic fallback enforces hard caps (`maxCoreFacts: 25`, `maxEntityProfiles: 60`, `maxEpisodes: 30`).
4. **3-Tab Memory Inspector (`PersonaMemoryScreen`):** Open **Memory** from any Persona card or inside `PersonaEditorScreen` to search, manually add/edit/pin facts & contact profiles, inspect episodic history, run **Condense Now**, or **Clear Memory**.

> **Sandbox Safety:** Dry-runs and Live Tests inside `EvaluationWorkbenchScreen` read persona memory for realistic testing, while writes and reflections are strictly disabled so evaluations never pollute live memory.

---

### 3. Custom Skills, Composable Recipes, Teach Mode & AI Composer

Custom Skills combine structured step hints (`SkillActionTypes`) with `{parameter}` placeholders so the agent executes known workflows reliably with fewer LLM steps.

#### Supported Canonical Action Types (`SkillActionTypes`)
- **UI & Navigation:** `open_app` · `click_text` · `click_at` · `type_text` · `press_enter` · `scroll` · `swipe` · `press_back` · `press_home` · `wait` · `notify_user` · `ask_human` · `use_skill` (composable sub-skill) · `custom`
- **Files & Media:** `list_files` · `read_file` · `write_file` · `delete_file` · `query_media` · `deliver_media`
- **Hardware & Controls:** `take_photo` · `record_audio` · `toggle_flashlight` · `take_screenshot` · `get_device_status` · `get_location` · `clipboard_read` · `clipboard_write` · `set_volume` · `set_brightness` · `set_alarm` · `set_timer` · `toggle_wifi` · `toggle_bluetooth` · `set_ringer_mode` · `set_dnd`
- **Personal Info & OS:** `read_notifications` · `read_sms` · `read_call_log` · `list_installed_apps` · `search_contact` · `create_contact` · `run_adb_command`

#### Example: Composable Skill JSON with Confirmation Gate
```json
{
  "id": "client_followup_whatsapp",
  "name": "Send Client Quote on WhatsApp",
  "description": "Looks up or opens WhatsApp and sends a confirmed quote message to a client.",
  "icon": "chat",
  "category": "Messaging",
  "trigger_keywords": ["send quote", "whatsapp quote", "message client"],
  "parameters": [
    {
      "name": "recipient",
      "description": "Client name in WhatsApp",
      "type": "string",
      "is_required": true
    },
    {
      "name": "quote_summary",
      "description": "Price and delivery summary to send",
      "type": "string",
      "is_required": true
    }
  ],
  "steps": [
    {
      "step_number": 1,
      "instruction": "Reuse Send WhatsApp Message to message {recipient}.",
      "action_type_hint": "use_skill",
      "referenced_skill_id": "whatsapp_send",
      "parameter_mappings": {
        "recipient": "{recipient}",
        "message": "Hi {recipient}, here is your quote: {quote_summary}"
      },
      "requires_confirmation": true,
      "confirmation_message": "Send quote to {recipient} on WhatsApp?"
    }
  ]
}
```

#### Creating & Enhancing Skills/Personas with AI (`AiComposerSheet`)
From the **Personas & Skills Hub** (or inside `SkillEditorScreen` / `PersonaEditorScreen`):
- **Create with AI:** Describe what you want in plain English (e.g., *"Create a skill that opens Uber, enters my destination, and asks me to confirm before requesting a ride"*). `LlmComposerService` checks your existing catalog to emit `duplicate_warnings` or automatically reuse existing skills via `use_skill`.
- **Enhance with AI:** Audits an existing skill or persona (optionally including recent failure traces from `TaskHistoryLogger`) and saves an isolated **AI Draft** (`draft_of_skill_id` / `draft_of_persona_id`) without touching your live version.
- **Iterative Refinement & 1-Step Rollback:** Refine drafts conversationally inside the composer sheet, promote in-place (saving `previous_version_snapshot` for 1-click rollback) or promote as a brand-new item.

#### Teach Mode (by Demonstration)
Tap **Teach Skill** in the Skills editor/hub to record live Android accessibility events (`TYPE_VIEW_CLICKED`, `TYPE_VIEW_SCROLLED`) as you perform an action once on screen, then edit or parameterize the generated steps.

---

### 4. Evaluation Workbench (Diff, Dry-Run & Live Sandbox)

Before promoting an AI draft or edited candidate, open **Evaluate** (`EvaluationWorkbenchScreen`) with 3 tabs:
1. **Diff & Audit:** Side-by-side field diffs, parameter/skill additions/removals, step-level recipe changes, confirmation gate delta highlights, and the AI enhancement rationale.
2. **Dry-Run:** Simulates `SkillRouterService` matching, parameter extraction, composable sub-skill expansion warnings (e.g., missing sub-skills or cyclic references), or `Persona` routing + prompt preview against test prompts without touching the screen.
3. **Live Test:** Runs `TaskExecutor.executeTask` on-device in isolated `sandboxSkill` / `sandboxPersona` mode—bypassing `SkillMemoryService` writes and keeping `PersonaMemoryService` strictly read-only. From the workbench bar you can **Promote Draft**, **Save as New**, or **Discard**.

---

### 5. Autonomous Routines & Scalable Multi-Trigger System

An `AutonomousRoutine` pairs a `goalPrompt` and explicit LLM-evaluated `successCriteria` with **one or more `RoutineTrigger`s** (evaluated with **OR** semantics) and strict execution guardrails.

#### Built-in Trigger Types (`TriggerRegistry`)

| Trigger Type (`type`) | Category | Config Fields | Required / Optional Android Permissions | Available `{{trigger.*}}` Keys |
| :--- | :--- | :--- | :--- | :--- |
| `time_interval` | Schedule | `interval_minutes` (`10–240`) | Exact Alarm (`SCHEDULE_EXACT_ALARM`) | `scheduled_at` |
| `time_daily` | Schedule | `daily_hour` (`0–23`), `daily_minute` (`0–59`) | Exact Alarm (`SCHEDULE_EXACT_ALARM`) | `scheduled_at` |
| `new_notification` | Notification | `package_names`, `title_filter`, `text_filter`, `use_regex`, `ignore_ongoing`, `ignore_group_summary` | Notification Access (`AgentNotificationListenerService`) | `package`, `app_name`, `title`, `text`, `big_text`, `sub_text`, `channel_id` |
| `incoming_call` | Communication | `call_event` (`missed_call` \| `ringing`), `caller_filter`, `use_regex` | Required: `READ_PHONE_STATE`<br>Optional: `READ_CALL_LOG`, `READ_CONTACTS` | `call_event`, `phone_number`, `contact_name` |
| `new_sms` | Communication | `sender_filter`, `body_filter`, `use_regex` | Required: `RECEIVE_SMS`<br>Optional: `READ_CONTACTS` | `sender`, `contact_name`, `body` |
| `boot_completed` | System | `delay_seconds` (`0–300`, default `30`) | None (`BOOT_COMPLETED` / `QUICKBOOT_POWERON`; ignores app upgrades) | `boot_action`, `delay_seconds` |

Every routine and trigger also supports:
- **`active_hour_start` / `active_hour_end`** (including overnight windows like `22:00–07:00`)
- **`cooldown_seconds`** (suppresses duplicate bursts)
- **`queue_policy`**: `skipIfQueuedOrRunning` | `allowStack` (FIFO) | `replacePending`
- **`telegram_notify_level`**: `off` | `hitlOnly` (silent on status telemetry, delivers `ask_human`, `notify_user` & checkpoints) | `basic` | `important` | `detailed`
- **`guardrails`**: `max_steps_per_run` (`1–100`), `max_duration_seconds` (`1–60` min, automatically paused while waiting on `ask_human`), and `pause_on_consecutive_failures` (neutral `'postponed'`, `'skipped'`, `'cancelled'`, `'max_steps'`, and `'hitl_timeout'` outcomes never auto-pause)
- **Routine `active_user_policy`** (when unlocked screen interaction occurred in the last `30s`): `postpone5m` (retains the trigger payload across the 5-minute alarm reschedule), `skip`, or `runImmediately`.

#### Example 1: Event-Driven WhatsApp Responder with Periodic Fallback (Multi-Trigger + `{{trigger.*}}`)
```json
{
  "id": "wa_smart_responder",
  "name": "WhatsApp Notification + Hourly Sweep",
  "description": "Reacts instantly to WhatsApp notifications and runs an hourly safety check.",
  "persona_id": "messaging_specialist",
  "goal_prompt": "A WhatsApp message arrived from \"{{trigger.title}}\" saying \"{{trigger.text}}\". Open WhatsApp, inspect the conversation context, and reply politely if a response is needed. Return to chat list when done.",
  "success_criteria": "Relevant unread messages evaluated and handled, and WhatsApp returned to main chat list.",
  "execution_mode": "autonomous",
  "active_user_policy": "postpone5m",
  "triggers": [
    {
      "id": "trig_wa_notif",
      "type": "new_notification",
      "is_enabled": true,
      "cooldown_seconds": 30,
      "queue_policy": "skipIfQueuedOrRunning",
      "config": {
        "package_names": ["com.whatsapp"],
        "title_filter": "",
        "text_filter": "",
        "use_regex": false,
        "ignore_ongoing": true,
        "ignore_group_summary": true
      }
    },
    {
      "id": "trig_wa_sweep",
      "type": "time_interval",
      "is_enabled": true,
      "active_hour_start": 9,
      "active_hour_end": 21,
      "cooldown_seconds": 0,
      "queue_policy": "allowStack",
      "config": {
        "interval_minutes": 60
      }
    }
  ],
  "guardrails": {
    "max_steps_per_run": 12,
    "max_duration_seconds": 180,
    "pause_on_consecutive_failures": 3
  },
  "is_enabled": true
}
```

#### Example 2: Missed Call Follow-up SMS (Supervised Mode)
```json
{
  "id": "missed_call_followup",
  "name": "Missed Call Polite Follow-up",
  "description": "Drafts an SMS follow-up after an unanswered incoming call and asks for approval.",
  "persona_id": "messaging_specialist",
  "goal_prompt": "I missed a call from {{trigger.contact_name}} ({{trigger.phone_number}}). Open Messages and send a short polite text asking how I can help.",
  "success_criteria": "Follow-up SMS drafted and sent to the missed caller.",
  "execution_mode": "supervised",
  "active_user_policy": "postpone5m",
  "triggers": [
    {
      "id": "trig_missed_call",
      "type": "incoming_call",
      "is_enabled": true,
      "cooldown_seconds": 30,
      "queue_policy": "skipIfQueuedOrRunning",
      "config": {
        "call_event": "missed_call",
        "caller_filter": "",
        "use_regex": false
      }
    }
  ]
}
```

#### Studio & Sequence Ordering Features (`SkillsPersonasScreen` & `RoutineEditorScreen`)
- **Global Execution Priority & Drag-and-Drop Reordering (`#1..#N`):**
  - Every routine card in the **Routines** tab displays its true global `#1`, `#2`, ... sequence badge (preserved accurately even under Search or `All` / `Enabled` / `Paused` filters), and `RoutineEditorScreen` shows a read-only `Seq #N` chip when editing existing routines.
  - Tap **Reorder** (shown whenever 2+ routines exist) to open a single-column **Reorder Execution Sequence** drag-and-drop sheet (`ReorderableListView`) and drag handles to reorder execution priority.
  - When multiple routines share or match the same trigger event (or when buffered native alarms drain on wakeup), they execute sequentially in `#1..#N` order.
  - Pausing/re-enabling keeps a routine's sequence slot, deleting compacts remaining ranks, and newly created or cloned routines append at `#N+1`.
- **Quick Starter Templates:** One-tap presets for *WhatsApp Auto-Responder*, *WhatsApp Notification Auto-Responder*, *Missed Call Follow-up*, *Incoming SMS Assistant*, and *Post-Boot Startup Routine*.
- **Installed-App Multi-Picker & Inline Lazy Permission Chips:** Only prompts for specialized permissions (`Notification Access`, `Receive SMS`, `Phone State`, `Call Log`, `Contacts`, `Exact Alarms`) when you actually add a trigger that uses them.
- **Dry-Run Trigger Simulator (`Test Trigger`):** Craft synthetic notification, SMS, call, boot, or timer payloads (and toggle `User Active` simulation) to preview trigger matching, cooldown/window checks, `{{trigger.*}}` template rendering, and the exact `TRIGGER EVENT` block injected into the LLM prompt.
- **Anti-Looping Run Ledger (`RoutineLedgerService`):** Uses deterministic FNV-1a snippet hashing (`routine_ledger.json`, 24-hour window, capped at 500 entries) so periodic sweeps never reply twice to the same message.

---

### 6. Unified Priority & FIFO Queue, HITL Suspend & Yield & Emergency Stop

All UI automation requests—from **Home Chat**, **Telegram**, **Floating Overlay**, **Scheduled Alarms**, **Manual Runs**, and **External Event Triggers**—flow through `TaskQueueService` (`maxQueueSize = 25`):

- **Automated Priority with Interactive FIFO Barriers:**
  - Interactive tasks (`Home Chat`, `Telegram`, `Manual Run`, `Overlay`) always append strictly FIFO and act as **queue barriers**.
  - Automated routines (`routineScheduled`, `externalTrigger`) sort by global sequence rank `#1..#N` (with FIFO tie-breaking for equal-rank `allowStack` triggers) within the automated segment behind any earlier interactive task—never interrupting a running task or jumping ahead of an earlier interactive request.
  - *Example:* If pending queue is `[Routine #4, Chat_1, Routine #5]` and `Routine #1` triggers, it inserts behind `Chat_1` as `[Routine #4, Chat_1, Routine #1, Routine #5]`.
  - **Live Reprioritization & Startup Burst Settling:** Reordering routines updates pending automated queue segments immediately, and `500–2500ms` idle startup jitter (`0–3000ms` alarm jitter) lets near-simultaneous triggers settle so the highest-priority burst arrival starts first.
- **Suspend & Yield for HITL (`waitingTasks` & `_resumeQueue`):** When a running task calls `ask_human`, it yields the active screen/wake-lock slot cleanly and moves to `waitingTasks` with an expiry countdown (`5–300m`, default `10m`) and an isolated per-run execution context. Other queued tasks or new triggers (even for the same routine) run uninterrupted; once the user replies, the suspended run enters `_resumeQueue` ahead of unstarted queued items (including higher-ranked automated entries) and restores its foreground target app (in-app) or wakes/re-checks `active_user_policy` (Telegram).
- **Native Floating Stop Pill (`AgentAccessibilityService`):** Whenever a task or routine is active, Android renders a draggable, edge-docked **`⏹ Stop`** handle (`TYPE_ACCESSIBILITY_OVERLAY`) over any third-party app—requiring **no extra `SYSTEM_ALERT_WINDOW` permission**. Shows a `+N` badge when tasks are waiting, and is automatically excluded from `dumpScreen()` and `getCurrentPackage()` so the AI never sees or taps it.
- **Two Stop Scopes & Clean Closure:**
  - **Stop Current Task (Advance Queue):** Tap the floating **`⏹ Stop`** pill, tap Notification **Emergency Stop**, tap **Stop** in Home Screen, or send `/stop`, `"stop"`, `"stop task"`, `"cancel task"`, or `"abort"` via Telegram (quote-replying `"cancel"` to a specific HITL prompt targets only that checkpoint instead of killing active execution). Aborts delays, HTTP/AI races, and pre-queue confirmation prompts immediately, then starts the next queued task.
  - **Stop All & Clear Queue:** Send `/stop all`, `"stop all"`, or `"clear queue"` in Telegram, or tap **Clear All** in the **Queue** tab (`TaskHistoryScreen`), flushing both queued and `waitingTasks` entries.
  - **Clean Post-Routine Closure (`isBusyBeyondCurrentTask`):** Once the final queued task or criteria-triggered routine finishes, `RoutineSchedulerService` synchronously ends foreground execution mode (`MacroForegroundService.endExecutionModeSync()`), releases bright wake locks and invisible `FLAG_KEEP_SCREEN_ON` overlays, removes the floating **`⏹ Stop`** pill, returns criteria-triggered / Telegram runs to the Home screen (`pressHome()` / `moveTaskToBack()`), and either re-locks the device (if it started locked) or leaves normal Android display timeout active.
- **Execution Queue & Rich History (`TaskHistoryScreen`):** View the active task, **`WAITING FOR HUMAN INPUT`** cards (with expiry countdown, origin badge, **Respond**, and **Cancel** actions), queued task sources (`Telegram`, `Scheduled Routine`, `Manual Routine`, `App Chat`, `Overlay`, `External Trigger`) with `Seq #N` priority badges on queued automated routines, step-by-step reasoning/evaluator traces with `ask_human`/`notify_user` badges and per-step/total LLM latency timings, and 1-tap **Copy Trace**.

---

### 7. Agentic Human-in-the-Loop (HITL) Tools & Channel Routing

`TaskExecutor` dynamically exposes `notify_user` (non-blocking) and `ask_human` (blocking) whenever an active HITL channel is available and permitted for the run:

| Tool | Parameters | Behavior |
| :--- | :--- | :--- |
| **`notify_user`** | `message`, optional `include_screenshot` | Sends a concise progress alert via the active channel (`InAppHitlService` + Android `agent_hitl_channel` notification, or Telegram) and continues immediately without blocking. |
| **`ask_human`** | `question`, `input_type` (`confirm \| choice \| text`), `options` (up to 6), `include_screenshot`, `sensitive` | Pauses the agent clock, suspends the queue slot (`waitingTasks`), delivers the question (with screenshot if permitted), and resumes on `HUMAN REPLY: ...` or safe timeout wrap-up guidance. |

- **Strict Origin-Aware Routing:**
  - **In-App Runs (`homeChat` & local UI `routineManual`) → In-App (`InAppHitlService`):** Captures any pre-yield screenshot and target package *before* bringing PrivateAgent to the foreground (`bringAppToForeground`), shows the global HITL modal with **Answer Later** support and a live `HomeScreen` status bar **Respond** banner so Chat input stays unblocked while waiting, and relaunches the previous app before the next screen dump.
  - **Automated Routines & Telegram Requests → Telegram (`TelegramService`):** Automated routines only route HITL to Telegram (respecting per-routine `RoutineTelegramNotifyLevel`, where `HITL Only` stays quiet on telemetry while allowing `ask_human` / `notify_user`). Multiple concurrent open prompts track unique request IDs (`hitl_choice:<id>:<idx>`, `hitl_cancel:<id>`) and sent `message_id`s so Telegram swipe/quote-replies (`reply_to_message`) resolve the exact suspended run.
- **Privacy & Secret Redaction (`sensitive: true`):** Replies collected under `sensitive: true` (OTPs, 2FA codes, passwords) are delivered once to the active model step and redacted to `[REDACTED sensitive input]` before persistence in `TaskHistoryLogger`, `PersonaMemoryService`, and `TaskExecutor` trace summaries.
- **Configurable Guardrails (Settings → Telegram Remote Access):** Adjust **HITL Response Timeout (`5–300` min, default `10` min)** independently from the 2-minute persona confirmation timeout, and toggle **Allow HITL Screenshots** (`ON` by default).

---

### 8. Telegram Remote Ecosystem & Media Sharing

`MacroForegroundService` runs a 24/7 native Kotlin long-poller (`getUpdates` with `allowed_updates: ["message", "callback_query"]`) paired with `AgentEngineManager` so Telegram works even when the app UI is closed or the phone is locked.

#### Interactive Flows
- **Inline Keyboard Persona Confirmation:** When `Auto` mode selects a persona for a non-trivial task, PrivateAgent sends inline buttons (`✅ Use <Persona>`, `🔄 <Other Personas>`, `❌ Cancel`, plus text reply fallback). Defaults to a 2-minute cancel timeout—or enable **Auto-Proceed After Persona Timeout** in Settings (separate from the `5–300m` `ask_human` **HITL Response Timeout**).
- **Remote Checkpoints & Concurrent HITL Prompts:** Steps with `requires_confirmation: true`, `supervised` routines, and `ask_human` tools send inline buttons (`hitl_choice:`, `hitl_cancel:`, `confirm_approve:`, `confirm_reject:`), while quote-replies (`reply_to_message`) or plain-text replies resolve active checkpoints cleanly.
- **Rich Output & Origin-Channel Media Uploads:** Long answers auto-chunk across Telegram's 4096-character limit on paragraph/line boundaries; `TaskExecutor` returns full extracted answers via `final_response`; and `take_photo` / `record_audio` / `take_screenshot` / `deliver_media` / `send_media` deliver captured photos, voice clips, screenshots, and `MediaStore` / SAF files directly back to the requesting Telegram chat (`sendPhoto` / `sendVideo` / `sendAudio` / `sendDocument`, up to Telegram's 50 MB Bot API upload cap) without opening Android's Share Sheet or prompting for WhatsApp contacts unless explicitly requested. Autonomous routines can also forward media via `TelegramService.notifyRoutineMedia()` according to `RoutineTelegramNotifyLevel`.
- **Isolated Conversation History:** Telegram maintains its own `_telegramConversationHistory` separate from Home Chat while still reading and learning into `PersonaMemoryService` (`source: 'telegram'`).

#### Telegram Command Reference

| Command / Message | Behavior |
| :--- | :--- |
| Any natural-language request | Auto-selects best persona (with inline confirmation), or matches a routine/skill/direct action/media share. |
| `@PersonaName <task>` | Runs `<task>` immediately using `<PersonaName>` without confirmation prompt. |
| `/help` or `/start` | Displays command summary and smart routing examples. |
| `/personas` | Lists all personas, current mode (`Auto-Select` or `Pinned`), and inline buttons to switch/pin. |
| `/persona <name\|auto> [task]` | Pins a persona, restores `auto`, or runs a one-shot task (`/persona Device Operator turn off Wi-Fi`). |
| `/skills` | Lists all enabled Custom Skills with categories and `{parameter}` signatures. |
| `/routines` or `/macros` | Lists Autonomous Routines with trigger summaries and inline `▶ Run` / `⏸ Disable` buttons. |
| `/run <name>` or `/macro <name>` | Runs or queues a routine immediately. |
| `/queue` | Shows currently running and queued tasks with inline `⏹ Stop Current` and `🗑 Clear All` buttons. |
| `/stop` (or `"stop"`, `"cancel task"`, `"abort"`) | Cancels the current task/prompt and advances the queue. |
| `/stop all` (or `"stop all"`, `"clear queue"`) | Cancels the active task and flushes all pending queued tasks. |
| `/screenshot` | Captures the current screen via Accessibility (Android 11+) and sends it as a photo. |
| `/history` | Displays recent task and routine execution outcomes. |
| `/status` | Reports Accessibility Service, Background Listener, Shizuku ADB, Persona Mode, and Queue status. |

**Example media requests over Telegram:**
- `"Click a photo via camera and share with me"` (`take_photo` → `deliver_media(path: "latest_capture")` → uploads directly to Telegram)
- `"Record a 10 second audio note and send it to me"` (`record_audio` → `deliver_media` → uploads via `sendAudio`)
- `"Take a screenshot and send it to me"` (`take_screenshot` → `deliver_media`)
- `"Send me the latest photo from my phone"` (`query_media` / `deliver_media` with `media_type: "photo"`)
- `"Send the invoice PDF document from Downloads"` (`query_media` / `deliver_media` with `media_type: "document", query: "invoice"`)

---

### 9. Unified Transfer Hub (Import / Export Bundles)

Open **Import / Export Hub** (`TransferHubScreen`) from Settings or the Personas & Skills Hub to replicate setups across devices or share templates safely using the `privateagent_bundle_v1` JSON schema:

- **Smart Dependency Resolution:** Selecting a Routine automatically offers to include its linked `AgentPersona`, `unlockSkillId`, `assignedSkillIds`, and recursive composable `use_skill` sub-skills (with cycle protection).
- **Optional Persona Memory Toggle:** **Include Persona Memory** defaults to `ON` for full cross-device state replication, or toggle `OFF` to share clean persona definitions without private contact history.
- **Interactive Import Review:** Previews conflicts with field-by-field diffs and lets you choose per-item or bulk actions:
  - **Overwrite:** Updates existing items; choose whether imported persona memory **Replaces** local memory (default) or **Merges** with local facts/contacts/episodes.
  - **Clone:** Imports under a new generated ID and remaps any bundled persona memory cleanly to the cloned persona ID.
  - **Skip:** Keeps your local item untouched.
- **Routine Sequence Preservation:** Bundle exports preserve your global routine execution sequence; on import, **Overwrite** updates routines in their existing local slot while net-new or **Clone**d routines append at `#N+1` in exported bundle order.
- **Native Storage I/O:** Export via Android Share Sheet or directly to public `Downloads/` via `MediaStore`, and import by pasting JSON or picking `.json` files via Android SAF (`pickJsonFile`).

---

### 10. Unified Native Phone, Hardware & Scoped File Tools + Origin Delivery

PrivateAgent exposes a single unified native tool catalog (`AgentToolRegistry`, bridged via `MethodChannel("com.privateagent/device_tools")` and modular Kotlin helpers) across Chat, Single-Step Actions, `TaskExecutor` multi-step tasks (including when Screen Control Accessibility is turned off), Autonomous Routines, and `LlmComposerService`.

#### Play-Store-Safe Scoped Storage + SAF (No `MANAGE_EXTERNAL_STORAGE`)
- **App Workspace (`filesDir/agent_workspace/`):** Full read/write/list/delete access for agent notes, logs, captures (`workspace/captures/`), and scratch files (`workspace/tmp/`).
- **`MediaStore` Collections:** Query and deliver device Photos (`Images`), Videos, Audio files, and `Downloads/` using standard Scoped Storage permissions (`READ_MEDIA_*` / Android 8–12 legacy permissions).
- **Approved SAF Folders (`saf://<alias>/...`):** Grant persistent read/write access to specific user-chosen folders (e.g., Documents, Notes, Obsidian vault) via Android's Storage Access Framework (`ACTION_OPEN_DOCUMENT_TREE`) under **Settings → Device Access & Storage (SAF)**—strictly without `MANAGE_EXTERNAL_STORAGE`.

#### Native Tool Groups
| Group | Tools | Notes |
| :--- | :--- | :--- |
| **Files & Media** | `list_files`, `read_file`, `write_file`, `delete_file`, `query_media`, `deliver_media` | `write_file` / `delete_file` support `workspace/`, `downloads/`, and `saf://<alias>/...`; `deliver_media` supports `latest_capture`. |
| **Camera, Audio & Torch** | `take_photo`, `record_audio`, `toggle_flashlight`, `take_screenshot` | Primary `Camera2` still capture (front/back lens, flash) with stock Camera UI + `MediaStore` fallback. |
| **Telemetry, Location & Controls** | `get_device_status`, `get_location`, `clipboard_read`, `clipboard_write`, `set_volume`, `set_brightness`, `set_alarm`, `set_timer`, `toggle_wifi`, `toggle_bluetooth`, `set_ringer_mode`, `set_dnd` | Battery, charging, Wi-Fi/cellular state, GPS + geocoded address, system panels or silent Shizuku toggles, and Do Not Disturb. |
| **Personal Info & OS** | `read_notifications`, `read_sms`, `read_call_log`, `list_installed_apps`, `search_contact`, `create_contact`, `run_adb_command` | `read_notifications` reads active status-bar items plus a 50-item ring buffer in `AgentNotificationListenerService`; `read_sms` / `read_call_log` enrich numbers with Contact names. |

#### Origin-Channel Delivery, Safety Gates & Upgrade-Synced Built-in Skills
- **Origin-Channel Delivery (`TaskOriginContext` + `deliver_media`):** Requests such as *"take a photo and share with me"* automatically return captured media through the originating channel—direct multipart upload in **Telegram**, or an inline preview card with **Open** / **Share** actions in In-App Chat (`MessageBubble`)—reserving external apps (WhatsApp, Gmail, Share Sheet) strictly for explicit instructions like *"send on WhatsApp to Alice"*. Runs that execute dynamic native tools automatically skip `SkillMemoryService` UI coordinate recording.
- **Safety & Background Guardrails (`HardwareSettingsService`):** User-requested reads, captures, and origin replies execute seamlessly; `delete_file` (outside `workspace/tmp/`) and overwriting existing files outside `workspace/` trigger `ask_human` confirmation. Automated background routines honor independent **Allow Camera / Microphone / Location in Background Tasks** toggles in Settings.
- **Built-in Skills & Non-Destructive Sync:** Ships 8 built-in skill templates (*Capture & Share Photo*, *Save Note to File*, *Find & Share File*, *Device Health Check*, *Read Unread Notifications*, *Record & Share Audio Clip*, *Toggle Flashlight*, *Share Current Location*) seeded cleanly on upgrade via `CustomSkillService.syncBuiltInTemplates()` and `PersonaService.syncDefaultPersonaSkillLinks()` without overwriting edits or resurrecting deleted built-in skills.

---

## Installation & Release Channels

Download pre-built APKs from the [Releases Page](https://github.com/nozelrosario/private-ai-agent/releases).

### Release Channels (Side-by-Side Coexistence)

| Channel | Package ID | App Label | Accessibility Service Label | Source |
| :--- | :--- | :--- | :--- | :--- |
| **Stable** | `com.orailnoor.privateagent` | `PrivateAgent` | `PrivateAgent Screen Control` | `main` (`v*` tags) |
| **Beta** | `com.orailnoor.privateagent.beta` | `PrivateAgent Beta` | `PrivateAgent Beta Screen Control` | `develop` pre-releases (`v*-beta.*`) |

Because `beta` uses `applicationIdSuffix = ".beta"`, you can install both **PrivateAgent** and **PrivateAgent Beta** side-by-side on the same phone with isolated data, launcher badges, and Shizuku provider authorities.

### Choosing the Right APK
- **Recommended:** `app-<flavor>-universal-release.apk` (supports ARM64, 32-bit ARM, and x86_64 in one package).
- **Split-ABI APKs:** Most modern Android phones (Snapdragon, Tensor, Dimensity, Exynos) use `app-<flavor>-arm64-v8a-release.apk`.
- **Android Version:** Supports **Android 8.0 (API 26)+** (API 30+ recommended for Accessibility screenshots and full background wake controls; release builds support 16 KB page alignment for Android 15/16).

> **Upgrading Existing Installs:** Keep using the same APK variant (`universal` or `arm64-v8a`) across upgrades to prevent split-ABI `versionCode` conflicts. All CI release builds are signed with a persistent release keystore so updates install cleanly in-place. (If migrating from a legacy debug-signed build prior to `v1.0.6`, uninstall once first.)

---

## Setup Instructions (Including 100% Free Tier)

You can run PrivateAgent **100% free** using NVIDIA NIM's free catalog, Groq's free tier, OpenRouter, or a local Ollama / LM Studio server.

1. **Install the APK** and complete the 3-step onboarding wizard (**Welcome → Permissions → AI Setup**).
2. **Grant Mandatory Permissions:**
   - **Screen Control (Accessibility):** Enable *PrivateAgent Screen Control* (or *PrivateAgent Beta Screen Control*).
   - **Microphone:** Required for voice commands.
3. **Configure Your AI Provider (Onboarding or Settings → AI Engine Configuration):**
   - **NVIDIA NIM (Free Tier):** Tap the **NVIDIA** quick-select chip (`https://integrate.api.nvidia.com/v1`), paste your free NVIDIA API key from [build.nvidia.com](https://build.nvidia.com/), and choose a verified free chat model via **Fetch** (defaults to `z-ai/glm-5.2`; catalog also supports `openai/gpt-oss-120b`, `deepseek-ai/deepseek-v4-flash`, `meta/llama-3.3-70b-instruct`, `nvidia/nemotron-3-super-120b-a12b`, and more).
   - **Other Quick-Select Presets:** **DeepSeek** (`https://api.deepseek.com`), **Groq** (`https://api.groq.com/openai/v1`), **Ollama Cloud** (`https://ollama.com/v1`), **Local Server** (`http://192.168.1.X:8080/v1`), or **Custom** (e.g., OpenRouter `https://openrouter.ai/api/v1`).
4. **(Optional) 24/7 Background, Hardware, Storage (SAF) & Trigger Permissions:**
   - In **Settings → 24/7 Background Service & Power**, enable **24/7 Background Listener**, grant **Battery Optimization Exemption**, and check **Alarms & Reminders** / **Full Screen Intent** (Android 14+).
   - Trigger and native-tool permissions (**Camera**, **Photos & Media**, **Audio Files**, **Location**, **Notification Access**, **Receive SMS**, **Phone State**, **Call Log**, **Contacts**, **Do Not Disturb Policy**) can be granted during Onboarding, in **Settings → App Permissions**, or lazily when configuring triggers.
   - In **Settings → Device Access & Storage (SAF)**, toggle background automated access for **Camera / Microphone / Location** and optionally approve persistent folders (`saf://`) via Android's Storage Access Framework.
5. **(Optional) Telegram Remote Control:**
   - Create a bot via `@BotFather`, paste the token in **Settings → Telegram Remote Access**, toggle **Enable Telegram Bot**, and optionally configure **Auto-Proceed After Persona Timeout**, **HITL Response Timeout (ask_human)**, **Allow HITL Screenshots**, and **Attach Screenshot After Telegram Tasks**.

### Fixing “Restricted setting” When Enabling Accessibility on Sideloaded APKs
Android 13+ blocks Accessibility access for manually installed APKs by default:
1. Open Android **Settings → Apps → PrivateAgent** (or **PrivateAgent Beta**).
2. Tap the **three-dot menu (⋮)** in the top-right corner.
3. Select **Allow restricted settings** and confirm.
4. Return to PrivateAgent's onboarding/settings dialog and enable **PrivateAgent Screen Control** in Accessibility Settings.

---

## Knowledge Base & Technical Documentation

- **[Knowledge Base Index](KNOWLEDGE_BASE.md)** — Quick project overview, architecture map, and release cheatsheet.
- **[Master Technical Knowledge Base](docs/KNOWLEDGE_BASE.md)** — Complete file-by-file inventory, subsystem deep-dives, MethodChannel/EventChannel API reference, and storage schemas.
- **[Architecture & Workflow Diagrams](docs/ARCHITECTURE_DIAGRAMS.md)** — Mermaid diagrams for system architecture, cognitive loop, Telegram ecosystem, multi-trigger routines, 3-tier memory, composer/workbench, priority & FIFO queue/stop, HITL origin routing, and CI/CD.
- **[CI/CD & Dual-Channel Release Guide](docs/CI_CD_RELEASE_GUIDE.md)** — Product flavors, keystore signing, GitHub Actions pipeline, and upgrade guidance.
- **Feature Design Specifications:**
  - [Autonomous Routines & Scheduler](docs/AUTONOMOUS_ROUTINES_PLAN.md)
  - [3-Tier Persona Memory & Replication](docs/PERSONA_MEMORY_PLAN.md)
  - [Telegram Ecosystem & Auto-Persona Routing](docs/TELEGRAM_ECOSYSTEM_PLAN.md)
  - [Task Cancellation & Unified FIFO Queue](docs/ISSUE_10_STOP_AND_QUEUE_PLAN.md)
  - [Scalable Multi-Trigger Routine System](docs/ISSUE_14_SCALABLE_TRIGGERS_PLAN.md)
  - [Unified Native Phone, Hardware & Scoped File Tools + Origin Delivery (#34)](docs/ISSUE_34_DEVICE_TOOLS_AND_DELIVERY_PLAN.md)

---

## Testing

The `test/` suite contains unit and widget tests covering all major subsystems:

```bash
flutter pub get
flutter analyze
flutter test
```

Test files (**14 suites, 169 tests**):
- `test/about_screen_test.dart` — About screen summary card, live version retrieval, GitHub/docs/releases links, and contributor credits
- `test/ai_service_test.dart` — String-aware JSON extraction/repair (including unquoted strings/newlines), structured JSON retries, NVIDIA model filtering
- `test/autonomous_routines_test.dart` — Routine serialization, 5-level `RoutineTelegramNotifyLevel`, extended guardrails (`1–100` steps / `1–60m`), neutral `hitl_timeout`, global `reorderRoutines()` persistence, paused rank retention, deletion compaction, import overwrite/append placement, FNV-1a anti-looping ledger, structured trace logging
- `test/compact_hub_ui_test.dart` — Compact hub card components, stepper controls, responsive layout primitives, global routine `#rank` badges under filtering, drag-and-drop Reorder sheet, and `RoutineEditorScreen` `Seq #N` rank chip
- `test/custom_skills_and_personas_test.dart` — `CustomSkill`, `RecipeStep`, expanded `SkillActionTypes` hardware/file/delivery aliases & labels, and `AgentPersona` scoping
- `test/device_tools_and_channel_delivery_test.dart` — `AgentToolRegistry` prompt generation & dispatch across file/media/camera/audio/torch/telemetry/location/clipboard/comms/OS tools, HITL destructive/overwrite safety gates, `HardwareSettingsService` background gates, Telegram vs In-App vs WhatsApp origin-channel `TaskExecutor` delivery, Accessibility-disabled tool fallback, `SkillMemoryService` skip on dynamic tools, and non-destructive built-in skill/persona upgrade sync
- `test/llm_composer_and_transfer_test.dart` — Draft isolation, promotion/rollback, composable sub-skills, LLM composer, Evaluation diffs/dry-runs, TransferBundle v1
- `test/navigation_back_test.dart` — Android back-button / Flutter route and drawer navigation sync
- `test/persona_memory_test.dart` — 3-tier memory models, atomic disk persistence, budgeted screen-aware retrieval, reflection, condensation, and bundle replication
- `test/routine_skills_and_prompt_trace_test.dart` — Scoped routine skills, per-step/total LLM timing, prompt trace diagnostics, HITL prompt gating/redaction, `notify_user` / `ask_human`, and `type_text` wait recovery
- `test/routine_triggers_test.dart` — Multi-trigger migration, `TriggerRegistry` matchers & `{{trigger.*}}` templating, cooldowns, queue policies, active-user gating, multi-match & buffered alarm priority ordering, `TransferBundle` sequence export/import, notify level UI, `RoutineEditorScreen` widget tests, and criteria-triggered routine teardown (`isBusyBeyondCurrentTask`, Stop overlay hide, Home return, conditional re-lock, queued burst defer, `skip` safety)
- `test/settings_screen_test.dart` — Settings scroll stability, accessibility status caching, HITL timeout/screenshot persistence, and Device Access & Storage (SAF) card + background hardware toggle tests
- `test/task_queue_and_stop_test.dart` — `TaskQueueService` priority ordering & interactive FIFO barriers, `allowStack` tie-breaking, idle startup burst resolution, live queue reprioritization, Suspend & Yield (`waitingTasks` / `_resumeQueue`), isolated per-run HITL contexts, pre-queue/mid-run cancellation, Stop overlay sync, Queue tab `Seq #N` badges, and `AgentRuntimeService` headless init
- `test/telegram_ecosystem_test.dart` — `PersonaRouterService`, inline-keyboard confirmation/timeout, concurrent HITL checkpoints & `reply_to_message` routing, screenshot gating, `HITL Only` telemetry filter, chunking, multipart uploads (including `sendAudioFile`, `notifyRoutineMedia`, and live `ActionHandler` attachment deduplication), slash commands, and `final_response` extraction

---

## Credits & Attribution

- **Maintainer & Current Evolution:** [Nozel Rosario (@nozelrosario)](https://github.com/nozelrosario) — Lead developer & maintainer of [`nozelrosario/private-ai-agent`](https://github.com/nozelrosario/private-ai-agent), independently evolved with custom skills, personas, 3-tier persona memory, multi-trigger routines, unified FIFO queue/stop controls, Telegram ecosystem, and dual-channel CI releases.
- **Upstream Origin & Original Contributors:**
  - [Orailnoor (@orailnoor)](https://github.com/orailnoor) — Original creator of PrivateAgent ([`orailnoor/private-agent`](https://github.com/orailnoor/private-agent)).
  - [Tech Jarves (@techjarves)](https://github.com/techjarves) — Original fork contributor (early UI modernization, overlay handoff groundwork, and model preset support).

---

## License

This project is open-source and available for modification.
