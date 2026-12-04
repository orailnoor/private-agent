# GitHub Issue #14 Architecture & Implementation Plan: Scalable Event-Driven & Multi-Trigger Routine System

## Summary
Upgrade PrivateAgent's autonomous routine system from single time-only schedules (`RoutineSchedule`) to a **scalable, declarative, multi-trigger architecture** supporting event-driven triggers alongside scheduled alarms:

- **v1 Built-in Trigger Types:** `time_interval`, `time_daily`, `new_notification`, `boot_completed`, `incoming_call`, and `new_sms`.
- **Extensibility:** A declarative `TriggerRegistry` (`TriggerDescriptor` metadata, form schemas, payload schemas, permission requirements, and matchers) paired with a unified native-to-Dart `onTriggerEvent(triggerType, payload)` bridge so future triggers (battery, Wi-Fi/Bluetooth, charging, app launch, webhook) plug in cleanly without modifying queue, scheduler, or executor core plumbing.
- **Reliability & Safety:** Native trigger pre-filtering (`TriggerIndexPrefs`), noise/session deduplication, per-trigger `cooldownSeconds`, configurable `queuePolicy` (`skipIfQueuedOrRunning` | `allowStack` | `replacePending`), configurable `activeUserPolicy` (`postpone5m` preserving payload | `skip` | `runImmediately`), lazy permission prompts, and prompt-level `TRIGGER EVENT` injection + `{{trigger.*}}` templating.

---

## Architecture Flow

```mermaid
flowchart TD
    subgraph NativeAndroid["Native Android Event Sources"]
        N1["MacroAlarmScheduler (time_interval / time_daily / boot delay)"]
        N2["AgentNotificationListenerService (new_notification)"]
        N3["BootReceiver (BOOT_COMPLETED / QUICKBOOT_POWERON)"]
        N4["CallTriggerReceiver (PHONE_STATE: missed_call / ringing)"]
        N5["SmsTriggerReceiver (SMS_RECEIVED)"]
    end

    N1 --> Filter["TriggerIndexPrefs Pre-Filter & Noise/Session Dedupe"]
    N2 --> Filter
    N3 --> Filter
    N4 --> Filter
    N5 --> Filter

    Filter -->|"Matches active trigger index"| Bridge["MainActivity.dispatchTriggerEvent + Persisted Queue"]
    Bridge -->|"Ensure headless FlutterEngine"| Engine["AgentEngineManager"]
    Engine -->|"onTriggerEvent (ACK)"| Sched["RoutineSchedulerService"]

    subgraph DartCore["Dart Trigger & Execution Pipeline"]
        Sched --> Reg["TriggerRegistry.matches + Active Window + Cooldown"]
        Reg --> Policy["Queue Policy + activeUserPolicy Gate"]
        Policy -->|"externalTrigger / routineScheduled"| Queue["TaskQueueService (FIFO Serialized Queue)"]
        Queue --> Exec["TaskExecutor.executeAutonomousRoutine"]
        Exec --> Prompt["TRIGGER EVENT Block + {{trigger.*}} Interpolation"]
        Exec --> Audit["RoutineLedgerService + TaskHistoryLogger + TelegramService"]
    end
```

---

## Resolved Design Decisions

1. **Multi-Trigger Routine Model & Migration (`lib/models/routine_trigger.dart`, `lib/models/autonomous_routine.dart`)**
   - Each `AutonomousRoutine` holds `List<RoutineTrigger> triggers` (OR matching) plus `RoutineActiveUserPolicy activeUserPolicy`.
   - `AutonomousRoutine.fromJson` transparently migrates legacy `'schedule'` objects into `time_interval` / `time_daily` triggers, preserving backward compatibility with saved routines and `TransferBundle` (`privateagent_bundle_v1`).

2. **Declarative Registry & Template Engine (`lib/services/trigger_registry.dart`)**
   - Central `TriggerRegistry` maps each `typeId` to a `TriggerDescriptor` specifying UI `configFields`, documented `payloadFields`, `requiredPermissions`/`optionalPermissions`, filter `matcher`, and `summaryFormatter`.
   - Supports `{{trigger.<key>}}` template interpolation (with empty-string fallback for missing keys) and bounded `TRIGGER EVENT` prompt context generation.

3. **Native Listeners, Pre-Filtering & Persisted Queues (`android/app/src/main/`)**
   - `TriggerIndexPrefs.kt` caches active event types, notification package allowlists, boot triggers, and per-routine `activeUserPolicy` so native listeners avoid waking the Flutter engine when no routine subscribes to an event.
   - `AgentNotificationListenerService.kt` (`NotificationListenerService`) captures full notification metadata while ignoring own-package, ongoing, group-summary, and 2s burst hash duplicates.
   - `SmsTriggerReceiver.kt` (`RECEIVE_SMS`) concatenates multi-part SMS PDUs per sender and resolves contact names via `ContactsContract.PhoneLookup`.
   - `CallTriggerReceiver.kt` (`READ_PHONE_STATE` + optional lazy `READ_CALL_LOG`) coalesces Android 9+ paired `RINGING` broadcasts and detects both `ringing` and `missed_call` (`RINGING -> IDLE` without `OFFHOOK`), degrading gracefully when `READ_CALL_LOG` is denied.
   - `BootReceiver.kt` restores background listener/schedules on reboot and app replacement, while firing `boot_completed` triggers **only** on real device boot (`BOOT_COMPLETED` / `QUICKBOOT_POWERON`) with a configurable settle delay (default `30s`).
   - `MainActivity.kt` persists `pending_trigger_events` and payload-carrying `pending_routine_queue` across cold starts with ACK removal.

4. **Scheduler, Queue & Execution Integration**
   - `TaskQueueService.cancelQueuedTasksForRoutine` enables `TriggerQueuePolicy.replacePending` without interrupting an active run.
   - `RoutineService.recordRunResult` treats `'postponed'` and `'skipped'` neutrally so active-user gating never trips `pauseOnConsecutiveFailures`.
   - `TaskExecutor.executeAutonomousRoutine`, `RoutineLedgerService`, `TaskHistoryLogger`, `TelegramService`, and `TransferBundleService` all receive and surface trigger metadata and summaries.

5. **UI, Lazy Permissions & Dry-Run Simulator**
   - `RoutineEditorScreen` provides a dynamic multi-trigger builder, installed-app multi-picker, inline lazy permission chips, `activeUserPolicy` selector, event starter templates, bidirectional JSON sync, and a Dry-Run **Trigger Simulator** sheet.
   - `SkillsPersonasScreen`, `HomeScreen`, `SettingsScreen`, `OnboardingScreen`, and `TransferHubScreen` expose trigger chips and optional trigger permissions cleanly.

---

## Target Files
- `lib/models/routine_trigger.dart` (new)
- `lib/models/autonomous_routine.dart`
- `lib/services/trigger_registry.dart` (new)
- `lib/services/routine_service.dart`
- `lib/services/task_queue_service.dart`
- `lib/services/routine_scheduler_service.dart`
- `lib/services/agent_runtime_service.dart`
- `lib/services/screen_automation_service.dart`
- `lib/services/task_executor.dart`
- `lib/services/telegram_service.dart`
- `lib/services/transfer_bundle_service.dart`
- `lib/screens/routine_editor_screen.dart`
- `lib/screens/skills_personas_screen.dart`
- `lib/screens/home_screen.dart`
- `lib/screens/settings_screen.dart`
- `lib/screens/onboarding_screen.dart`
- `lib/screens/transfer_hub_screen.dart`
- `android/app/src/main/AndroidManifest.xml`
- `android/app/src/main/kotlin/com/orailnoor/privateagent/TriggerIndexPrefs.kt` (new)
- `android/app/src/main/kotlin/com/orailnoor/privateagent/AgentNotificationListenerService.kt` (new)
- `android/app/src/main/kotlin/com/orailnoor/privateagent/SmsTriggerReceiver.kt` (new)
- `android/app/src/main/kotlin/com/orailnoor/privateagent/CallTriggerReceiver.kt` (new)
- `android/app/src/main/kotlin/com/orailnoor/privateagent/BootReceiver.kt`
- `android/app/src/main/kotlin/com/orailnoor/privateagent/MacroAlarmScheduler.kt`
- `android/app/src/main/kotlin/com/orailnoor/privateagent/MacroWakeReceiver.kt`
- `android/app/src/main/kotlin/com/orailnoor/privateagent/MainActivity.kt`
- `test/routine_triggers_test.dart` (new)
- `test/autonomous_routines_test.dart`
- `test/task_queue_and_stop_test.dart`
