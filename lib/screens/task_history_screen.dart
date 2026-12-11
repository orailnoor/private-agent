import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import '../services/in_app_hitl_service.dart';
import '../services/task_history_logger.dart';
import '../services/task_queue_service.dart';

class TaskHistoryScreen extends StatefulWidget {
  final int initialTabIndex;

  const TaskHistoryScreen({super.key, this.initialTabIndex = 0});

  @override
  State<TaskHistoryScreen> createState() => _TaskHistoryScreenState();
}

class _TaskHistoryScreenState extends State<TaskHistoryScreen> {
  List<Map<String, dynamic>> _history = [];
  Map<String, dynamic>? _analytics;
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadHistory();
  }

  Future<void> _loadHistory() async {
    setState(() => _isLoading = true);
    final history = await TaskHistoryLogger.readHistory();
    final analytics = await TaskHistoryLogger.getAnalytics();
    if (!mounted) return;
    setState(() {
      _history = history;
      _analytics = analytics;
      _isLoading = false;
    });
  }

  Future<void> _clearHistory() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Clear Task History'),
        content: const Text('Are you sure you want to delete all task history?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Clear', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );

    if (confirm == true) {
      await TaskHistoryLogger.clearHistory();
      _loadHistory();
    }
  }

  Color _getStatusColor(String status) {
    switch (status) {
      case 'Success':
        return Colors.green;
      case 'Failed':
        return Colors.red;
      case 'Cancelled':
        return Colors.orange;
      default:
        return Colors.grey;
    }
  }

  IconData _getStatusIcon(String status) {
    switch (status) {
      case 'Success':
        return Icons.check_circle;
      case 'Failed':
        return Icons.cancel;
      case 'Cancelled':
        return Icons.stop_circle;
      default:
        return Icons.info;
    }
  }

  ({String label, Color color, IconData icon}) _sourceMeta(
    QueuedTaskSource source,
  ) {
    switch (source) {
      case QueuedTaskSource.telegram:
        return (label: 'Telegram', color: Colors.blueAccent, icon: Icons.send_rounded);
      case QueuedTaskSource.routineScheduled:
        return (
          label: 'Scheduled Routine',
          color: Colors.deepPurpleAccent,
          icon: Icons.schedule_rounded,
        );
      case QueuedTaskSource.routineManual:
        return (
          label: 'Manual Routine',
          color: Colors.indigoAccent,
          icon: Icons.play_arrow_rounded,
        );
      case QueuedTaskSource.homeChat:
        return (label: 'App Chat', color: Colors.teal, icon: Icons.chat_bubble_outline_rounded);
      case QueuedTaskSource.overlay:
        return (label: 'Overlay', color: Colors.amber.shade700, icon: Icons.layers_rounded);
      case QueuedTaskSource.externalTrigger:
        return (label: 'External Trigger', color: Colors.cyan, icon: Icons.bolt_rounded);
    }
  }

  @override
  Widget build(BuildContext context) {
    final safeInitialTab = widget.initialTabIndex.clamp(0, 1);

    return DefaultTabController(
      length: 2,
      initialIndex: safeInitialTab,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Task History & Queue'),
          actions: [
            IconButton(
              icon: const Icon(Icons.refresh_rounded),
              tooltip: 'Refresh History',
              onPressed: _loadHistory,
            ),
            IconButton(
              icon: const Icon(Icons.delete_outline_rounded),
              tooltip: 'Clear History',
              onPressed: _history.isEmpty ? null : _clearHistory,
            ),
          ],
          bottom: TabBar(
            tabs: [
              Tab(text: 'History (${_history.length})'),
              Tab(
                child: ValueListenableBuilder<TaskQueueSnapshot>(
                  valueListenable: TaskQueueService().snapshotNotifier,
                  builder: (context, snapshot, _) {
                    return Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text('Queue'),
                        if (snapshot.totalCount > 0) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.indigoAccent,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              '${snapshot.totalCount}',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ],
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
        body: TabBarView(
          children: [
            _buildHistoryTab(context),
            _buildQueueTab(context),
          ],
        ),
      ),
    );
  }

  Widget _buildQueueTab(BuildContext context) {
    return ValueListenableBuilder<TaskQueueSnapshot>(
      valueListenable: TaskQueueService().snapshotNotifier,
      builder: (context, snapshot, _) {
        if (!snapshot.hasAnyTasks) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.playlist_add_check_rounded,
                    size: 52,
                    color: Theme.of(context).colorScheme.onSurface.withOpacity(0.35),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'No active or queued tasks',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Tasks from App Chat, Telegram, and Routines run in FIFO order, yield while awaiting human input, and can be managed here.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 13,
                      color: Theme.of(context).colorScheme.onSurface.withOpacity(0.65),
                    ),
                  ),
                ],
              ),
            ),
          );
        }

        final activeTask = snapshot.activeTask;
        final waitingTasks = snapshot.waitingTasks;
        final queuedTasks = snapshot.queuedTasks;

        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
              child: Row(
                children: [
                  Text(
                    '${activeTask != null ? 1 : 0} running · ${waitingTasks.length} waiting · ${queuedTasks.length} queued',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Theme.of(context).colorScheme.onSurface.withOpacity(0.75),
                    ),
                  ),
                  const Spacer(),
                  if (snapshot.totalCount > 1 ||
                      queuedTasks.isNotEmpty ||
                      waitingTasks.isNotEmpty)
                    TextButton.icon(
                      onPressed: () {
                        final res = TaskQueueService().cancelAll();
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              'Stopped active task and cleared ${res.clearedQueuedCount} waiting/queued item(s).',
                            ),
                          ),
                        );
                      },
                      icon: const Icon(Icons.clear_all_rounded, size: 18, color: Colors.redAccent),
                      label: const Text(
                        'Stop All & Clear',
                        style: TextStyle(color: Colors.redAccent, fontWeight: FontWeight.bold),
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 20),
                children: [
                  if (activeTask != null) ...[
                    _buildQueueItemCard(
                      context,
                      task: activeTask,
                      isActive: true,
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (waitingTasks.isNotEmpty) ...[
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8, left: 2),
                      child: Text(
                        'WAITING FOR HUMAN INPUT (${waitingTasks.length})',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.8,
                          color: Colors.amber.shade700,
                        ),
                      ),
                    ),
                    for (final waitingTask in waitingTasks)
                      _buildWaitingTaskCard(context, task: waitingTask),
                    const SizedBox(height: 12),
                  ],
                  if (queuedTasks.isNotEmpty) ...[
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8, left: 2),
                      child: Text(
                        'QUEUED NEXT (${queuedTasks.length})',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.8,
                          color: Theme.of(context).colorScheme.onSurface.withOpacity(0.55),
                        ),
                      ),
                    ),
                    for (int i = 0; i < queuedTasks.length; i++)
                      _buildQueueItemCard(
                        context,
                        task: queuedTasks[i],
                        queuePosition: i + 1,
                        isActive: false,
                      ),
                  ],
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildWaitingTaskCard(
    BuildContext context, {
    required QueuedTaskInfo task,
  }) {
    final meta = _sourceMeta(task.source);
    final isInApp = task.hitlOrigin == 'in_app';
    final remaining = task.expiresAt?.difference(DateTime.now());
    final String remainingText;
    if (remaining == null) {
      remainingText = 'active wait';
    } else if (remaining.isNegative) {
      remainingText = 'expiring soon';
    } else if (remaining.inMinutes >= 60) {
      remainingText =
          '${remaining.inHours}h ${remaining.inMinutes % 60}m left';
    } else if (remaining.inMinutes >= 1) {
      remainingText = '${remaining.inMinutes}m left';
    } else {
      remainingText = '${remaining.inSeconds.clamp(1, 59)}s left';
    }

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: Colors.amber.withValues(alpha: 0.6),
          width: 1.4,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: Colors.amber.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    'WAITING REPLY',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      color: Colors.amber.shade800,
                      letterSpacing: 0.4,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: meta.color.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(meta.icon, size: 11, color: meta.color),
                      const SizedBox(width: 4),
                      Text(
                        isInApp ? 'In-App' : 'Telegram',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: meta.color,
                        ),
                      ),
                    ],
                  ),
                ),
                const Spacer(),
                Text(
                  remainingText,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: Theme.of(context).colorScheme.onSurface.withValues(
                          alpha: 0.65,
                        ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              task.title,
              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            ),
            if (task.hitlQuestion != null &&
                task.hitlQuestion!.trim().isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                task.hitlQuestion!.trim(),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  color: Theme.of(context).colorScheme.onSurface.withValues(
                        alpha: 0.78,
                      ),
                ),
              ),
            ],
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton.icon(
                  onPressed: () {
                    final cancelled = TaskQueueService().cancelWaitingTask(
                      task.id,
                    );
                    if (cancelled) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            'Cancelled waiting task "${task.title}".',
                          ),
                        ),
                      );
                    }
                  },
                  icon: const Icon(
                    Icons.cancel_outlined,
                    size: 16,
                    color: Colors.redAccent,
                  ),
                  label: const Text(
                    'Cancel',
                    style: TextStyle(
                      color: Colors.redAccent,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (isInApp && task.checkpointId != null) ...[
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    onPressed: () => InAppHitlService().showPendingPrompt(
                      task.checkpointId!,
                    ),
                    icon: const Icon(Icons.reply_rounded, size: 16),
                    label: const Text('Respond'),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildQueueItemCard(
    BuildContext context, {
    required QueuedTaskInfo task,
    required bool isActive,
    int? queuePosition,
  }) {
    final meta = _sourceMeta(task.source);
    final timeStr = DateFormat('h:mm:ss a').format(task.startedAt ?? task.enqueuedAt);

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: isActive
              ? Colors.indigoAccent.withOpacity(0.5)
              : Theme.of(context).colorScheme.onSurface.withOpacity(0.08),
          width: isActive ? 1.5 : 1,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 34,
              height: 34,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: (isActive ? Colors.indigoAccent : meta.color).withOpacity(0.14),
                shape: BoxShape.circle,
              ),
              child: isActive
                  ? const Icon(Icons.play_arrow_rounded, color: Colors.indigoAccent, size: 20)
                  : Text(
                      '#${queuePosition ?? 1}',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        color: meta.color,
                      ),
                    ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: (isActive ? Colors.indigoAccent : meta.color).withOpacity(0.14),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          isActive ? 'RUNNING' : 'QUEUED',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w800,
                            color: isActive ? Colors.indigoAccent : meta.color,
                            letterSpacing: 0.4,
                          ),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: meta.color.withOpacity(0.1),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(meta.icon, size: 11, color: meta.color),
                            const SizedBox(width: 4),
                            Text(
                              meta.label,
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                                color: meta.color,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (task.priorityRank != null)
                        Container(
                          key: Key('queue_priority_badge_${task.id}'),
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: Colors.amber.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            'Seq #${task.priorityRank! + 1}',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              color: Theme.of(context).brightness == Brightness.dark
                                  ? Colors.amber.shade300
                                  : Colors.amber.shade900,
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    task.title,
                    style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${isActive ? 'Started' : 'Queued'} at $timeStr · trigger: ${task.triggerType}',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: Theme.of(context).colorScheme.onSurface.withOpacity(0.6),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            isActive
                ? TextButton.icon(
                    onPressed: () {
                      TaskQueueService().cancelCurrent();
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('Stopping "${task.title}"...')),
                      );
                    },
                    icon: const Icon(Icons.stop_circle_rounded, size: 18, color: Colors.redAccent),
                    label: const Text(
                      'Stop',
                      style: TextStyle(color: Colors.redAccent, fontWeight: FontWeight.bold),
                    ),
                  )
                : IconButton(
                    icon: const Icon(Icons.cancel_outlined, color: Colors.orangeAccent),
                    tooltip: 'Cancel queued task',
                    onPressed: () {
                      final removed = TaskQueueService().cancelQueuedTask(task.id);
                      if (removed) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text('Cancelled queued task "${task.title}".')),
                        );
                      }
                    },
                  ),
          ],
        ),
      ),
    );
  }

  Widget _buildHistoryTab(BuildContext context) {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_history.isEmpty) {
      return const Center(child: Text('No task history found.'));
    }

    return Column(
      children: [
        if (_analytics != null && _analytics!['totalTasks'] > 0)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(16.0),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceAround,
                  children: [
                    _buildStatColumn('Total', _analytics!['totalTasks'].toString(), isDark: Theme.of(context).brightness == Brightness.dark),
                    _buildStatColumn('Success', _analytics!['successCount'].toString(), color: Colors.green, isDark: Theme.of(context).brightness == Brightness.dark),
                    _buildStatColumn('Failed', _analytics!['failedCount'].toString(), color: Colors.red, isDark: Theme.of(context).brightness == Brightness.dark),
                    _buildStatColumn('Rate', '${(_analytics!['successRate'] * 100).toStringAsFixed(1)}%', isDark: Theme.of(context).brightness == Brightness.dark),
                  ],
                ),
              ),
            ),
          ),
        Expanded(
          child: ListView.builder(
            itemCount: _history.length,
            padding: const EdgeInsets.all(16),
            itemBuilder: (context, index) {
              final task = _history[index];
              final date = DateTime.tryParse(task['timestamp'] ?? '');
              final dateStr = date != null
                  ? DateFormat('MMM d, y h:mm a').format(date)
                  : 'Unknown Date';
              final status = task['status'] as String? ?? 'Unknown';

              return Card(
                margin: const EdgeInsets.only(bottom: 16),
                child: ExpansionTile(
                  leading: Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: _getStatusColor(status).withOpacity(0.12),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      _getStatusIcon(status),
                      color: _getStatusColor(status),
                      size: 24,
                    ),
                  ),
                  title: Text(
                    task['goal'] ?? 'Unknown Goal',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  subtitle: Padding(
                    padding: const EdgeInsets.only(top: 8.0),
                    child: Row(
                      children: [
                        Text(dateStr, style: const TextStyle(fontSize: 12)),
                        const Spacer(),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(
                            color: Theme.of(context).colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            '${task['total_tokens'] ?? 0} tokens',
                            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ),
                  ),
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(16.0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                decoration: BoxDecoration(
                                  color: _getStatusColor(status).withOpacity(0.12),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(color: _getStatusColor(status).withOpacity(0.3)),
                                ),
                                child: Text(
                                  status.toUpperCase(),
                                  style: TextStyle(
                                    color: _getStatusColor(status),
                                    fontWeight: FontWeight.w800,
                                    fontSize: 10,
                                    letterSpacing: 0.5,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Text(
                                'Steps taken: ${task['steps_taken'] ?? 0}',
                                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          _buildRunSummaryChips(
                            context,
                            (task['trace'] as List<dynamic>?) ?? const [],
                          ),
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  'Execution Trace (${((task['trace'] as List<dynamic>?) ?? []).length}):',
                                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                                ),
                              ),
                              TextButton.icon(
                                style: TextButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                  minimumSize: Size.zero,
                                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                ),
                                icon: const Icon(Icons.copy_rounded, size: 13),
                                label: const Text('Copy Trace', style: TextStyle(fontSize: 11)),
                                onPressed: () {
                                  final traceJson = const JsonEncoder.withIndent('  ').convert(task['trace'] ?? []);
                                  Clipboard.setData(ClipboardData(text: traceJson));
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(content: Text('Execution trace copied to clipboard!')),
                                  );
                                },
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          ...((task['trace'] as List<dynamic>?) ?? []).map((t) => _buildTraceItem(context, t)),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildTraceItem(BuildContext context, dynamic item) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    if (item is Map<String, dynamic> && item.containsKey('step')) {
      final stepNum = item['step'];
      final action = item['action'] as String? ?? 'action';
      final reasoning = (item['reasoning'] ?? item['intent'] ?? '') as String;
      final params = (item['params'] as Map<String, dynamic>?) ?? {};
      final result = (item['result'] ?? '') as String;
      final status = (item['status'] ?? 'success') as String;
      final isSuccess = status == 'success' || status == 'approved';

      final Color statusColor = isSuccess ? Colors.green : Colors.red;
      final IconData actionIcon = _getActionIcon(action);

      return Container(
        margin: const EdgeInsets.only(bottom: 10),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF1E293B) : const Color(0xFFF8FAFC),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: isSuccess
                ? Colors.green.withOpacity(0.2)
                : Colors.red.withOpacity(0.25),
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.primary.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      'STEP $stepNum',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                        color: Theme.of(context).colorScheme.primary,
                        letterSpacing: 0.5,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: isDark ? const Color(0xFF334155) : const Color(0xFFE2E8F0),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(actionIcon, size: 12, color: isDark ? Colors.white70 : Colors.black87),
                        const SizedBox(width: 4),
                        Text(
                          action.replaceAll('_', ' ').toUpperCase(),
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: isDark ? Colors.white70 : Colors.black87,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Spacer(),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: statusColor.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          isSuccess ? Icons.check_circle_outline : Icons.cancel_outlined,
                          size: 11,
                          color: statusColor,
                        ),
                        const SizedBox(width: 3),
                        Text(
                          status.toUpperCase(),
                          style: TextStyle(
                            fontSize: 9,
                            fontWeight: FontWeight.w800,
                            color: statusColor,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              if (reasoning.isNotEmpty) ...[
                const SizedBox(height: 8),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.primaryContainer.withOpacity(0.2),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('💡 ', style: TextStyle(fontSize: 12)),
                      Expanded(
                        child: Text(
                          reasoning,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: Theme.of(context).colorScheme.onSurface,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              if (params.isNotEmpty) ...[
                const SizedBox(height: 6),
                Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: Text(
                    'Params: ${_formatParams(params)}',
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 11,
                      color: Theme.of(context).colorScheme.onSurface.withOpacity(0.7),
                    ),
                  ),
                ),
              ],
              if (result.isNotEmpty) ...[
                const SizedBox(height: 4),
                Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: Text(
                    'Outcome: $result',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: statusColor,
                    ),
                  ),
                ),
              ],
              if (item['debug'] is Map) ...[
                const SizedBox(height: 6),
                _buildStepDebugPanel(
                  context,
                  Map<String, dynamic>.from(item['debug'] as Map),
                ),
              ],
            ],
          ),
        ),
      );
    }

    final text = item is Map<String, dynamic>
        ? (item['info']?.toString() ?? jsonEncode(item))
        : item.toString();
    final infoDebug = item is Map && item['debug'] is Map
        ? Map<String, dynamic>.from(item['debug'] as Map)
        : null;
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.info_outline, size: 14, color: Theme.of(context).colorScheme.primary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  text,
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 11,
                    color: Theme.of(context).colorScheme.onSurface.withOpacity(0.85),
                  ),
                ),
              ),
            ],
          ),
          if (infoDebug != null) ...[
            const SizedBox(height: 4),
            _buildStepDebugPanel(
              context,
              infoDebug,
              title: 'Inspect Router / Evaluator Diagnostics',
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildRunSummaryChips(BuildContext context, List<dynamic> trace) {
    String? mode;
    String? personaName;
    String? matchedSkillName;
    String? matchSource;
    String? skillStatus;
    int? scopedCount;
    String? triggerType;
    bool? screenCompression;
    num? runDurationMs;
    num? totalLlmDurationMs;
    double stepLlmSumMs = 0;
    int stepLlmCount = 0;
    double maxStepLlmMs = 0;

    for (final entry in trace) {
      if (entry is! Map) continue;
      mode ??= entry['execution_mode']?.toString();
      personaName ??=
          entry['persona_name']?.toString() ?? entry['persona_id']?.toString();
      matchedSkillName ??= entry['matched_skill_name']?.toString();
      matchSource ??= entry['match_source']?.toString();
      skillStatus ??= entry['skill_match_status']?.toString();
      if (scopedCount == null && entry['scoped_skill_count'] is num) {
        scopedCount = (entry['scoped_skill_count'] as num).toInt();
      }
      triggerType ??= entry['trigger_type']?.toString();
      if (screenCompression == null && entry['screen_compression'] is bool) {
        screenCompression = entry['screen_compression'] as bool;
      }
      if (runDurationMs == null && entry['run_duration_ms'] is num) {
        runDurationMs = entry['run_duration_ms'] as num;
      }
      if (totalLlmDurationMs == null && entry['total_llm_duration_ms'] is num) {
        totalLlmDurationMs = entry['total_llm_duration_ms'] as num;
      }
      if (entry['debug'] is Map) {
        final d = entry['debug'] as Map;
        if (d['llm_duration_ms'] is num) {
          final ms = (d['llm_duration_ms'] as num).toDouble();
          stepLlmSumMs += ms;
          stepLlmCount++;
          if (ms > maxStepLlmMs) maxStepLlmMs = ms;
        }
      }
    }

    final chips = <Widget>[];
    if (mode != null) {
      final modeLabel = switch (mode) {
        'autonomous_routine' => 'Autonomous Routine',
        'sandbox_task' => 'Sandbox Eval',
        _ => 'Direct Task',
      };
      chips.add(_metaPill(context, modeLabel, Colors.indigo));
    }
    if (personaName != null && personaName.isNotEmpty) {
      chips.add(_metaPill(context, 'Persona: $personaName', Colors.teal));
    }
    if (matchedSkillName != null && matchedSkillName.isNotEmpty) {
      final srcSuffix = matchSource != null ? ' ($matchSource)' : '';
      chips.add(_metaPill(
        context,
        'Skill: $matchedSkillName$srcSuffix',
        Colors.green,
      ));
    } else if (skillStatus == 'no_scoped_skills') {
      chips.add(_metaPill(context, '0 Scoped Skills', Colors.grey));
    } else if (skillStatus == 'none') {
      chips.add(_metaPill(
        context,
        'No Skill Matched (${scopedCount ?? 0} checked)',
        Colors.orange,
      ));
    }
    if (triggerType != null && triggerType.isNotEmpty) {
      chips.add(_metaPill(context, 'Trigger: $triggerType', Colors.deepPurple));
    }
    if (screenCompression != null) {
      chips.add(_metaPill(
        context,
        screenCompression ? 'Screen: Compressed' : 'Screen: Full Tree',
        Colors.blueGrey,
      ));
    }
    if (runDurationMs != null && runDurationMs > 0) {
      chips.add(
        _metaPill(context, 'Run: ${_formatDurationMs(runDurationMs)}', Colors.blue),
      );
    }
    final effectiveLlmTotal =
        totalLlmDurationMs ?? (stepLlmCount > 0 ? stepLlmSumMs : null);
    if (effectiveLlmTotal != null &&
        (effectiveLlmTotal > 0 || stepLlmCount > 0)) {
      final detail = stepLlmCount > 0
          ? ' (avg ${_formatDurationMs(stepLlmSumMs / stepLlmCount)}, max ${_formatDurationMs(maxStepLlmMs)})'
          : '';
      chips.add(_metaPill(
        context,
        'LLM: ${_formatDurationMs(effectiveLlmTotal)}$detail',
        Colors.deepOrange,
      ));
    }

    if (chips.isEmpty) return const SizedBox.shrink();
    return Wrap(spacing: 6, runSpacing: 6, children: chips);
  }

  Widget _metaPill(BuildContext context, String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withOpacity(0.12),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withOpacity(0.28)),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }

  Widget _buildStepDebugPanel(
    BuildContext context,
    Map<String, dynamic> debug, {
    String title = 'Prompt, Skill & Screen Diagnostics',
  }) {
    final sections = (debug['injected_sections'] is List)
        ? (debug['injected_sections'] as List).map((e) => e.toString()).toList()
        : const <String>[];
    final recipeDirective = debug['recipe_directive']?.toString() ?? '';
    final prompt = debug['prompt']?.toString() ?? '';
    final screenDump = debug['screen_dump']?.toString() ?? '';
    final rawResponse = debug['raw_response']?.toString() ?? '';
    final offeredSkills = (debug['offered_skills'] is List)
        ? (debug['offered_skills'] as List).map((e) => e.toString()).toList()
        : const <String>[];
    final rejectionReason = debug['rejection_reason']?.toString() ?? '';
    final extractedParams = debug['extracted_parameters'];
    final rawRouter = debug['raw_router_response'];
    final tokens = debug['tokens'];
    final llmDurationMs = debug['llm_duration_ms'];

    return Material(
      type: MaterialType.transparency,
      borderRadius: BorderRadius.circular(8),
      clipBehavior: Clip.antiAlias,
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
        tilePadding: const EdgeInsets.symmetric(horizontal: 4),
        childrenPadding: const EdgeInsets.fromLTRB(4, 0, 4, 6),
        dense: true,
        visualDensity: VisualDensity.compact,
        title: Row(
          children: [
            Icon(
              Icons.bug_report_outlined,
              size: 14,
              color: Theme.of(context).colorScheme.primary,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: Theme.of(context).colorScheme.primary,
                ),
              ),
            ),
            if (llmDurationMs is num) ...[
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.deepOrange.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  'LLM ${_formatDurationMs(llmDurationMs)}',
                  style: const TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: Colors.deepOrange,
                  ),
                ),
              ),
              const SizedBox(width: 6),
            ],
            if (tokens is num && tokens > 0)
              Text(
                '${tokens.toInt()} tok',
                style: TextStyle(
                  fontSize: 10,
                  color: Theme.of(context).colorScheme.onSurface.withOpacity(0.6),
                ),
              ),
          ],
        ),
        children: [
          if (sections.isNotEmpty) ...[
            Align(
              alignment: Alignment.centerLeft,
              child: Wrap(
                spacing: 5,
                runSpacing: 4,
                children: sections
                    .map((s) => _metaPill(context, s, Colors.indigo))
                    .toList(),
              ),
            ),
            const SizedBox(height: 8),
          ],
          if (offeredSkills.isNotEmpty)
            _buildDebugBlock(
              context,
              'SKILLS OFFERED TO ROUTER',
              offeredSkills.join(', '),
            ),
          if (rejectionReason.isNotEmpty)
            _buildDebugBlock(context, 'ROUTER NOTE', rejectionReason),
          if (extractedParams is Map && extractedParams.isNotEmpty)
            _buildDebugBlock(
              context,
              'EXTRACTED SKILL PARAMETERS',
              const JsonEncoder.withIndent('  ').convert(extractedParams),
            ),
          if (rawRouter != null)
            _buildDebugBlock(
              context,
              'RAW ROUTER OUTPUT',
              const JsonEncoder.withIndent('  ').convert(rawRouter),
            ),
          if (recipeDirective.isNotEmpty)
            _buildDebugBlock(context, 'SKILL RECIPE INJECTED', recipeDirective),
          if (prompt.isNotEmpty)
            _buildDebugBlock(context, 'PROMPT SENT TO LLM', prompt),
          if (screenDump.isNotEmpty)
            _buildDebugBlock(context, 'SCREEN DUMP', screenDump),
          if (rawResponse.isNotEmpty)
            _buildDebugBlock(context, 'RAW LLM RESPONSE', rawResponse),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              icon: const Icon(Icons.copy_rounded, size: 13),
              label: const Text('Copy Debug JSON', style: TextStyle(fontSize: 11)),
              onPressed: () {
                final formatted = const JsonEncoder.withIndent('  ').convert(debug);
                Clipboard.setData(ClipboardData(text: formatted));
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Step diagnostics copied to clipboard!')),
                );
              },
            ),
          ),
        ],
      ),
      ),
    );
  }

  static String _formatDurationMs(num ms) {
    final rounded = ms.round();
    if (rounded < 1000) return '${rounded}ms';
    if (rounded < 60000) return '${(rounded / 1000).toStringAsFixed(2)}s';
    final minutes = rounded ~/ 60000;
    final remSeconds = ((rounded % 60000) / 1000).toStringAsFixed(1);
    return '${minutes}m ${remSeconds}s';
  }

  Widget _buildDebugBlock(BuildContext context, String label, String content) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.5,
              color: Theme.of(context).colorScheme.onSurface.withOpacity(0.65),
            ),
          ),
          const SizedBox(height: 3),
          Container(
            constraints: const BoxConstraints(maxHeight: 180),
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: isDark ? const Color(0xFF0F172A) : const Color(0xFFF1F5F9),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: Theme.of(context).colorScheme.onSurface.withOpacity(0.1),
              ),
            ),
            child: SingleChildScrollView(
              child: Text(
                content,
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 10.5,
                  color: Theme.of(context).colorScheme.onSurface.withOpacity(0.9),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  IconData _getActionIcon(String action) {
    switch (action) {
      case 'click_text':
      case 'click_at':
        return Icons.touch_app;
      case 'type_text':
        return Icons.keyboard;
      case 'press_enter':
        return Icons.keyboard_return;
      case 'scroll':
      case 'swipe':
        return Icons.swipe;
      case 'open_app':
        return Icons.open_in_new;
      case 'press_back':
        return Icons.arrow_back;
      case 'press_home':
        return Icons.home;
      case 'evaluator_check':
        return Icons.fact_check_outlined;
      case 'supervised_checkpoint':
        return Icons.security;
      case 'ask_human':
        return Icons.help_outline_rounded;
      case 'notify_user':
        return Icons.notifications_active_outlined;
      case 'done':
        return Icons.check_circle_outline;
      default:
        return Icons.play_arrow;
    }
  }

  String _formatParams(Map<String, dynamic> params) {
    if (params.containsKey('text')) return 'text: "${params['text']}"';
    if (params.containsKey('app_name')) return 'app: "${params['app_name']}"';
    if (params.containsKey('direction')) return 'direction: ${params['direction']}';
    return params.toString();
  }

  Widget _buildStatColumn(String label, String value, {Color? color, required bool isDark}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1E293B) : const Color(0xFFF1F5F9),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: Theme.of(context).colorScheme.onSurface.withOpacity(0.06),
        ),
      ),
      child: Column(
        children: [
          Text(
            value,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w900,
              color: color ?? (isDark ? Colors.white : const Color(0xFF1E293B)),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            label.toUpperCase(),
            style: TextStyle(
              fontSize: 9,
              fontWeight: FontWeight.w800,
              color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
              letterSpacing: 0.5,
            ),
          ),
        ],
      ),
    );
  }
}
