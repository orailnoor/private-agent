# GitHub Issue #10 Architecture & Refinement Plan: Task Cancellation & Serialized Execution Queue

## Summary
Ensure users can immediately stop an active automation task from **anywhere on screen** (over any app) or via **Telegram** (slash commands and natural language), while strictly serializing all automated and interactive UI-control tasks through a **unified FIFO execution queue with randomized startup jitter**.

---

## Resolved Design Decisions

1. **On-Screen Floating Stop Control (`AgentAccessibilityService` Native Overlay)**
   - Render a compact, draggable, high-contrast **`⏹ Stop`** pill (with optional `+N` queued count badge) via Android `WindowManager` (`TYPE_ACCESSIBILITY_OVERLAY` + `FLAG_NOT_FOCUSABLE` + `FLAG_LAYOUT_IN_SCREEN`) inside `AgentAccessibilityService`.
   - Zero additional `SYSTEM_ALERT_WINDOW` permission required whenever Accessibility Service is active.
   - `AgentAccessibilityService.dumpScreen()` and `getCurrentPackage()` filter out `ownPackageName` and non-application windows, so the AI never sees or taps its own Stop pill.
   - Visible automatically whenever `hasKeepAwakeOwners()` / active UI execution is running, and removed cleanly on stop, completion, lock, or service destroy.

2. **Stop Behavior & Queue Semantics**
   - Tapping the floating Stop pill, tapping Notification **Emergency Stop**, tapping HomeScreen **Stop**, or sending Telegram `/stop` / natural-language stop **halts ONLY the active task** and immediately advances to the next task in the queue.
   - An explicit `/stop all` (Telegram) / **Clear Queue** action (UI & `/queue` inline keyboard) stops the active task and flushes all pending queued items.
   - `TaskExecutor` uses cancellable delays (`_cancellableDelay`) in addition to AI-call cancellation races so sleeps, swipe pauses, and step waits abort immediately upon cancellation.

3. **Unified Serialized FIFO Execution Queue (`TaskQueueService`)**
   - Single global FIFO queue covering **all UI-control task sources**:
     - Scheduled `AutonomousRoutine` alarms (and extensible `triggerType` / `triggerPayload` metadata for future event triggers in Issue #14).
     - Manual routine triggers (`SkillsPersonasScreen`, `/run`).
     - Telegram ad-hoc tasks (`TelegramService`).
     - In-app `HomeScreen` Agent tasks and Floating `OverlayApp` tasks.
   - **Allow duplicate routine triggers to stack FIFO** (bounded by safety max queue capacity of 25 items).
   - **Randomized Startup Delay (All Tasks)**:
     - Every queued task waits a bounded random jitter (`500–2500ms` by default, cancellable mid-wait) before acquiring the execution lock so simultaneous triggers / alarms cannot collide on shared locks.
   - **Android Alarm Collision Avoidance**:
     - `MacroAlarmScheduler.scheduleRoutineAlarm` adds a bounded random jitter (`0–3000ms`) on scheduled alarms so identical schedule boundaries stagger naturally.
   - **Lockscreen & WakeLock Continuity**:
     - Re-locking/returning home after a background routine defers if another task is queued immediately behind it (`!TaskQueueService().hasQueuedTasks`).

4. **Telegram Stop & Queue UX (`MacroForegroundService.kt`, `TelegramService.dart`)**
   - Recognize natural-language stop requests (`"stop"`, `"stop task"`, `"stop current task"`, `"cancel"`, `"cancel task"`, `"abort"`, `"abort task"`) in addition to `/stop` — bypassing queue/busy checks cleanly.
   - Report stopped task name and whether the next queued item is starting automatically.
   - Add `/stop all` (and `"stop all"` / `"clear queue"`) and `/queue` (view active & queued tasks with inline **Stop Current** / **Clear Queue** buttons).
   - Incoming Telegram tasks while another task is running queue cleanly with position confirmation instead of being dropped.

---

## Target Files
- `lib/services/task_queue_service.dart` (new)
- `lib/services/task_executor.dart`
- `lib/services/routine_scheduler_service.dart`
- `lib/services/action_handler.dart`
- `lib/services/telegram_service.dart`
- `lib/services/screen_automation_service.dart`
- `lib/screens/home_screen.dart`
- `lib/overlay_main.dart`
- `android/app/src/main/kotlin/com/orailnoor/privateagent/AgentAccessibilityService.kt`
- `android/app/src/main/kotlin/com/orailnoor/privateagent/MacroAlarmScheduler.kt`
- `android/app/src/main/kotlin/com/orailnoor/privateagent/MacroForegroundService.kt`
- `android/app/src/main/kotlin/com/orailnoor/privateagent/MacroWakeReceiver.kt`
- `android/app/src/main/kotlin/com/orailnoor/privateagent/MainActivity.kt`
- `test/task_queue_and_stop_test.dart` (new)
