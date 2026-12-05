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

class QueuedTaskInfo {
  final String id;
  final String title;
  final QueuedTaskSource source;
  final String? routineId;
  final String triggerType;
  final Map<String, dynamic>? triggerPayload;
  final DateTime enqueuedAt;
  final DateTime? startedAt;

  const QueuedTaskInfo({
    required this.id,
    required this.title,
    required this.source,
    this.routineId,
    required this.triggerType,
    this.triggerPayload,
    required this.enqueuedAt,
    this.startedAt,
  });

  QueuedTaskInfo copyWith({DateTime? startedAt}) {
    return QueuedTaskInfo(
      id: id,
      title: title,
      source: source,
      routineId: routineId,
      triggerType: triggerType,
      triggerPayload: triggerPayload,
      enqueuedAt: enqueuedAt,
      startedAt: startedAt ?? this.startedAt,
    );
  }
}

class TaskQueueSnapshot {
  final QueuedTaskInfo? activeTask;
  final List<QueuedTaskInfo> queuedTasks;

  const TaskQueueSnapshot({
    this.activeTask,
    this.queuedTasks = const [],
  });

  bool get isBusy => activeTask != null || queuedTasks.isNotEmpty;
  int get queuedCount => queuedTasks.length;
  int get totalCount => (activeTask != null ? 1 : 0) + queuedTasks.length;
}

class TaskQueueCancelResult {
  final String? stoppedTitle;
  final int clearedQueuedCount;
  final int remainingQueuedCount;
  final String? nextTaskTitle;

  const TaskQueueCancelResult({
    this.stoppedTitle,
    this.clearedQueuedCount = 0,
    this.remainingQueuedCount = 0,
    this.nextTaskTitle,
  });
}

class _QueuedTaskEntry {
  final QueuedTaskInfo info;
  final Future<String> Function() execute;
  final VoidCallback? onCancel;
  final Completer<String> completer;

  _QueuedTaskEntry({
    required this.info,
    required this.execute,
    this.onCancel,
    required this.completer,
  });
}

/// Global serialized FIFO execution queue for all UI-automation tasks and routines.
///
/// Guarantees only one task automates the screen at a time across HomeScreen,
/// Telegram, Floating Overlay, scheduled alarms, and future event triggers (#14),
/// with randomized startup jitter before acquiring the execution slot.
class TaskQueueService {
  static final TaskQueueService _instance = TaskQueueService._internal();
  factory TaskQueueService() => _instance;
  TaskQueueService._internal();

  static const int maxQueueSize = 25;
  static const int defaultMinJitterMs = 500;
  static const int defaultMaxJitterMs = 2500;
  static const Object _activeTaskZoneKey = #privateAgentTaskQueueActiveId;

  final Random _random = Random();
  final List<_QueuedTaskEntry> _queue = [];
  final ValueNotifier<TaskQueueSnapshot> snapshotNotifier = ValueNotifier(
    const TaskQueueSnapshot(),
  );

  bool _isProcessing = false;
  _QueuedTaskEntry? _activeTask;
  bool _activeCancelled = false;
  Completer<void>? _activeStartupCancelCompleter;
  int _sequence = 0;

  final List<void Function(bool clearQueue)> _stopObservers = [];
  bool _notifyingStopObservers = false;

  Duration Function()? _startupDelayGeneratorForTest;
  Future<void> Function(bool visible, String? label, int queuedCount)?
      _stopOverlaySyncForTest;

  bool get isBusy => _isProcessing || _activeTask != null || _queue.isNotEmpty;
  bool get hasQueuedTasks => _queue.isNotEmpty;
  QueuedTaskInfo? get activeTask => _activeTask?.info;
  List<QueuedTaskInfo> get queuedTasks =>
      List.unmodifiable(_queue.map((e) => e.info));
  int get queuedCount => _queue.length;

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
    _activeTask = null;
    _activeCancelled = false;
    _isProcessing = false;
    _activeStartupCancelCompleter = null;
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

  /// Enqueues a task onto the serialized FIFO queue and resolves with its result.
  /// If called re-entrantly from inside the currently executing task zone,
  /// runs inline cleanly to avoid self-deadlock.
  Future<String> enqueue({
    required String title,
    required QueuedTaskSource source,
    required Future<String> Function() execute,
    VoidCallback? onCancel,
    String? routineId,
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
    final entry = _QueuedTaskEntry(
      info: QueuedTaskInfo(
        id: taskId,
        title: title,
        source: source,
        routineId: routineId,
        triggerType: triggerType ?? source.name,
        triggerPayload: triggerPayload,
        enqueuedAt: DateTime.now(),
      ),
      execute: execute,
      onCancel: onCancel,
      completer: Completer<String>(),
    );

    final alreadyBusy = _isProcessing || _activeTask != null || _queue.isNotEmpty;
    _queue.add(entry);
    final position = (_activeTask != null ? 1 : 0) + _queue.length;

    _emitSnapshot();

    if (alreadyBusy && onQueued != null) {
      onQueued(position);
    }

    if (!_isProcessing) {
      _isProcessing = true;
      unawaited(_processQueue());
    }

    return entry.completer.future;
  }

  Future<void> _processQueue() async {
    try {
      while (_queue.isNotEmpty) {
        final entry = _queue.removeAt(0);
        final startedInfo = entry.info.copyWith(startedAt: DateTime.now());
        final startedEntry = _QueuedTaskEntry(
          info: startedInfo,
          execute: entry.execute,
          onCancel: entry.onCancel,
          completer: entry.completer,
        );

        _activeTask = startedEntry;
        _activeCancelled = false;
        _activeStartupCancelCompleter = Completer<void>();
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

          if (_activeCancelled) {
            if (!startedEntry.completer.isCompleted) {
              startedEntry.completer.complete('Task cancelled by user.');
            }
            continue;
          }

          final result = await runZoned<Future<String>>(
            () => startedEntry.execute(),
            zoneValues: {_activeTaskZoneKey: startedEntry.info.id},
          );
          if (!startedEntry.completer.isCompleted) {
            startedEntry.completer.complete(result);
          }
        } catch (e, st) {
          developer.log(
            'TaskQueueService task "${startedEntry.info.title}" error: $e',
            name: 'TaskQueue',
            error: e,
            stackTrace: st,
          );
          if (!startedEntry.completer.isCompleted) {
            startedEntry.completer.complete('Task error: $e');
          }
        } finally {
          _activeTask = null;
          _activeCancelled = false;
          _activeStartupCancelCompleter = null;
          _emitSnapshot();
        }
      }
    } finally {
      _isProcessing = false;
      _emitSnapshot();
    }
  }

  TaskQueueCancelResult _cancelActiveOnly() {
    final active = _activeTask;
    final remaining = _queue.length;
    final nextTitle = remaining > 0 ? _queue.first.info.title : null;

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
          developer.log('TaskQueueService stop observer error: $e', name: 'TaskQueue');
        }
      }
    } finally {
      _notifyingStopObservers = false;
    }
  }

  /// Cancels ONLY the currently running task (or startup jitter wait) while
  /// preserving queued items so the queue automatically advances to the next task.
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
    if (idx < 0) return false;
    final removed = _queue.removeAt(idx);
    if (!removed.completer.isCompleted) {
      removed.completer.complete('Task cancelled by user.');
    }
    _emitSnapshot();
    return true;
  }

  /// Removes all pending queued items belonging to [routineId] without
  /// interrupting the currently executing task (used by [TriggerQueuePolicy.replacePending]).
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

  /// Cancels the active task AND flushes all waiting tasks from the queue.
  TaskQueueCancelResult cancelAll() {
    final cleared = _queue.length;
    final drained = List<_QueuedTaskEntry>.from(_queue);
    _queue.clear();
    for (final entry in drained) {
      if (!entry.completer.isCompleted) {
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
    );
  }

  void _emitSnapshot() {
    final snapshot = TaskQueueSnapshot(
      activeTask: _activeTask?.info,
      queuedTasks: List.unmodifiable(_queue.map((e) => e.info)),
    );
    snapshotNotifier.value = snapshot;
    final shouldShowOverlay =
        (!_activeCancelled && snapshot.activeTask != null) ||
            snapshot.queuedCount > 0;
    final overlayLabel =
        (!_activeCancelled ? snapshot.activeTask?.title : null) ??
            (_queue.isNotEmpty ? _queue.first.info.title : null);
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
