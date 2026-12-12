# PrivateAgent Knowledge Base

Welcome to the **PrivateAgent** Knowledge Base. This documentation serves as the single source of truth for the project's architecture, codebase structure, automation engine, native Android bridges, and release workflows.

---

## 📚 Knowledge Base Index

1. **[Master Technical Knowledge Base](docs/KNOWLEDGE_BASE.md)**
   - System Overview & Core Philosophy
   - Complete File-by-File Inventory (`lib/`, `android/`, `local_plugins/`, `test/`)
   - Subsystem Deep-Dives (Accessibility, Headless Engine & Routine Closure, LLM JSON Repair, Skill Memory, Recovery Engine, LLM Composer & Evaluation Workbench, Auto-Select Persona Routing, 3-Tier Persona Memory, Multi-Trigger Routines & Global Priority Sequencing, Barrier-Safe Priority/FIFO Queue with HITL Suspend/Yield & Floating Stop Pill, Agentic HITL Channels, Telegram Ecosystem, Transfer Hub, Dual-Channel Signing, Unified Native Phone/Hardware/Scoped File Tools & Origin-Channel Delivery)
   - Native `MethodChannel` & `EventChannel` Reference
   - On-Device Storage Locations & File Formats
2. **[Architecture & Workflow Diagrams](docs/ARCHITECTURE_DIAGRAMS.md)**
   - High-Level System Architecture
   - Autonomous Perception-Cognition-Action Feedback Loop
   - Unified Telegram Ecosystem, Auto-Persona & Media Sharing Workflow
   - Scalable Multi-Trigger Routine & Lockscreen Lifecycle
   - 3-Tier Persona Memory Retrieval, Reflection & Condensation Pipeline
   - LLM Skill/Persona Composer, Draft Lifecycle & Evaluation Workbench
   - Unified Priority & FIFO Queue, Suspend/Yield & Multi-Surface Stop Flow
   - Agentic Human-in-the-Loop (`ask_human` & `notify_user`) Origin-Aware Routing Flow
   - Dual-Channel CI/CD Build & Signing Pipeline
   - Native Device/File Tools (`AgentToolRegistry`) & Origin-Channel Media Delivery (#34)
3. **[CI/CD & Dual-Channel Release Guide](docs/CI_CD_RELEASE_GUIDE.md)**
   - Dual-Channel Product Flavors (`stable` vs `beta`) & Side-by-Side Coexistence
   - Automatic & Manual (`workflow_dispatch`) Build Triggers
   - Persistent Release Keystore Signing (`KEYSTORE_BASE64`, `apksigner` verification, `android/key.properties`)
   - End-User Upgrade Rules (Split-ABI vs Universal `versionCode`)
4. **Feature Design & Architecture Specifications**
   - [Autonomous Routines & Background Scheduler (#1)](docs/AUTONOMOUS_ROUTINES_PLAN.md)
   - [3-Tier Persona Memory & State Replication (#11)](docs/PERSONA_MEMORY_PLAN.md)
   - [Unified Auto-Persona Routing & Telegram Ecosystem (#6)](docs/TELEGRAM_ECOSYSTEM_PLAN.md)
   - [Task Cancellation & Serialized FIFO Queue (#10)](docs/ISSUE_10_STOP_AND_QUEUE_PLAN.md)
   - [Scalable Event-Driven & Multi-Trigger Routine System (#14)](docs/ISSUE_14_SCALABLE_TRIGGERS_PLAN.md)
   - [Unified Native Phone, Hardware & Scoped File System Tools + Origin Delivery (#34)](docs/ISSUE_34_DEVICE_TOOLS_AND_DELIVERY_PLAN.md)

---

## ⚡ Quick Architecture Overview

```
 ┌──────────────────────────┐    ┌──────────────────────────┐    ┌──────────────────────────┐
 │  App UI / Voice / Overlay│    │ 24/7 Telegram Poller     │    │ Native Event Listeners & │
 │  (HomeScreen / Overlay)  │    │ (MacroForegroundService) │    │ Exact Alarms (Kotlin)    │
 └────────────┬─────────────┘    └────────────┬─────────────┘    └────────────┬─────────────┘
              │                               │                               │
              │                               ▼                               ▼
              │                  ┌─────────────────────────────────────────────────────────┐
              │                  │ AgentEngineManager (Persistent Cached FlutterEngine)    │
              │                  │ + AgentRuntimeService + TriggerRegistry + RoutineSched. │
              │                  └────────────────────────┬────────────────────────────────┘
              │                                           │
              ▼                                           ▼
 ┌──────────────────────────┐               ┌──────────────────────────────────────────────┐
 │ PersonaRouterService     │──────────────▶│ TaskQueueService (Priority+FIFO+SuspendPool) │
 │ (Auto / Pin / @Override) │               │ + Multi-Surface Stop (Pill / Notif / /stop)  │
 └──────────────────────────┘               └─────────────────────┬────────────────────────┘
                                                                  │
                    ┌─────────────────────────────────────────────┼───────────────────────┐
                    ▼                                             ▼                       ▼
     ┌────────────────────────────┐               ┌──────────────────────────┐   ┌────────────────┐
     │ SkillMemory & SkillRouter  │               │      TaskExecutor        │   │ PersonaMemory  │
     │ (Jaccard Replay & Recipes) │◀─────────────▶│ (Loop + Evaluator +      │◀─▶│ (3-Tier Facts, │
     └────────────────────────────┘               │  HITL + Run Ledger)      │   │  Contacts/Logs)│
                                                  └─────────────┬────────────┘   └────────────────┘
                                                                │
                              ┌─────────────────────────────────┼─────────────────────────┐
                              ▼                                 ▼                         ▼
                ┌───────────────────────────┐    ┌──────────────────────────┐ ┌───────────────────────────┐
                │ Screen & Native Tooling   │    │ HITL & Media Delivery    │ │ Native Execution Engine   │
                │ - AccessibilityNodeTree   │    │ - InAppHitl / MsgBubble  │ │ - Accessibility Gestures  │
                │ - Screen Compressor       │    │ - Telegram (Photo/Audio) │ │ - Floating Stop Pill      │
                │ - AiService (JSON Repair) │    │ - Origin TaskAttachment  │ │ - Keep-Awake, Home & Lock │
                │ - AgentToolRegistry/SAF   │    └──────────────────────────┘ │ - Camera2/HW/Comms/Shizuku│
                └───────────────────────────┘                                 └───────────────────────────┘
```

---

## 🛠 Project Structure at a Glance

```
private-ai-agent/
├── .github/workflows/
│   └── android-release.yml                  # Dual-channel (beta/stable) build, test, sign & release CI
├── android/
│   └── app/
│       ├── build.gradle.kts                 # Flavors (stable/beta), persistent release signing, minSdk 26
│       └── src/
│           ├── beta/res/mipmap-*/           # Beta channel launcher icons ("BETA" badge)
│           └── main/
│               ├── AndroidManifest.xml      # Permissions, receivers, NotificationListener, FGS, Accessibility
│               ├── kotlin/com/orailnoor/privateagent/
│               │   ├── AgentAccessibilityService.kt       # UI tree dump, gestures, keep-awake & Stop pill
│               │   ├── AgentEngineManager.kt              # Single persistent cached FlutterEngine + BAL foreground launch
│               │   ├── AgentNotificationListenerService.kt# Trigger listener + 50-item ring buffer
│               │   ├── BootReceiver.kt                    # Boot/update service restore + boot_completed triggers
│               │   ├── CallTriggerReceiver.kt             # PHONE_STATE ringing / missed_call coalescing receiver
│               │   ├── MacroAlarmScheduler.kt             # AlarmManager exact/inexact scheduler with jitter
│               │   ├── MacroForegroundService.kt          # 24/7 Telegram poller, WakeLocks, sync stop cleanup
│               │   ├── MacroWakeReceiver.kt               # Alarm/event wakeups, user gating & stop intents
│               │   ├── MainActivity.kt                    # Accessibility & device_tools MethodChannels, ACK queues
│               │   ├── NativeCameraHelper.kt              # Camera2 still capture helper (AE/AF, flash, lens)
│               │   ├── NativeCommsQueryHelper.kt          # Read SMS & Call Log queries with Contact resolution
│               │   ├── NativeFileStorageHelper.kt         # Scoped Storage (workspace, MediaStore, SAF) + FileProvider
│               │   ├── NativeHardwareHelper.kt            # Audio clip recorder, torch, GPS/Geocoder, clipboard, DND
│               │   ├── SmsTriggerReceiver.kt              # Multi-part SMS PDU receiver + Contact lookup
│               │   ├── TriggerIndexPrefs.kt               # Native pre-filter cache of active routine triggers
│               │   └── Test.kt                            # Accessibility IME action probe
│               └── res/xml/
│                   ├── accessibility_service_config.xml
│                   └── file_paths.xml                     # FileProvider paths (no MANAGE_EXTERNAL_STORAGE)
├── docs/
│   ├── KNOWLEDGE_BASE.md                    # Deep-dive technical manual & API reference
│   ├── ARCHITECTURE_DIAGRAMS.md             # Mermaid architecture & sequence diagrams
│   ├── CI_CD_RELEASE_GUIDE.md               # Release channels, keystore signing & upgrade guide
│   ├── AUTONOMOUS_ROUTINES_PLAN.md          # Issue #1 specification
│   ├── PERSONA_MEMORY_PLAN.md               # Issue #11 specification
│   ├── TELEGRAM_ECOSYSTEM_PLAN.md           # Issue #6 specification
│   ├── ISSUE_10_STOP_AND_QUEUE_PLAN.md      # Issue #10 specification
│   ├── ISSUE_14_SCALABLE_TRIGGERS_PLAN.md   # Issue #14 specification
│   └── ISSUE_34_DEVICE_TOOLS_AND_DELIVERY_PLAN.md # Issue #34 specification
├── lib/
│   ├── main.dart                            # App & overlay entrypoints, theme & AgentRuntimeService boot
│   ├── overlay_main.dart                    # Floating overlay isolate UI & task runner
│   ├── config/
│   │   ├── feature_flags.dart               # Compile-time toggles (floatingOverlayEnabled)
│   │   └── flavor_config.dart               # Runtime stable/beta package & label resolution
│   ├── models/                              # 12 data models (Actions, Tools/Origin, Personas, Skills, HITL, Memory, Triggers, Bundles)
│   ├── screens/                             # 12 UI screens (Home, Onboarding, Settings + SAF, About, Hub, Studios, Workbench, etc.)
│   ├── services/                            # 37 services (AI, AgentToolRegistry, DeviceTools, HardwareSettings, Queue, HITL, Memory, Telegram, etc.)
│   ├── utils/
│   │   └── json_helpers.dart                # Defensive type coercion for LLM/persisted JSON
│   └── widgets/
│       ├── ai_composer_sheet.dart           # Conversational LLM Skill/Persona Composer modal
│       ├── compact_hub_ui.dart              # Responsive compact cards, steppers, pills & action footers
│       └── message_bubble.dart              # Markdown chat bubbles with persona badge & media attachments
├── local_plugins/                           # Vendored flutter_overlay_window & agent_native scaffold
├── test/                                    # 14 unit & widget test suites (169 tests)
└── pubspec.yaml                             # App version (1.1.0+2033), Dart SDK ^3.10.3 & dependencies
```

---

## 🚀 Quick Release Cheatsheet

### Beta Pre-release (Automatic on `develop`)
Push or merge to `develop` to trigger `.github/workflows/android-release.yml` automatically:
- Builds the `beta` flavor (`com.orailnoor.privateagent.beta` / **PrivateAgent Beta**)
- Tags & publishes a GitHub Pre-release (`v<base>-beta.<run_number>`) with signed universal + split-ABI APKs and `SHA256SUMS.txt`.

### Stable Production Release (Tag on `main`)
```bash
# 1. Update version in pubspec.yaml (e.g. 1.0.8+2033)
git commit -am "chore: bump version to v1.0.8"
git push origin main

# 2. Push release tag
git tag v1.0.8
git push origin v1.0.8
```
*Signs and publishes `app-stable-universal-release.apk`, split-ABI APKs (`arm64-v8a`, `armeabi-v7a`, `x86_64`), and `SHA256SUMS.txt` after running `flutter test` and verifying all APK signing certificates with `apksigner`.*
