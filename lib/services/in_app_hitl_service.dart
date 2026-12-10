import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../models/hitl_request.dart';
import 'hitl_settings_service.dart';
import 'notification_service.dart';
import 'screen_automation_service.dart';

class InAppPendingPromptInfo {
  final String requestId;
  final String? taskId;
  final HumanInputRequest request;
  final DateTime createdAt;
  final DateTime expiresAt;

  const InAppPendingPromptInfo({
    required this.requestId,
    this.taskId,
    required this.request,
    required this.createdAt,
    required this.expiresAt,
  });
}

class _InAppPendingEntry {
  final InAppPendingPromptInfo info;
  final Completer<HumanInputResponse> completer;
  BuildContext? activeDialogContext;
  bool dialogOpen = false;

  _InAppPendingEntry({
    required this.info,
    required this.completer,
  });
}

/// Root in-app Human-in-the-Loop (HITL) coordinator that works independently
/// of whichever Flutter route (`HomeScreen`, `SkillsPersonasScreen`,
/// `TaskHistoryScreen`, `SettingsScreen`) is currently on top.
class InAppHitlService {
  static final InAppHitlService _instance = InAppHitlService._internal();
  factory InAppHitlService() => _instance;
  InAppHitlService._internal();

  final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();
  final Map<String, _InAppPendingEntry> _pending = {};
  final ValueNotifier<List<InAppPendingPromptInfo>> pendingNotifier =
      ValueNotifier(const []);

  @visibleForTesting
  Future<HumanInputResponse> Function(HumanInputRequest request)?
      promptHandlerForTest;

  @visibleForTesting
  void Function(HumanNotificationRequest request)? notifyHandlerForTest;

  List<InAppPendingPromptInfo> get pendingPrompts =>
      List.unmodifiable(_pending.values.map((e) => e.info));

  bool get hasPendingPrompts => _pending.isNotEmpty;

  @visibleForTesting
  void resetForTest() {
    for (final entry in _pending.values) {
      if (!entry.completer.isCompleted) {
        entry.completer.complete(
          HumanInputResponse.cancelled(channel: 'in_app'),
        );
      }
    }
    _pending.clear();
    promptHandlerForTest = null;
    notifyHandlerForTest = null;
    pendingNotifier.value = const [];
  }

  void _emitPending() {
    pendingNotifier.value =
        List.unmodifiable(_pending.values.map((e) => e.info));
  }

  Future<void> sendHumanNotification(
    HumanNotificationRequest request, {
    void Function(String text)? onChatFeed,
    bool notifyLocally = true,
  }) async {
    if (notifyHandlerForTest != null) {
      notifyHandlerForTest!(request);
    }
    onChatFeed?.call('ℹ️ ${request.message}');
    if (notifyLocally) {
      await NotificationService().showHitlPromptNotification(
        title: request.taskTitle != null && request.taskTitle!.isNotEmpty
            ? 'Agent Update · ${request.taskTitle}'
            : 'PrivateAgent Update',
        body: request.message,
      );
    }
  }

  Future<HumanInputResponse> requestHumanInput(
    HumanInputRequest request, {
    String? taskId,
    bool bringToForeground = true,
    void Function(String text)? speakText,
    bool postLocalNotification = true,
  }) async {
    if (promptHandlerForTest != null) {
      return await promptHandlerForTest!(request);
    }

    final startedAt = DateTime.now();
    final effectiveTimeout = request.timeout > Duration.zero
        ? request.timeout
        : HitlSettingsService().timeoutDuration;
    final expiresAt = startedAt.add(effectiveTimeout);
    final reqWithTimeout = request.copyWith(
      timeout: effectiveTimeout,
      originChannel: 'in_app',
    );
    final completer = Completer<HumanInputResponse>();
    final entry = _InAppPendingEntry(
      info: InAppPendingPromptInfo(
        requestId: reqWithTimeout.id,
        taskId: taskId,
        request: reqWithTimeout,
        createdAt: startedAt,
        expiresAt: expiresAt,
      ),
      completer: completer,
    );
    _pending[reqWithTimeout.id] = entry;
    _emitPending();

    if (postLocalNotification) {
      unawaited(
        NotificationService().showHitlPromptNotification(
          title: reqWithTimeout.taskTitle != null &&
                  reqWithTimeout.taskTitle!.isNotEmpty
              ? 'Input Needed · ${reqWithTimeout.taskTitle}'
              : 'PrivateAgent Needs Input',
          body: reqWithTimeout.question,
          payload: 'hitl:${reqWithTimeout.id}',
        ),
      );
    }

    if (bringToForeground) {
      unawaited(ScreenAutomationService().bringAppToForeground());
      // Allow Activity transition to settle before opening route dialog.
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }

    if (!completer.isCompleted) {
      speakText?.call(reqWithTimeout.question);
      unawaited(showPendingPrompt(reqWithTimeout.id));
    }

    final timer = Timer(effectiveTimeout, () {
      if (!completer.isCompleted) {
        final elapsedMs = DateTime.now().difference(startedAt).inMilliseconds;
        completePrompt(
          reqWithTimeout.id,
          HumanInputResponse.timedOut(
            channel: 'in_app',
            waitDurationMs: elapsedMs,
          ),
        );
      }
    });

    final response = await completer.future;
    timer.cancel();
    _pending.remove(reqWithTimeout.id);
    _emitPending();
    return response;
  }

  /// Displays (or re-opens) the interactive prompt dialog for [requestId] on
  /// the root navigator when an Activity context is mounted.
  Future<void> showPendingPrompt(String requestId) async {
    final entry = _pending[requestId];
    if (entry == null || entry.completer.isCompleted || entry.dialogOpen) {
      return;
    }

    final ctx = navigatorKey.currentState?.overlay?.context ??
        navigatorKey.currentContext;
    if (ctx == null || !ctx.mounted) {
      return;
    }

    entry.dialogOpen = true;
    try {
      final result = await showDialog<HumanInputResponse>(
        context: ctx,
        barrierDismissible: false,
        builder: (dialogContext) {
          entry.activeDialogContext = dialogContext;
          return _InAppHitlDialog(
            info: entry.info,
          );
        },
      );
      entry.activeDialogContext = null;
      entry.dialogOpen = false;
      // If result is non-null, user submitted or explicitly cancelled.
      // If null, user clicked "Answer Later" so it remains open in waitingTasks.
      if (result != null && !entry.completer.isCompleted) {
        final elapsedMs =
            DateTime.now().difference(entry.info.createdAt).inMilliseconds;
        entry.completer.complete(
          HumanInputResponse(
            answered: result.answered,
            timedOut: result.timedOut,
            cancelled: result.cancelled,
            value: result.value,
            approved: result.approved,
            channel: 'in_app',
            waitDurationMs: result.waitDurationMs ?? elapsedMs,
          ),
        );
      }
    } catch (_) {
      entry.activeDialogContext = null;
      entry.dialogOpen = false;
    }
  }

  void completePrompt(String requestId, HumanInputResponse response) {
    final entry = _pending.remove(requestId);
    if (entry == null) return;
    _dismissEntryDialog(entry);
    if (!entry.completer.isCompleted) {
      final elapsedMs =
          DateTime.now().difference(entry.info.createdAt).inMilliseconds;
      entry.completer.complete(
        HumanInputResponse(
          answered: response.answered,
          timedOut: response.timedOut,
          cancelled: response.cancelled,
          value: response.value,
          approved: response.approved,
          channel: response.channel ?? 'in_app',
          waitDurationMs: response.waitDurationMs ?? elapsedMs,
        ),
      );
    }
    _emitPending();
  }

  void cancelPrompt(String requestId) {
    completePrompt(
      requestId,
      HumanInputResponse.cancelled(channel: 'in_app'),
    );
  }

  void cancelPromptsForTask(String taskId) {
    final matchingIds = _pending.values
        .where((e) => e.info.taskId == taskId)
        .map((e) => e.info.requestId)
        .toList();
    for (final id in matchingIds) {
      cancelPrompt(id);
    }
  }

  void cancelAll() {
    final ids = _pending.keys.toList();
    for (final id in ids) {
      cancelPrompt(id);
    }
  }

  void handleNotificationPayload(String? payload) {
    if (payload == null || !payload.startsWith('hitl:')) return;
    final reqId = payload.substring(5).trim();
    if (reqId.isNotEmpty) {
      unawaited(showPendingPrompt(reqId));
    }
  }

  void _dismissEntryDialog(_InAppPendingEntry entry) {
    final dlgCtx = entry.activeDialogContext;
    if (dlgCtx != null && dlgCtx.mounted) {
      entry.activeDialogContext = null;
      entry.dialogOpen = false;
      Navigator.of(dlgCtx).maybePop();
    }
  }
}

class _InAppHitlDialog extends StatefulWidget {
  final InAppPendingPromptInfo info;

  const _InAppHitlDialog({required this.info});

  @override
  State<_InAppHitlDialog> createState() => _InAppHitlDialogState();
}

class _InAppHitlDialogState extends State<_InAppHitlDialog> {
  final TextEditingController _textController = TextEditingController();
  Timer? _countdownTimer;
  Duration _remaining = Duration.zero;
  bool _obscureSensitive = true;
  Uint8List? _decodedScreenshot;

  @override
  void initState() {
    super.initState();
    _obscureSensitive = widget.info.request.sensitive;
    final b64 = widget.info.request.screenshotBase64;
    if (b64 != null && b64.isNotEmpty) {
      try {
        _decodedScreenshot = base64Decode(b64);
      } catch (_) {}
    }
    _updateRemaining();
    _countdownTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _updateRemaining(),
    );
  }

  void _updateRemaining() {
    if (!mounted) return;
    final diff = widget.info.expiresAt.difference(DateTime.now());
    setState(() {
      _remaining = diff.isNegative ? Duration.zero : diff;
    });
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    _textController.dispose();
    super.dispose();
  }

  String _formatRemaining(Duration d) {
    final totalSecs = d.inSeconds;
    final mins = totalSecs ~/ 60;
    final secs = totalSecs % 60;
    return '${mins.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
  }

  void _submitText() {
    final text = _textController.text.trim();
    if (text.isEmpty) return;
    Navigator.pop(
      context,
      HumanInputResponse.answeredValue(
        text,
        approved: widget.info.request.inputType == HumanInputType.confirm
            ? true
            : null,
        channel: 'in_app',
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final req = widget.info.request;
    final theme = Theme.of(context);
    final isConfirm = req.inputType == HumanInputType.confirm;
    final isChoice = req.inputType == HumanInputType.choice;

    return PopScope(
      canPop: false,
      child: AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.amber.withValues(alpha: 0.16),
                shape: BoxShape.circle,
              ),
              child: Icon(
                isConfirm
                    ? Icons.shield_rounded
                    : (isChoice
                        ? Icons.checklist_rounded
                        : Icons.question_answer_rounded),
                color: Colors.amber.shade700,
                size: 20,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    isConfirm
                        ? 'Confirmation Required'
                        : (isChoice ? 'Choose an Option' : 'Input Requested'),
                    style: const TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  if (req.taskTitle != null && req.taskTitle!.isNotEmpty)
                    Text(
                      req.taskTitle!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: theme.colorScheme.primary.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                _formatRemaining(_remaining),
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: theme.colorScheme.primary,
                ),
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  req.question,
                  style: const TextStyle(fontSize: 14, height: 1.4),
                ),
                if (_decodedScreenshot != null) ...[
                  const SizedBox(height: 12),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 200),
                      child: Image.memory(
                        _decodedScreenshot!,
                        fit: BoxFit.contain,
                        errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                      ),
                    ),
                  ),
                ],
                if (isChoice && req.options.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: req.options.map((opt) {
                      return FilledButton.tonal(
                        onPressed: () => Navigator.pop(
                          context,
                          HumanInputResponse.answeredValue(
                            opt,
                            channel: 'in_app',
                          ),
                        ),
                        child: Text(opt),
                      );
                    }).toList(),
                  ),
                ],
                const SizedBox(height: 12),
                TextField(
                  controller: _textController,
                  obscureText: req.sensitive && _obscureSensitive,
                  minLines: 1,
                  maxLines: req.sensitive ? 1 : 3,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => _submitText(),
                  decoration: InputDecoration(
                    labelText: isConfirm
                        ? 'Or type edit / custom instructions'
                        : (isChoice
                            ? 'Or type a custom reply'
                            : (req.sensitive
                                ? 'Enter sensitive value (masked)'
                                : 'Your reply')),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    suffixIcon: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (req.sensitive)
                          IconButton(
                            icon: Icon(
                              _obscureSensitive
                                  ? Icons.visibility_off_rounded
                                  : Icons.visibility_rounded,
                              size: 18,
                            ),
                            onPressed: () => setState(
                              () => _obscureSensitive = !_obscureSensitive,
                            ),
                          ),
                        IconButton(
                          icon: const Icon(Icons.send_rounded, size: 18),
                          tooltip: 'Send reply',
                          onPressed: _submitText,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, null),
            child: const Text('Answer Later'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(
              context,
              HumanInputResponse.cancelled(channel: 'in_app'),
            ),
            child: const Text(
              'Cancel Task',
              style: TextStyle(color: Colors.redAccent),
            ),
          ),
          if (isConfirm) ...[
            OutlinedButton(
              onPressed: () => Navigator.pop(
                context,
                HumanInputResponse.approvedChoice(
                  approved: false,
                  channel: 'in_app',
                ),
              ),
              child: const Text('Reject'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(
                context,
                HumanInputResponse.approvedChoice(
                  approved: true,
                  channel: 'in_app',
                ),
              ),
              child: const Text('Approve'),
            ),
          ] else
            FilledButton(
              onPressed: _submitText,
              child: const Text('Submit'),
            ),
        ],
      ),
    );
  }
}
