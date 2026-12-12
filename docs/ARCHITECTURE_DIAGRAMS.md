# Architecture & Workflow Diagrams

This document maps out the key subsystems, execution lifecycles, and pipelines inside **PrivateAgent** using Mermaid diagrams.

---

## 1. High-Level System Architecture

```mermaid
graph TB
    subgraph Client_Inputs["Input & Event Channels"]
        Voice["Voice Recognition (STT)"]
        ChatUI["Flutter HomeScreen & OverlayApp"]
        TGPoller["MacroForegroundService (24/7 Telegram Poller)"]
        NativeTriggers["Native Receivers & Listeners (Notif / SMS / Call / Boot / Alarm)"]
    end

    subgraph Runtime_Core["Headless Persistent Engine & Routing"]
        EngineMgr["AgentEngineManager (Shared Cached FlutterEngine)"]
        RuntimeSvc["AgentRuntimeService"]
        PersonaRouter["PersonaRouterService (Auto / Pin / @Override)"]
        TriggerReg["TriggerRegistry & RoutineSchedulerService"]
        TaskQueue["TaskQueueService (Automated Priority + FIFO Barriers + Suspend/Yield + Jitter)"]
    end

    subgraph Flutter_Execution["Automation, Memory & Authoring (lib/)"]
        ActionHandler["ActionHandler"]
        TaskExecutor["TaskExecutor Loop + Evaluator + HITL Tools"]
        SkillMemory["SkillMemoryService (Jaccard Replay)"]
        SkillRouter["SkillRouterService (Scoped CustomSkills)"]
        PersonaMemory["PersonaMemoryService (3-Tier Memory)"]
        Ledger["RoutineLedgerService (FNV-1a Dedupe)"]
        Recovery["RecoveryEngine"]
        AiService["AiService (JSON Repair & Retries)"]
        HitlBridge["InAppHitlService + TelegramService + HitlSettingsService"]
        Composer["LlmComposerService + EvaluationService + TransferBundleService"]
    end

    subgraph Native_Android["Android Native Layer (android/)"]
        Bridge["MainActivity MethodChannel / EventChannel + ACK Queues"]
        TriggerPrefs["TriggerIndexPrefs Pre-Filter"]
        AccessService["AgentAccessibilityService.kt (UI Tree, Gestures, Keep-Awake, Stop Pill)"]
        ShizukuService["ShizukuService / ADB Shell"]
        SystemIntents["OS Intents & MediaStore (Dialer, SMS, Alarms, Media)"]
    end

    subgraph Cloud_AI["OpenAI-Compatible LLM Providers"]
        NVIDIA["NVIDIA NIM Free Catalog"]
        DeepSeek["DeepSeek API"]
        Groq["Groq"]
        LocalLLM["Ollama / LM Studio / OpenRouter / Custom"]
    end

    Voice --> ChatUI
    ChatUI --> PersonaRouter
    TGPoller --> EngineMgr
    NativeTriggers --> TriggerPrefs --> EngineMgr
    EngineMgr --> RuntimeSvc
    RuntimeSvc --> PersonaRouter
    RuntimeSvc --> TriggerReg

    PersonaRouter --> TaskQueue
    TriggerReg --> TaskQueue
    TaskQueue --> ActionHandler
    ActionHandler --> TaskExecutor

    TaskExecutor <--> SkillMemory
    TaskExecutor <--> SkillRouter
    TaskExecutor <--> PersonaMemory
    TaskExecutor <--> Ledger
    TaskExecutor <--> Recovery
    TaskExecutor <--> AiService
    TaskExecutor <--> HitlBridge
    HitlBridge --> TGPoller
    Composer <--> AiService
    AiService <--> Cloud_AI

    TaskExecutor --> Bridge
    ActionHandler --> SystemIntents
    Bridge <--> AccessService
    TaskExecutor <--> ShizukuService
    AccessService --> AndroidOS["Android OS UI & Target Apps"]
```

---

## 2. Autonomous Perception-Cognition-Action Feedback Loop

```mermaid
sequenceDiagram
    autonumber
    actor User
    participant Router as PersonaRouterService
    participant Queue as TaskQueueService
    participant TE as TaskExecutor
    participant Mem as PersonaMemoryService
    participant Nat as AgentAccessibilityService
    participant LLM as AI Provider (AiService)

    User->>Router: "Send WhatsApp to Alice confirming 4 PM"
    Router-->>Queue: Resolved Persona (Messaging Agent) + enqueue(FIFO)
    Queue->>Queue: Wait cancellable random jitter (500-2500ms)
    Queue->>Nat: Show edge-docked Stop Pill & Keep-Awake 1x1 overlay
    Queue->>TE: executeTask(goal, overridePersona)

    TE->>TE: Check SkillMemoryService (Jaccard > 0.6 & reliable)
    alt Reliable Skill Memory Match
        TE->>Nat: Replay recorded ActionSteps
    else Scoped Skill Recipe / Autonomous LLM Loop
        TE->>LLM: SkillRouterService.routeTaskWithSkills(scopedSkills)
        loop Until is_complete == true (up to maxSteps, race with Stop)
            TE->>Nat: dumpScreen() (filters ownPackageName & Stop pill)
            Nat-->>TE: Compressed UI tree + center(x,y)
            TE->>Mem: buildPromptContext(persona, goal, screenContent)
            Mem-->>TE: Bounded Facts + Matched Contact Profiles + Episodes
            TE->>LLM: sendTaskMessage(system + screen + recipe + memory)
            LLM-->>TE: Extracted/Repaired JSON {"action": ..., "final_response": ...}
            alt Step requires_confirmation
                TE->>User: Prompt Approval (UI Dialog or Telegram Inline Keyboard)
                User-->>TE: Approved
            end
            alt Action Execution
                TE->>Nat: clickByText / clickAt / typeText / swipe
            else Dynamic HITL Tool (ask_human / notify_user)
                TE->>Queue: Yield slot (waitingTasks) for ask_human & route by origin
                Queue->>TE: Re-acquire slot (_resumeQueue) with HUMAN REPLY
            else Action Failure
                TE->>TE: RecoveryEngine.diagnose() (type_text waits in place / dismiss keyboard / scroll)
            end
            TE->>TE: Cancellable adaptive delay (1.0s - 3.0s)
        end
        TE->>TE: Save SkillMemory & TaskHistoryLogger trace
        TE-->>Mem: Async non-blocking recordExecution() reflection
    end
    Queue->>Nat: Hide Stop Pill & release Keep-Awake
    TE->>User: Return final_response / result
```

---

## 3. Unified Telegram Ecosystem, Auto-Persona & Media Sharing

```mermaid
flowchart TD
    UserTG(["User on Telegram App"]) -->|"Text / Slash Cmd / Inline Button Tap"| TGApi["Telegram Bot API (getUpdates: message + callback_query)"]
    TGApi -->|"Native 24/7 Poll"| FGS["MacroForegroundService.kt"]

    FGS -->|"Stop cmd (/stop, stop, /stop all)"| FastStop["Immediate Native/Dart Stop Dispatch"]
    FGS -->|"Message / Callback"| Engine["AgentEngineManager -> TelegramService"]

    Engine -->|"Slash Command (/personas, /skills, /routines, /queue, /screenshot, /status, /history)"| CmdHandler["Telegram Ecosystem Command Handler"]
    Engine -->|"Natural Language Request"| Router["PersonaRouterService"]

    Router -->|"@Persona or Pinned Mode"| SkipConfirm["Proceed Directly"]
    Router -->|"Auto-Selected Non-Trivial Persona"| InlineKB["Send Inline Keyboard (Use Persona / Alternatives / Cancel)"]
    InlineKB -->|"2-min Timer (Cancel or Auto-Proceed)"| SkipConfirm

    SkipConfirm -->|"intent == routine"| RoutineExec["RoutineSchedulerService.triggerRoutine / toggle"]
    SkipConfirm -->|"intent == take_screenshot / send_media"| MediaExec["Accessibility Screenshot / Android MediaStore Query"]
    SkipConfirm -->|"intent == skill_or_task / direct_action"| ActionExec["ActionHandler -> TaskQueueService -> TaskExecutor"]
    SkipConfirm -->|"intent == chat"| ChatReply["AiService (Isolated _telegramConversationHistory + PersonaMemory)"]

    ActionExec -->|"requires_confirmation / ask_human"| ConfirmKB["Inline Keyboard (Approve / Reject / Choice / Cancel) or reply_to_message"]
    ActionExec -->|"Attach Screenshot Toggle / final_response"| Outbound
    MediaExec -->|"<= 50MB Check"| Outbound["Chunked sendMessage (4096 chars) + Multipart sendPhoto/sendVideo/sendDocument"]
    CmdHandler --> Outbound
    ChatReply --> Outbound
    Outbound --> TGApi --> UserTG
```

---

## 4. Scalable Multi-Trigger Routine & Screen Lifecycle

```mermaid
sequenceDiagram
    autonumber
    participant Sources as Android Triggers (AlarmManager / NotificationListener / SMS / Call / Boot)
    participant Index as TriggerIndexPrefs
    participant Bridge as MainActivity / AgentEngineManager
    participant Sched as RoutineSchedulerService & TriggerRegistry
    participant Queue as TaskQueueService
    participant TE as TaskExecutor
    participant Ledger as RoutineLedgerService
    participant Mem as PersonaMemoryService

    Sources->>Index: Event arrives (e.g., WhatsApp notification or Missed Call)
    alt No enabled routine subscribes to type/package
        Index-->>Sources: Drop natively (Zero Flutter wakeup)
    else Subscribed trigger match
        Index->>Bridge: Persist to ACK queue + Ensure headless FlutterEngine
        Bridge->>Sched: onTriggerEvent / onRoutineTriggered
        Sched->>Sched: Match enabled routines in #1..#N sequence order (filters, window, cooldown, policy)
        Sched->>Queue: Enqueue (externalTrigger / routineScheduled + priorityRank) & settle burst
        Queue->>Sched: Check isUserInteracting(30s) & activeUserPolicy
        alt User is touching screen
            alt postpone5m
                Sched->>Sources: Reschedule 5m alarm preserving triggerPayload
            else skip
                Sched-->>Sched: Log 'skipped' (neutral to failure counter)
            end
        else Ready to execute (or runImmediately)
            Sched->>Bridge: Wake screen, fullScreenIntent & MacroForegroundService execution mode
            Sched->>TE: executeAutonomousRoutine(routine, triggerType, triggerPayload)
            opt Screen was locked initially
                TE->>Bridge: Uncover lockscreen (setShowWhenLocked=false), dismissKeyguard / unlockSkill
            end
            TE->>TE: Interpolate {{trigger.*}} + inject TRIGGER EVENT context
            loop Action Loop (bounded by maxSteps & maxDuration)
                TE->>Bridge: dumpScreen()
                TE->>Mem: Screen-aware dynamic memory lookup
                TE->>Ledger: Check recent FNV-1a hashes (prevent duplicate replies)
                TE->>TE: Execute action + LLM Success Criteria Evaluator
            end
            TE->>Mem: Async recordExecution() + condensation check
            opt !Queue.isBusyBeyondCurrentTask
                Sched->>Bridge: endExecutionModeSync() + setKeepScreenOn(false) + updateStopOverlay(false)
                opt !isManual or Telegram /run or effectiveWasLocked
                    Sched->>Bridge: pressHome() (or moveTaskToBack() if Accessibility off)
                    opt effectiveWasLocked == true
                        Sched->>Bridge: lockScreen()
                    end
                end
            end
            Sched->>Bridge: Return FGS to listener mode & send Telegram activity alert
        end
    end
```

---

## 5. 3-Tier Persona Memory & LLM Skill Lifecycle

```mermaid
flowchart LR
    subgraph Authoring["AI Composer & Sandbox Workbench"]
        Prompt["Natural Language Goal"] --> Composer["LlmComposerService (Duplicate Check + Catalog Aware)"]
        Composer --> Draft["Isolated Draft (draftOfSkillId / draftOfPersonaId)"]
        Draft --> WB1["Tab 1: Diff & Audit"]
        Draft --> WB2["Tab 2: Dry-Run Simulation"]
        Draft --> WB3["Tab 3: Live Sandbox Test (Read-Only Memory)"]
        WB3 --> Promote["Promote In-Place (Saves previousVersionSnapshot) or Save as New"]
        Promote --> Rollback["1-Step Rollback Anytime"]
    end

    subgraph Memory["3-Tier Stateful Persona Memory"]
        Exec["Live Run (Chat / Task / Routine / Telegram)"] -->|"Read Query + Screen Dump"| Retrieval["Budgeted Retrieval (Zero LLM)"]
        Retrieval -->|"Inject PERSONA MEMORY"| Exec
        Exec -->|"Async Post-Run"| Reflect["Selective Reflection (Skips greetings/no-ops)"]
        Reflect --> Store["Atomic JSON (persona_memories/{personaId}.json)"]
        Store -->|"uncondensed >= threshold"| Condense["LLM Condensation (Protects isPinned) + Offline Fallback"]
        Condense --> Store
    end

    subgraph Replication["Unified Transfer Hub (privateagent_bundle_v1)"]
        Promote --> Export["Export Bundle (Canonical Order + Dependency Graph + Memory Toggle)"]
        Store --> Export
        Export --> Import["Import Review (Diffs + Skip / Clone ID Remap / Overwrite Replace or Merge)"]
    end
```

---

## 6. Unified Priority & FIFO Queue, Suspend/Yield & Multi-Surface Stop Flow

```mermaid
flowchart TD
    Triggers["Concurrent Requests (Home Chat + Telegram + Overlay + Alarms + Event Triggers)"] --> Enqueue["TaskQueueService.enqueue (max 25, 500-2500ms jitter)"]
    Enqueue -->|"Interactive (homeChat / telegram / routineManual / overlay)"| FIFOBarrier["Append strictly FIFO at tail (priorityRank = null; acts as barrier)"]
    Enqueue -->|"Automated (routineScheduled / externalTrigger)"| AutoSort["Insert sorted by (priorityRank, enqueueSeq) in automated segment behind last interactive barrier"]
    Reorder["RoutineService.reorderRoutines / save / delete / import"] -->|"reprioritizePendingRoutines()"| AutoSort
    FIFOBarrier --> Dispatch["Idle startup settling swaps in higher-priority burst arrivals before launch"]
    AutoSort --> Dispatch
    Dispatch -->|"Active Task Running"| StopUI["Show Native Edge-Docked Stop Pill (+N Badge) + Notification Emergency Stop"]
    Dispatch -->|"Active Task calls ask_human"| Yield["yieldExecutionSlotForWait -> Move to waitingTasks + Release Locks"]
    Yield -->|"Other Triggers / Chats Arrive"| Enqueue
    Yield -->|"Human Replies or Expiry Timeout"| Resume["reacquireExecutionSlotAfterWait -> _resumeQueue (Ahead of _queue)"]
    Resume --> Dispatch

    StopSignal1["Tap Stop Pill / Notification Stop / Home Stop / Telegram '/stop' or 'stop'"] --> CancelCurr["TaskQueueService.cancelCurrent()"]
    CancelCurr --> Abort["Abort Startup Jitter + Complete _cancelCompleter + Notify Stop Observers"]
    Abort --> Next["Auto-Advance to Next Task (_resumeQueue then _queue)"]

    StopSignal2["Telegram '/stop all' or 'clear queue' / Queue Tab 'Clear All'"] --> CancelAll["TaskQueueService.cancelAll()"]
    CancelAll --> Flush["Flush _queue, _resumeQueue & _waitingTasks + Abort Active Task + Hide Stop Pill"]
```

---

## 7. Agentic Human-in-the-Loop (ask_human & notify_user) Origin Routing

```mermaid
sequenceDiagram
    autonumber
    participant TE as TaskExecutor
    participant Queue as TaskQueueService
    participant InApp as InAppHitlService + HomeScreen
    participant TG as TelegramService + MacroForegroundService
    participant Nat as Native Bridge (MainActivity / Accessibility)

    Note over TE: _buildTaskSystemPrompt() injects notify_user & ask_human only if HITL channel is active
    alt notify_user (Non-Blocking)
        TE->>TE: Capture optional screenshot if HitlSettingsService.allowScreenshots
        alt Origin == homeChat or local routineManual
            TE->>InApp: sendHumanNotification() -> Chat feed + agent_hitl_channel notification
        else Origin == automated routine or Telegram
            TE->>TG: Deliver non-blocking update / screenshot to Telegram
        end
        TE->>TE: Continue loop immediately
    else ask_human (Blocking + Suspend/Yield)
        TE->>TE: Pause runStopwatch & capture pre-yield screenshot/package if In-App
        TE->>Queue: awaitWhileYieldingScreen() -> move to waitingTasks & release wake/Stop locks
        alt Origin == In-App
            Queue->>Nat: bringAppToForeground() (AgentEngineManager)
            Queue->>InApp: Show HITL Modal (Confirm / Choice / Text + Answer Later banner)
            InApp-->>Queue: Human reply (or Cancel / 5-300m Timeout)
            Queue->>Nat: launchPackage(preYieldPackage) before next screen dump
        else Origin == Automated Routine / Telegram
            Queue->>TG: Send multi-checkpoint message + inline buttons & record message_id
            TG-->>Queue: Match hitl_choice / hitl_cancel or reply_to_message.message_id
        end
        Queue->>TE: Resume via _resumeQueue -> refresh RoutineLedger & inject HUMAN REPLY
        Note over TE: sensitive: true scrubs raw OTP/secret before writing TaskHistoryLogger or PersonaMemory
    end
```

---

## 8. Dual-Channel CI/CD Build & Release Pipeline

```mermaid
flowchart LR
    DevPush["Push to develop"] -->|"Auto Beta Channel"| CI
    TagPush["Push Git Tag v* on main"] -->|"Auto Stable Channel"| CI
    Manual["Manual workflow_dispatch (beta or stable)"] --> CI

    subgraph CI["GitHub Actions Runner (ubuntu-latest)"]
        Checkout["Checkout + Setup Java 21 & Flutter Stable"]
        Tests["flutter pub get & flutter test"]
        Decode["Decode KEYSTORE_BASE64 Secret (Fail if missing)"]
        BuildUni["Build Universal APK (--flavor beta|stable --release)"]
        BuildSplit["Build Split-ABI APKs (arm64-v8a, armeabi-v7a, x86_64)"]
        Verify["apksigner verify --print-certs (Reject debug cert, assert matching SHA-256)"]
        Checksums["Generate SHA256SUMS.txt + Cleanup Keystore"]
        Publish["Upload Artifact & Publish GitHub Release / Pre-release"]
    end

    Checkout --> Tests --> Decode --> BuildUni --> BuildSplit --> Verify --> Checksums --> Publish
```

---

## 9. Unified Native Device/File Tools & Origin-Channel Media Delivery (#34)

```mermaid
flowchart TD
    Origin["Origin Channel (Telegram / In-App Chat / Overlay / Routine)"] -->|"Tag TaskOriginContext"| Exec["TaskExecutor + AgentToolRegistry"]

    Exec -->|"Files & Media (No MANAGE_EXTERNAL_STORAGE)"| Storage["NativeFileStorageHelper (agent_workspace/ + MediaStore + saf:// Trees)"]
    Exec -->|"Hardware & Sensors"| Camera["NativeCameraHelper (Camera2 AE/AF) & NativeHardwareHelper (Mic/Torch/GPS/Clipboard/DND)"]
    Exec -->|"Personal Info & OS"| Comms["AgentNotificationListener (50-item Buffer), NativeCommsQuery (SMS/CallLog), Contacts & Shizuku"]

    Camera -->|"path: latest_capture"| Deliver{"deliver_media Decision"}
    Deliver -->|"Generic 'share/send with me'"| OriginCheck{"Origin Channel"}
    OriginCheck -->|"Telegram / Automated Routine"| TGUpload["TelegramService Multipart (sendPhoto / sendAudio / sendVideo / sendDocument)"]
    OriginCheck -->|"In-App Chat / Overlay"| AppCard["TaskAttachment -> MessageBubble Preview + Open / Share Buttons"]

    Deliver -->|"Explicit app/recipient (e.g. WhatsApp Alice)"| UIApp["Open External App via UI Automation / Share Intent"]
```
