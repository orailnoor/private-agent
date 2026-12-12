import 'dart:async';
import 'dart:developer' as developer;
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'screen_automation_service.dart';

enum QueuedTaskSource {
  routineScheduled,
  routineManual,
  telegram,
  homeChat,
  overlay,
  externalTrigger,
}

extension QueuedTaskSourceX on QueuedTaskSource {
  /// True only for background/autonomous routine triggers (`routineScheduled`,
  /// `externalTrigger`). Interactive tasks (`homeChat`, `telegram`,
  /// `routineManual`, `overlay`) are strictly FIFO and act as queue barriers.
  bool get isAutomatedRoutine =>
      this == QueuedTaskSource.routineScheduled ||
      this == QueuedTaskSource.externalTrigger;
}

class QueuedTaskInfo {
  final String id;
  final String title;
  final QueuedTaskSource source;
  final String? routineId;

  /// 0-based global routine priority index (`0` = `#1`, highest) for
  /// automated routine triggers; `null` for interactive or unranked tasks.
  final int? priorityRank;
  final String triggerType;
  final Map<String, dynamic>? triggerPayload;
  final DateTime enqueuedAt;
  final DateTime? startedAt;
  final String? waitingReason;
  final String? checkpointId;
  final DateTime? waitingSince;
  final DateTime? expiresAt;
  final String? hitlQuestion;
  final String? hitlOrigin;

  const QueuedTaskInfo({
    required this.id,
    required this.title,
    required this.source,
    this.routineId,
    this.priorityRank,
    required this.triggerType,
    this.triggerPayload,
    required this.enqueuedAt,
    this.startedAt,
    this.waitingReason,
    this.checkpointId,
    this.waitingSince,
    this.expiresAt,
    this.hitlQuestion,
    this.hitlOrigin,
  });

  bool get isWaiting => waitingSince != null || waitingReason != null;

  QueuedTaskInfo copyWith({
    int? priorityRank,
    bool clearPriorityRank = false,
    DateTime? startedAt,
    bool clearStartedAt = false,
    String? waitingReason,
    String? checkpointId,
    DateTime? waitingSince,
    DateTime? expiresAt,
    String? hitlQuestion,
    String? hitlOrigin,
    bool clearWaiting = false,
  }) {
    return QueuedTaskInfo(
      id: id,
      title: title,
      source: source,
      routineId: routineId,
      priorityRank:
          clearPriorityRank ? null : (priorityRank ?? this.priorityRank),
      triggerType: triggerType,
      triggerPayload: triggerPayload,
      enqueuedAt: enqueuedAt,
      startedAt: clearStartedAt ? null : (startedAt ?? this.startedAt),
      waitingReason:
          clearWaiting ? null : (waitingReason ?? this.waitingReason),
      checkpointId: clearWaiting ? null : (checkpointId ?? this.checkpointId),
      waitingSince: clearWaiting ? null : (waitingSince ?? this.waitingSince),
      expiresAt: clearWaiting ? null : (expiresAt ?? this.expiresAt),
      hitlQuestion: clearWaiting ? null : (hitlQuestion ?? this.hitlQuestion),
      hitlOrigin: clearWaiting ? null : (hitlOrigin ?? this.hitlOrigin),
    );
  }
}

class TaskQueueSnapshot {
  final QueuedTaskInfo? activeTask;
  final List<QueuedTaskInfo> queuedTasks;
  final List<QueuedTaskInfo> waitingTasks;

  const TaskQueueSnapshot({
    this.activeTask,
    this.queuedTasks = const [],
    this.waitingTasks = const [],
  });

  /// True when an execution slot or pending queue item holds the screen.
  bool get isBusy => activeTask != null || queuedTasks.isNotEmpty;
  bool get hasWaitingTasks => waitingTasks.isNotEmpty;
  bool get hasAnyTasks => isBusy || waitingTasks.isNotEmpty;
  int get queuedCount => queuedTasks.length;
  int get waitingCount => waitingTasks.length;
  int get totalCount =>
      (activeTask != null ? 1 : 0) + queuedTasks.length + waitingTasks.length;
}

class TaskQueueCancelResult {
  final String? stoppedTitle;
  final int clearedQueuedCount;
  final int remainingQueuedCount;
  final String? nextTaskTitle;
  final int clearedWaitingCount;

  const TaskQueueCancelResult({
    this.stoppedTitle,
    this.clearedQueuedCount = 0,
    this.remainingQueuedCount = 0,
    this.nextTaskTitle,
    this.clearedWaitingCount = 0,
  });
}

class _QueuedTaskEntry {
  final QueuedTaskInfo info;
  final Future<String> Function() execute;
  final VoidCallback? onCancel;
  final Completer<String> completer;
  final int enqueueSeq;

  _QueuedTaskEntry({
    required this.info,
    required this.execute,
    this.onCancel,
    required this.completer,
    required this.enqueueSeq,
  });

  _QueuedTaskEntry withInfo(
    QueuedTaskInfo newInfo, {
    VoidCallback? onCancelOverride,
  }) {
    return _QueuedTaskEntry(
      info: newInfo,
      execute: execute,
      onCancel: onCancelOverride ?? onCancel,
      completer: completer,
      enqueueSeq: enqueueSeq,
    );
  }
}

class _ResumeWaiter {
  final _QueuedTaskEntry entry;
  final Completer<bool> grantCompleter;

  _ResumeWaiter({
    required this.entry,
    required this.grantCompleter,
  });
}

/// Global serialized FIFO execution queue for all UI-automation tasks and routines.
///
/// Guarantees only one task automates the screen at a time across HomeScreen,
/// Telegram, Floating Overlay, scheduled alarms, and future event triggers (#14),
/// with randomized startup jitter before acquiring the execution slot and
/// Suspend & Yield support for long-running HITL waits (#28).
class TaskQueueService {
  static final TaskQueueService _instance = TaskQueueService._internal();
  factory TaskQueueService() => _instance;
  TaskQueueService._internal();

  static const int maxQueueSize = 25;
  static const int defaultMinJitterMs = 500;
  static const int defaultMaxJitterMs = 2500;
  static const int _unrankedPriority = 1 << 30;
  static const Object _activeTaskZoneKey = #privateAgentTaskQueueActiveId;

  final Random _random = Random();
  final List<_QueuedTaskEntry> _queue = [];
  final List<_ResumeWaiter> _resumeQueue = [];
  final Map<String, _QueuedTaskEntry> _waitingTasks = {};
  final ValueNotifier<TaskQueueSnapshot> snapshotNotifier = ValueNotifier(
    const TaskQueueSnapshot(),
  );

  bool _isProcessing = false;
  int _processLoopGen = 0;
  _QueuedTaskEntry? _activeTask;
  bool _activeCancelled = false;
  Completer<void>? _activeStartupCancelCompleter;
  Completer<void>? _activeSlotCompleter;
  int _sequence = 0;
  int _enqueueOrderSeq = 0;

  final List<void Function(bool clearQueue)> _stopObservers = [];
  bool _notifyingStopObservers = false;

  Duration Function()? _startupDelayGeneratorForTest;
  Future<void> Function(bool visible, String? label, int queuedCount)?
      _stopOverlaySyncForTest;

  String? get currentTaskId => Zone.current[_activeTaskZoneKey] as String?;
  bool get isBusy =>
      _isProcessing ||
      _activeTask != null ||
      _queue.isNotEmpty ||
      _resumeQueue.isNotEmpty;

  /// True when another task or resumed waiter is queued behind the active slot,
  /// or when a task outside the current zone holds the queue.
  bool get isBusyBeyondCurrentTask {
    if (_queue.isNotEmpty || _resumeQueue.isNotEmpty) return true;
    final currentId = currentTaskId;
    if (currentId != null && _activeTask?.info.id == currentId) {
      return false;
    }
    return isBusy;
  }

  bool get hasQueuedTasks => _queue.isNotEmpty || _resumeQueue.isNotEmpty;
  bool get hasWaitingTasks => _waitingTasks.isNotEmpty;
  bool get hasAnyTasks => isBusy || _waitingTasks.isNotEmpty;
  QueuedTaskInfo? get activeTask => _activeTask?.info;
  List<QueuedTaskInfo> get queuedTasks => List.unmodifiable([
        ..._resumeQueue.map((w) => w.entry.info),
        ..._queue.map((e) => e.info),
      ]);
  List<QueuedTaskInfo> get waitingTasks =>
      List.unmodifiable(_waitingTasks.values.map((e) => e.info));
  int get queuedCount => _queue.length + _resumeQueue.length;
  int get waitingCount => _waitingTasks.length;

  /// Registers a listener invoked whenever global Stop or Stop All is requested,
  /// including pre-queue stages before a task acquires the queue slot.
  /// Returns a disposer callback that removes this observer.
  VoidCallback addStopObserver(void Function(bool clearQueue) listener) {
    if (!_stopObservers.contains(listener)) {
      _stopObservers.add(listener);
    }
    return () => _stopObservers.remove(listener);
  }

  @visibleForTesting
  void configureForTest({
    Duration Function()? startupDelayGenerator,
    Future<void> Function(bool visible, String? label, int queuedCount)?
        stopOverlaySync,
  }) {
    _queue.clear();
    _resumeQueue.clear();
    _waitingTasks.clear();
    _activeTask = null;
    _activeCancelled = false;
    _isProcessing = false;
    _activeStartupCancelCompleter = null;
    _activeSlotCompleter = null;
    _enqueueOrderSeq = 0;
    _stopObservers.clear();
    _notifyingStopObservers = false;
    _startupDelayGeneratorForTest = startupDelayGenerator;
    _stopOverlaySyncForTest = stopOverlaySync;
    snapshotNotifier.value = const TaskQueueSnapshot();
  }

  /// Computes the default bounded random startup delay (`500..2500ms`) so
  /// near-simultaneous triggers never collide when claiming shared execution locks.
  Duration defaultRandomStartupDelay() {
    final span = defaultMaxJitterMs - defaultMinJitterMs + 1;
    return Duration(milliseconds: defaultMinJitterMs + _random.nextInt(span));
  }

  static int _compareAutomatedEntries(_QueuedTaskEntry a, _QueuedTaskEntry b) {
    final aRank = a.info.priorityRank ?? _unrankedPriority;
    final bRank = b.info.priorityRank ?? _unrankedPriority;
    final rankCmp = aRank.compareTo(bRank);
    if (rankCmp != 0) return rankCmp;
    return a.enqueueSeq.compareTo(b.enqueueSeq);
  }

  /// Inserts [entry] into [_queue] while enforcing interactive-task barriers:
  /// - Interactive tasks (`homeChat`, `telegram`, `routineManual`, `overlay`)
  ///   always append strictly FIFO at the tail.
  /// - Automated routines (`routineScheduled`, `externalTrigger`) sort by
  ///   `(priorityRank, enqueueSeq)` within the automated segment bounded by
  ///   any surrounding interactive barriers.
  int _insertQueueEntry(_QueuedTaskEntry entry) {
    if (!entry.info.source.isAutomatedRoutine) {
      _queue.add(entry);
      return _queue.length - 1;
    }

    int segmentEnd = _queue.length;
    for (int i = 0; i < _queue.length; i++) {
      final candidate = _queue[i];
      if (!candidate.info.source.isAutomatedRoutine &&
          candidate.enqueueSeq > entry.enqueueSeq) {
        segmentEnd = i;
        break;
      }
    }

    int segmentStart = 0;
    for (int i = segmentEnd - 1; i >= 0; i--) {
      if (!_queue[i].info.source.isAutomatedRoutine) {
        segmentStart = i + 1;
        break;
      }
    }

    for (int i = segmentStart; i < segmentEnd; i++) {
      if (_compareAutomatedEntries(entry, _queue[i]) < 0) {
        _queue.insert(i, entry);
        return i;
      }
    }

    _queue.insert(segmentEnd, entry);
    return segmentEnd;
  }

  /// Refreshes queued routine priorities after the user reorders, adds, or
  /// deletes routines, preserving all interactive task barriers.
  void reprioritizePendingRoutines(Map<String, int> rankByRoutineId) {
    if (_queue.isEmpty && _waitingTasks.isEmpty && _resumeQueue.isEmpty) {
      return;
    }

    bool changed = false;

    for (int i = 0; i < _queue.length; i++) {
      final entry = _queue[i];
      final routineId = entry.info.routineId;
      if (entry.info.source.isAutomatedRoutine && routineId != null) {
        final nextRank = rankByRoutineId[routineId];
        if (entry.info.priorityRank != nextRank) {
          _queue[i] = entry.withInfo(
            entry.info.copyWith(
              priorityRank: nextRank,
              clearPriorityRank: nextRank == null,
            ),
          );
          changed = true;
        }
      }
    }

    int segStart = 0;
    while (segStart < _queue.length) {
      while (segStart < _queue.length &&
          !_queue[segStart].info.source.isAutomatedRoutine) {
        segStart++;
      }
      int segEnd = segStart;
      while (segEnd < _queue.length &&
          _queue[segEnd].info.source.isAutomatedRoutine) {
        segEnd++;
      }
      if (segEnd - segStart > 1) {
        final slice = _queue.sublist(segStart, segEnd);
        final beforeIds = slice.map((e) => e.info.id).toList();
        slice.sort(_compareAutomatedEntries);
        for (int i = 0; i < slice.length; i++) {
          if (slice[i].info.id != beforeIds[i]) {
            changed = true;
          }
          _queue[segStart + i] = slice[i];
        }
      }
      segStart = segEnd;
    }

    for (final id in _waitingTasks.keys.toList()) {
      final entry = _waitingTasks[id]!;
      final routineId = entry.info.routineId;
      if (entry.info.source.isAutomatedRoutine && routineId != null) {
        final nextRank = rankByRoutineId[routineId];
        if (entry.info.priorityRank != nextRank) {
          _waitingTasks[id] = entry.withInfo(
            entry.info.copyWith(
              priorityRank: nextRank,
              clearPriorityRank: nextRank == null,
            ),
          );
          changed = true;
        }
      }
    }

    for (int i = 0; i < _resumeQueue.length; i++) {
      final waiter = _resumeQueue[i];
      final routineId = waiter.entry.info.routineId;
      if (waiter.entry.info.source.isAutomatedRoutine && routineId != null) {
        final nextRank = rankByRoutineId[routineId];
        if (waiter.entry.info.priorityRank != nextRank) {
          _resumeQueue[i] = _ResumeWaiter(
            entry: waiter.entry.withInfo(
              waiter.entry.info.copyWith(
                priorityRank: nextRank,
                clearPriorityRank: nextRank == null,
              ),
            ),
            grantCompleter: waiter.grantCompleter,
          );
          changed = true;
        }
      }
    }

    if (changed) {
      _emitSnapshot();
    }
  }

  /// Enqueues a task onto the serialized execution queue and resolves with its result.
  /// Automated routines (`routineScheduled`, `externalTrigger`) order by
  /// [priorityRank] within the automated tail behind any earlier interactive
  /// task barrier. If called re-entrantly from inside the currently executing
  /// task zone, runs inline cleanly to avoid self-deadlock.
  Future<String> enqueue({
    required String title,
    required QueuedTaskSource source,
    required Future<String> Function() execute,
    VoidCallback? onCancel,
    String? routineId,
    int? priorityRank,
    String? triggerType,
    Map<String, dynamic>? triggerPayload,
    void Function(int position)? onQueued,
  }) async {
    final activeZoneId = Zone.current[_activeTaskZoneKey];
    if (activeZoneId != null &&
        _activeTask != null &&
        activeZoneId == _activeTask!.info.id) {
      return await execute();
    }

    if (_queue.length >= maxQueueSize) {
      developer.log(
        'TaskQueueService: queue full ($maxQueueSize items); rejecting "$title"',
        name: 'TaskQueue',
      );
      return 'Task queue is full ($maxQueueSize items). Send /stop all to clear pending tasks.';
    }

    final taskId =
        'tq_${DateTime.now().microsecondsSinceEpoch}_${++_sequence}';
    final effectivePriorityRank =
        source.isAutomatedRoutine ? priorityRank : null;
    final entry = _QueuedTaskEntry(
      info: QueuedTaskInfo(
        id: taskId,
        title: title,
        source: source,
        routineId: routineId,
        priorityRank: effectivePriorityRank,
        triggerType: triggerType ?? source.name,
        triggerPayload: triggerPayload,
        enqueuedAt: DateTime.now(),
      ),
      execute: execute,
      onCancel: onCancel,
      completer: Completer<String>(),
      enqueueSeq: ++_enqueueOrderSeq,
    );

    final alreadyBusy = isBusy;
    final insertIdx = _insertQueueEntry(entry);
    final position =
        (_activeTask != null ? 1 : 0) + _resumeQueue.length + insertIdx + 1;

    _emitSnapshot();

    if (alreadyBusy && onQueued != null) {
      onQueued(position);
    }

    if (!_isProcessing) {
      _startProcessingLoop();
    }

    return entry.completer.future;
  }

  void _startProcessingLoop() {
    final gen = ++_processLoopGen;
    _isProcessing = true;
    unawaited(_processQueue(gen));
  }

  /// Transitions the currently active task into [waitingTasks] and releases the
  /// execution slot immediately so pending or new tasks can run without blocking.
  /// Returns `true` if a live queued slot was yielded, or `false` if called
  /// outside an active queue zone (e.g. standalone unit test).
  Future<bool> yieldExecutionSlotForWait({
    String? waitingReason,
    String? checkpointId,
    DateTime? expiresAt,
    String? hitlQuestion,
    String? hitlOrigin,
    VoidCallback? onCancelWaiting,
  }) async {
    final activeZoneId = Zone.current[_activeTaskZoneKey] as String?;
    if (activeZoneId == null ||
        _activeTask == null ||
        _activeTask!.info.id != activeZoneId) {
      return false;
    }
    if (_activeCancelled) {
      return false;
    }

    final current = _activeTask!;
    final waitingInfo = current.info.copyWith(
      waitingReason: waitingReason ?? 'Waiting for human reply',
      checkpointId: checkpointId,
      waitingSince: DateTime.now(),
      expiresAt: expiresAt,
      hitlQuestion: hitlQuestion,
      hitlOrigin: hitlOrigin,
    );
    _waitingTasks[current.info.id] = current.withInfo(
      waitingInfo,
      onCancelOverride: onCancelWaiting,
    );

    final slotCompleter = _activeSlotCompleter;
    _activeTask = null;
    _activeCancelled = false;
    _activeStartupCancelCompleter = null;
    _activeSlotCompleter = null;
    if (_resumeQueue.isEmpty && _queue.isEmpty) {
      _isProcessing = false;
    }

    _emitSnapshot();

    if (slotCompleter != null && !slotCompleter.isCompleted) {
      slotCompleter.complete();
    }
    return true;
  }

  /// Re-acquires the active execution slot for a suspended task once its HITL
  /// response or timeout arrives. Returns `false` if the task was cancelled while
  /// waiting.
  Future<bool> reacquireExecutionSlotAfterWait([String? taskId]) async {
    final resolvedId = taskId ?? (Zone.current[_activeTaskZoneKey] as String?);
    if (resolvedId == null) {
      return true;
    }

    // Already running in this zone (e.g., yield was skipped in standalone call).
    if (_activeTask?.info.id == resolvedId) {
      return !_activeCancelled;
    }

    final waitingEntry = _waitingTasks.remove(resolvedId);
    if (waitingEntry == null) {
      return false;
    }

    final resumedEntry = waitingEntry.withInfo(
      waitingEntry.info.copyWith(clearWaiting: true),
    );

    final waiter = _ResumeWaiter(
      entry: resumedEntry,
      grantCompleter: Completer<bool>(),
    );
    _resumeQueue.add(waiter);
    _emitSnapshot();

    if (!_isProcessing) {
      _startProcessingLoop();
    }

    return waiter.grantCompleter.future;
  }

  /// Convenience helper that yields the screen slot around [waitFn], then
  /// re-acquires the slot before returning the response.
  Future<T> awaitWhileYieldingScreen<T>({
    required Future<T> Function() waitFn,
    required T Function() onCancelledFallback,
    String? waitingReason,
    String? checkpointId,
    DateTime? expiresAt,
    String? hitlQuestion,
    String? hitlOrigin,
    VoidCallback? onCancelWaiting,
    Future<void> Function()? onYielded,
    Future<void> Function(T response)? onResuming,
  }) async {
    final taskId = currentTaskId;
    final yielded = await yieldExecutionSlotForWait(
      waitingReason: waitingReason,
      checkpointId: checkpointId,
      expiresAt: expiresAt,
      hitlQuestion: hitlQuestion,
      hitlOrigin: hitlOrigin,
      onCancelWaiting: onCancelWaiting,
    );
    if (onYielded != null) {
      await onYielded();
    }

    final response = await waitFn();

    if (yielded && taskId != null) {
      final reacquired = await reacquireExecutionSlotAfterWait(taskId);
      if (!reacquired) {
        return onCancelledFallback();
      }
    }

    if (onResuming != null) {
      await onResuming(response);
    }
    return response;
  }

  Future<void> _processQueue(int gen) async {
    try {
      while (gen == _processLoopGen &&
          (_resumeQueue.isNotEmpty || _queue.isNotEmpty)) {
        if (_resumeQueue.isNotEmpty) {
          final waiter = _resumeQueue.removeAt(0);
          final slotDone = Completer<void>();
          _activeTask = waiter.entry;
          _activeCancelled = false;
          _activeStartupCancelCompleter = null;
          _activeSlotCompleter = slotDone;
          _emitSnapshot();
          if (!waiter.grantCompleter.isCompleted) {
            waiter.grantCompleter.complete(true);
          }
          await slotDone.future;
          if (gen != _processLoopGen) return;
          continue;
        }

        final entry = _queue.removeAt(0);
        final startedInfo = entry.info.copyWith(startedAt: DateTime.now());
        var startedEntry = entry.withInfo(startedInfo);

        final slotDone = Completer<void>();
        _activeTask = startedEntry;
        _activeCancelled = false;
        _activeStartupCancelCompleter = Completer<void>();
        _activeSlotCompleter = slotDone;
        _emitSnapshot();

        try {
          final delay = _startupDelayGeneratorForTest != null
              ? _startupDelayGeneratorForTest!()
              : defaultRandomStartupDelay();

          if (delay > Duration.zero && !_activeCancelled) {
            await Future.any<void>([
              Future<void>.delayed(delay),
              _activeStartupCancelCompleter!.future,
            ]);
          }
          if (gen != _processLoopGen) return;

          if (_activeCancelled) {
            _finishSlotForTask(startedEntry.info.id);
            if (!startedEntry.completer.isCompleted) {
              startedEntry.completer.complete('Task cancelled by user.');
            }
            continue;
          }

          if (_resumeQueue.isNotEmpty) {
            final demoted = startedEntry.withInfo(
              startedEntry.info.copyWith(clearStartedAt: true),
            );
            _insertQueueEntry(demoted);
            _activeTask = null;
            _activeStartupCancelCompleter = null;
            _activeSlotCompleter = null;
            _emitSnapshot();
            continue;
          }

          if (startedEntry.info.source.isAutomatedRoutine &&
              _queue.isNotEmpty &&
              _queue.first.info.source.isAutomatedRoutine &&
              _compareAutomatedEntries(_queue.first, startedEntry) < 0) {
            final better = _queue.removeAt(0);
            final demoted = startedEntry.withInfo(
              startedEntry.info.copyWith(clearStartedAt: true),
            );
            _insertQueueEntry(demoted);
            startedEntry = better.withInfo(
              better.info.copyWith(startedAt: DateTime.now()),
            );
            _activeTask = startedEntry;
            _emitSnapshot();
          }

          _launchEntryExecution(startedEntry);
          await slotDone.future;
          if (gen != _processLoopGen) return;
        } catch (e, st) {
          developer.log(
            'TaskQueueService task "${startedEntry.info.title}" error: $e',
            name: 'TaskQueue',
            error: e,
            stackTrace: st,
          );
          _finishSlotForTask(startedEntry.info.id);
          if (!startedEntry.completer.isCompleted) {
            startedEntry.completer.complete('Task error: $e');
          }
        }
      }
    } finally {
      if (gen == _processLoopGen) {
        _isProcessing = false;
        _emitSnapshot();
      }
    }
  }

  void _launchEntryExecution(_QueuedTaskEntry startedEntry) {
    unawaited(
      runZoned<Future<void>>(
        () async {
          late String outcome;
          try {
            outcome = await startedEntry.execute();
          } catch (e, st) {
            developer.log(
              'TaskQueueService task "${startedEntry.info.title}" error: $e',
              name: 'TaskQueue',
              error: e,
              stackTrace: st,
            );
            outcome = 'Task error: $e';
          }
          _finishSlotForTask(startedEntry.info.id);
          if (!startedEntry.completer.isCompleted) {
            startedEntry.completer.complete(outcome);
          }
        },
        zoneValues: {_activeTaskZoneKey: startedEntry.info.id},
      ),
    );
  }

  void _finishSlotForTask(String taskId) {
    final removedWaiting = _waitingTasks.remove(taskId);
    if (removedWaiting != null && !removedWaiting.completer.isCompleted) {
      removedWaiting.completer.complete('Task ended.');
    }

    _resumeQueue.removeWhere((waiter) {
      if (waiter.entry.info.id == taskId) {
        if (!waiter.grantCompleter.isCompleted) {
          waiter.grantCompleter.complete(false);
        }
        return true;
      }
      return false;
    });

    if (_activeTask?.info.id == taskId) {
      final slotCompleter = _activeSlotCompleter;
      _activeTask = null;
      _activeCancelled = false;
      _activeStartupCancelCompleter = null;
      _activeSlotCompleter = null;
      if (_resumeQueue.isEmpty && _queue.isEmpty) {
        _isProcessing = false;
      }
      _emitSnapshot();
      if (slotCompleter != null && !slotCompleter.isCompleted) {
        slotCompleter.complete();
      }
    } else if (removedWaiting != null) {
      if (_activeTask == null && _resumeQueue.isEmpty && _queue.isEmpty) {
        _isProcessing = false;
      }
      _emitSnapshot();
    }
  }

  TaskQueueCancelResult _cancelActiveOnly() {
    final active = _activeTask;
    final remaining = queuedCount;
    final nextTitle = _resumeQueue.isNotEmpty
        ? _resumeQueue.first.entry.info.title
        : (_queue.isNotEmpty ? _queue.first.info.title : null);

    if (active == null) {
      return TaskQueueCancelResult(
        stoppedTitle: null,
        remainingQueuedCount: remaining,
        nextTaskTitle: nextTitle,
      );
    }

    _activeCancelled = true;
    final c = _activeStartupCancelCompleter;
    if (c != null && !c.isCompleted) {
      c.complete();
    }
    try {
      active.onCancel?.call();
    } catch (e) {
      developer.log('TaskQueueService onCancel error: $e', name: 'TaskQueue');
    }

    return TaskQueueCancelResult(
      stoppedTitle: active.info.title,
      remainingQueuedCount: remaining,
      nextTaskTitle: nextTitle,
    );
  }

  void _notifyStopObservers({required bool clearQueue}) {
    if (_notifyingStopObservers) return;
    _notifyingStopObservers = true;
    try {
      final observers = List<void Function(bool clearQueue)>.from(_stopObservers);
      for (final listener in observers) {
        try {
          listener(clearQueue);
        } catch (e) {
          developer.log(
            'TaskQueueService stop observer error: $e',
            name: 'TaskQueue',
          );
        }
      }
    } finally {
      _notifyingStopObservers = false;
    }
  }

  /// Cancels ONLY the currently running task (or startup jitter wait) while
  /// preserving queued and suspended waiting items.
  TaskQueueCancelResult cancelCurrent() {
    final result = _cancelActiveOnly();
    _emitSnapshot();
    _notifyStopObservers(clearQueue: false);
    return result;
  }

  /// Cancels a specific pending item from the queue without interrupting the
  /// active task. Returns `true` if found and removed.
  bool cancelQueuedTask(String taskId) {
    final idx = _queue.indexWhere((e) => e.info.id == taskId);
    if (idx < 0) {
      final rIdx = _resumeQueue.indexWhere((w) => w.entry.info.id == taskId);
      if (rIdx < 0) return false;
      final waiter = _resumeQueue.removeAt(rIdx);
      if (!waiter.grantCompleter.isCompleted) {
        waiter.grantCompleter.complete(false);
      }
      try {
        waiter.entry.onCancel?.call();
      } catch (_) {}
      if (!waiter.entry.completer.isCompleted) {
        waiter.entry.completer.complete('Task cancelled by user.');
      }
      _emitSnapshot();
      return true;
    }
    final removed = _queue.removeAt(idx);
    if (!removed.completer.isCompleted) {
      removed.completer.complete('Task cancelled by user.');
    }
    _emitSnapshot();
    return true;
  }

  /// Cancels a suspended task in [waitingTasks] (or queued for resume).
  /// Returns `true` if found and cancelled.
  bool cancelWaitingTask(String taskId) {
    final waiting = _waitingTasks.remove(taskId);
    if (waiting != null) {
      try {
        waiting.onCancel?.call();
      } catch (e) {
        developer.log(
          'TaskQueueService waiting onCancel error: $e',
          name: 'TaskQueue',
        );
      }
      if (waiting.onCancel == null && !waiting.completer.isCompleted) {
        waiting.completer.complete('Task cancelled by user.');
      }
      _emitSnapshot();
      return true;
    }

    final rIdx = _resumeQueue.indexWhere((w) => w.entry.info.id == taskId);
    if (rIdx >= 0) {
      final waiter = _resumeQueue.removeAt(rIdx);
      if (!waiter.grantCompleter.isCompleted) {
        waiter.grantCompleter.complete(false);
      }
      try {
        waiter.entry.onCancel?.call();
      } catch (_) {}
      if (waiter.entry.onCancel == null && !waiter.entry.completer.isCompleted) {
        waiter.entry.completer.complete('Task cancelled by user.');
      }
      _emitSnapshot();
      return true;
    }
    return false;
  }

  /// Removes all pending queued items belonging to [routineId] without
  /// interrupting the currently executing or suspended task
  /// (used by [TriggerQueuePolicy.replacePending]).
  int cancelQueuedTasksForRoutine(String routineId) {
    final toRemove = _queue.where((e) => e.info.routineId == routineId).toList();
    if (toRemove.isEmpty) return 0;
    _queue.removeWhere((e) => e.info.routineId == routineId);
    for (final entry in toRemove) {
      if (!entry.completer.isCompleted) {
        entry.completer.complete('Replaced by newer trigger.');
      }
    }
    _emitSnapshot();
    return toRemove.length;
  }

  /// Cancels the active task AND flushes all queued and suspended waiting tasks.
  TaskQueueCancelResult cancelAll() {
    final cleared = _queue.length + _resumeQueue.length;
    final clearedWaiting = _waitingTasks.length;

    final drained = List<_QueuedTaskEntry>.from(_queue);
    _queue.clear();
    for (final entry in drained) {
      if (!entry.completer.isCompleted) {
        entry.completer.complete('Task cancelled (queue cleared).');
      }
    }

    final drainedResume = List<_ResumeWaiter>.from(_resumeQueue);
    _resumeQueue.clear();
    for (final waiter in drainedResume) {
      if (!waiter.grantCompleter.isCompleted) {
        waiter.grantCompleter.complete(false);
      }
      try {
        waiter.entry.onCancel?.call();
      } catch (_) {}
      if (waiter.entry.onCancel == null && !waiter.entry.completer.isCompleted) {
        waiter.entry.completer.complete('Task cancelled (queue cleared).');
      }
    }

    final drainedWaiting = List<_QueuedTaskEntry>.from(_waitingTasks.values);
    _waitingTasks.clear();
    for (final entry in drainedWaiting) {
      try {
        entry.onCancel?.call();
      } catch (e) {
        developer.log(
          'TaskQueueService waiting cancelAll onCancel error: $e',
          name: 'TaskQueue',
        );
      }
      if (entry.onCancel == null && !entry.completer.isCompleted) {
        entry.completer.complete('Task cancelled (queue cleared).');
      }
    }

    final activeResult = _cancelActiveOnly();
    _emitSnapshot();
    _notifyStopObservers(clearQueue: true);
    return TaskQueueCancelResult(
      stoppedTitle: activeResult.stoppedTitle,
      clearedQueuedCount: cleared,
      remainingQueuedCount: 0,
      nextTaskTitle: null,
      clearedWaitingCount: clearedWaiting,
    );
  }

  void _emitSnapshot() {
    final queued = List<QueuedTaskInfo>.unmodifiable([
      ..._resumeQueue.map((w) => w.entry.info),
      ..._queue.map((e) => e.info),
    ]);
    final waiting = List<QueuedTaskInfo>.unmodifiable(
      _waitingTasks.values.map((e) => e.info),
    );
    final snapshot = TaskQueueSnapshot(
      activeTask: _activeTask?.info,
      queuedTasks: queued,
      waitingTasks: waiting,
    );
    snapshotNotifier.value = snapshot;
    final shouldShowOverlay =
        (!_activeCancelled && snapshot.activeTask != null) ||
            snapshot.queuedCount > 0;
    final overlayLabel =
        (!_activeCancelled ? snapshot.activeTask?.title : null) ??
            (queued.isNotEmpty ? queued.first.title : null);
    _syncStopOverlayState(
      visible: shouldShowOverlay,
      label: shouldShowOverlay ? overlayLabel : null,
      queuedCount: snapshot.queuedCount,
    );
  }

  void _syncStopOverlayState({
    required bool visible,
    String? label,
    required int queuedCount,
  }) {
    final syncFn = _stopOverlaySyncForTest;
    if (syncFn != null) {
      unawaited(syncFn(visible, label, queuedCount));
    } else {
      unawaited(
        ScreenAutomationService().updateStopOverlayState(
          visible: visible,
          label: label,
          queuedCount: queuedCount,
        ),
      );
    }
  }
}
