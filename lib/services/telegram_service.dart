import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../models/agent_persona.dart';
import '../models/agent_tool.dart';
import '../models/autonomous_routine.dart';
import '../models/chat_message.dart';
import '../models/hitl_request.dart';
import 'action_handler.dart';
import 'agent_tool_registry.dart';
import 'ai_service.dart';
import 'custom_skill_service.dart';
import 'hitl_settings_service.dart';
import 'persona_memory_service.dart';
import 'persona_router_service.dart';
import 'persona_service.dart';
import 'routine_scheduler_service.dart';
import 'routine_service.dart';
import 'screen_automation_service.dart';
import 'task_executor.dart';
import 'task_history_logger.dart';
import 'task_queue_service.dart';
import 'trigger_registry.dart';
import '../models/routine_trigger.dart';

class TelegramService {
  static const int maxMessageChars = 4096;
  static const int maxUploadBytes = 50 * 1024 * 1024; // 50MB Bot API cap
  static const Set<String> _importantProgressActions = {
    'open_app',
    'type_text',
    'click_text',
    'click_at',
    'long_press',
    'lock_screen',
  };

  static TelegramService? _activeInstance;

  @visibleForTesting
  static http.Client Function()? routineNotifyClientFactoryForTest;

  @visibleForTesting
  static Duration routineNotifyRetryDelay = const Duration(milliseconds: 1500);

  static Future<void> _routineNotifyQueue = Future<void>.value();

  @visibleForTesting
  static void resetRoutineNotificationsForTest() {
    _activeInstance = null;
    routineNotifyClientFactoryForTest = null;
    routineNotifyRetryDelay = const Duration(milliseconds: 1500);
    _routineNotifyQueue = Future<void>.value();
  }

  @visibleForTesting
  static Future<void> flushRoutineNotificationQueueForTest() =>
      _routineNotifyQueue;

  final ActionHandler _actionHandler;
  final AiService _aiService;
  final http.Client Function() _clientFactory;
  final bool _hasCustomClientFactory;
  final Duration _confirmationTimeout;
  final bool _hasExplicitConfirmationTimeout;

  String _botToken = '';
  bool _isEnabled = false;
  bool _isPolling = false;
  Timer? _pollingTimer;
  int _lastUpdateId = 0;
  String? _lastActiveChatId;
  bool _autoProceedOnPersonaTimeout = false;
  bool _attachScreenshotOnTaskComplete = false;
  bool _isExecutingCommand = false;
  int _requestGeneration = 0;
  Completer<void>? _activePreQueueCancelCompleter;
  String? _inFlightChatId;
  bool _suppressNextExternalStopObserver = false;
  VoidCallback? _stopObserverDisposer;

  _PendingPersonaSelection? _pendingPersonaSelection;
  final Map<String, _PendingCheckpoint> _pendingCheckpoints = {};
  final Map<String, String> _messageIdToCheckpointId = {};

  final Set<String> _processedMessageIds = {};
  final Set<String> _processedCallbackIds = {};
  final List<Map<String, String>> _telegramConversationHistory = [];

  /// Optional UI callback to display Telegram commands and progress in HomeScreen
  void Function(String role, String text)? onUiMessage;

  TelegramService(
    this._actionHandler,
    this._aiService, {
    http.Client Function()? clientFactory,
    Duration? confirmationTimeout,
  })  : _clientFactory = clientFactory ?? http.Client.new,
        _hasCustomClientFactory = clientFactory != null,
        _confirmationTimeout =
            confirmationTimeout ?? const Duration(minutes: 2),
        _hasExplicitConfirmationTimeout = confirmationTimeout != null {
    _activeInstance = this;
    _ensureStopObserverRegistered();
  }

  http.Client _createClient() {
    if (_hasCustomClientFactory) return _clientFactory();
    return (routineNotifyClientFactoryForTest ?? _clientFactory)();
  }

  void _ensureStopObserverRegistered() {
    _stopObserverDisposer?.call();
    _stopObserverDisposer = TaskQueueService().addStopObserver(
      (clearQueue) => _handleExternalStopSignal(clearQueue: clearQueue),
    );
  }

  String get botToken => _botToken;
  bool get isEnabled => _isEnabled;
  String? get lastActiveChatId => _lastActiveChatId;
  bool get canDeliverHitl =>
      _isEnabled &&
      _botToken.trim().isNotEmpty &&
      (_lastActiveChatId?.trim().isNotEmpty ?? false);
  int get hitlTimeoutMinutes => HitlSettingsService().timeoutMinutes;
  bool get allowHitlScreenshots => HitlSettingsService().allowScreenshots;
  bool get autoProceedOnPersonaTimeout => _autoProceedOnPersonaTimeout;
  bool get attachScreenshotOnTaskComplete => _attachScreenshotOnTaskComplete;
  bool get isBusy =>
      _isExecutingCommand ||
      TaskQueueService().isBusy ||
      RoutineSchedulerService().isRoutineRunning;
  List<Map<String, String>> get telegramHistory =>
      List.unmodifiable(_telegramConversationHistory);
  int get openCheckpointCount => _pendingCheckpoints.length;

  /// Recognizes explicit `/stop`, `/stop all`, and deterministic natural-language
  /// emergency stop requests (`stop`, `stop task`, `cancel task`, `abort`, `clear queue`).
  static ({bool clearQueue})? parseStopIntent(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return null;
    final lower =
        trimmed.toLowerCase().replaceAll(RegExp(r'[!.?]+$'), '').trim();
    final parts = lower.split(RegExp(r'\s+'));
    final firstWord = parts.first.split('@').first;
    final rest = parts.length > 1 ? parts.sublist(1).join(' ') : '';

    if ((firstWord == '/stop' && rest == 'all') ||
        lower == 'stop all' ||
        lower == 'stop all tasks' ||
        lower == 'clear queue' ||
        lower == 'cancel all' ||
        lower == 'cancel queue') {
      return (clearQueue: true);
    }

    if (firstWord == '/stop' ||
        lower == 'stop' ||
        lower == 'stop task' ||
        lower == 'stop current' ||
        lower == 'stop current task' ||
        lower == 'please stop' ||
        lower == 'cancel task' ||
        lower == 'cancel current task' ||
        lower == 'abort' ||
        lower == 'abort task') {
      return (clearQueue: false);
    }
    return null;
  }

  @visibleForTesting
  void configureForTest({
    required String botToken,
    bool isEnabled = true,
    String? lastActiveChatId,
    bool autoProceedOnTimeout = false,
    bool attachScreenshotOnTask = false,
    bool isExecutingCommand = false,
    int? hitlTimeoutMinutes,
    bool? allowHitlScreenshots,
  }) {
    _activeInstance = this;
    _botToken = botToken;
    _isEnabled = isEnabled;
    _lastActiveChatId = lastActiveChatId;
    _autoProceedOnPersonaTimeout = autoProceedOnTimeout;
    _attachScreenshotOnTaskComplete = attachScreenshotOnTask;
    _isExecutingCommand = isExecutingCommand;
    _pendingCheckpoints.clear();
    _messageIdToCheckpointId.clear();
    _pendingPersonaSelection = null;
    if (hitlTimeoutMinutes != null || allowHitlScreenshots != null) {
      HitlSettingsService().configureForTest(
        timeoutMinutes:
            hitlTimeoutMinutes ?? HitlSettingsService.defaultTimeoutMinutes,
        allowScreenshots:
            allowHitlScreenshots ?? HitlSettingsService.defaultAllowScreenshots,
      );
    }
    _ensureStopObserverRegistered();
  }

  /// Races an async pre-queue operation against cancellation so tapping Stop
  /// while PersonaRouter or LLM action planning is running returns `null` immediately.
  Future<T?> _racePreQueue<T>(
    Future<T?> operation,
    int generation,
    Completer<void> cancelCompleter,
  ) async {
    if (generation != _requestGeneration || cancelCompleter.isCompleted) {
      return null;
    }
    final result = await Future.any<T?>([
      operation.then<T?>((v) => v).catchError((Object e, StackTrace st) {
        if (generation != _requestGeneration || cancelCompleter.isCompleted) {
          return null;
        }
        return Future<T?>.error(e, st);
      }),
      cancelCompleter.future.then<T?>((_) => null),
    ]);
    if (generation != _requestGeneration || cancelCompleter.isCompleted) {
      return null;
    }
    return result;
  }

  /// Cancels any active pre-queue Telegram request, persona prompt, or matching
  /// HITL checkpoints. When [clearQueue] is false, preserves checkpoints
  /// belonging to suspended tasks in `TaskQueueService.waitingTasks`.
  bool cancelPendingWork({bool clearQueue = false}) {
    final activeTaskId = TaskQueueService().activeTask?.id;
    final matchingIds = _pendingCheckpoints.values
        .where(
          (cp) =>
              !cp.completer.isCompleted &&
              (clearQueue ||
                  cp.taskId == null ||
                  cp.taskId == activeTaskId),
        )
        .map((cp) => cp.requestId)
        .toList();

    final hadPreQueueWork = _isExecutingCommand ||
        (_pendingPersonaSelection != null &&
            !_pendingPersonaSelection!.completer.isCompleted) ||
        matchingIds.isNotEmpty;

    _requestGeneration++;
    final preCancel = _activePreQueueCancelCompleter;
    if (preCancel != null && !preCancel.isCompleted) {
      preCancel.complete();
    }

    if (_pendingPersonaSelection != null &&
        !_pendingPersonaSelection!.completer.isCompleted) {
      _pendingPersonaSelection!.completer.complete(null);
    }
    for (final reqId in matchingIds) {
      _cancelCheckpointById(reqId);
    }
    _isExecutingCommand = false;
    return hadPreQueueWork;
  }

  void _cancelCheckpointById(String reqId) {
    final pending = _pendingCheckpoints.remove(reqId);
    _messageIdToCheckpointId.removeWhere((_, id) => id == reqId);
    if (pending != null && !pending.completer.isCompleted) {
      pending.completer.complete(
        HumanInputResponse.cancelled(
          channel: 'telegram',
          waitDurationMs:
              DateTime.now().difference(pending.createdAt).inMilliseconds,
        ),
      );
    }
  }

  void _handleExternalStopSignal({bool clearQueue = false}) {
    if (_suppressNextExternalStopObserver) return;
    final activeTaskId = TaskQueueService().activeTask?.id;
    String? checkpointChatId;
    for (final cp in _pendingCheckpoints.values) {
      if (clearQueue || cp.taskId == null || cp.taskId == activeTaskId) {
        checkpointChatId = cp.chatId;
        break;
      }
    }
    final notifyChatId =
        _inFlightChatId ?? (_pendingPersonaSelection?.chatId ?? checkpointChatId);
    final interruptedPreQueue = cancelPendingWork(clearQueue: clearQueue);

    if (interruptedPreQueue) {
      final targetChatId = notifyChatId ?? _lastActiveChatId;
      if (targetChatId != null && targetChatId.isNotEmpty) {
        onUiMessage?.call(
          'assistant',
          '🛑 [Telegram] Pending request cancelled from device.',
        );
        unawaited(
          _sendMessage(
            targetChatId,
            clearQueue
                ? '🛑 Pending Telegram request cancelled and queue cleared from device.'
                : '🛑 Pending Telegram request cancelled from device.',
          ),
        );
      }
      if (!TaskQueueService().isBusy) {
        unawaited(
          ScreenAutomationService().stopExecutionMode(returnToListener: true),
        );
      }
    }
  }

  @visibleForTesting
  Future<void> handleIncomingMessageForTest(
    String chatId,
    String text, {
    String? messageId,
    String? replyToMessageId,
  }) =>
      _handleIncomingMessage(
        chatId,
        text,
        messageId: messageId,
        replyToMessageId: replyToMessageId,
      );

  @visibleForTesting
  Future<void> handleIncomingCallbackForTest(
    String callbackId,
    String chatId,
    String messageId,
    String data,
  ) =>
      _handleCallbackQuery(callbackId, chatId, messageId, data);

  /// Splits long text cleanly along newline/space boundaries within Telegram's 4096-char limit.
  static List<String> chunkMessage(
    String text, {
    int maxLength = maxMessageChars,
  }) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return const [];
    if (trimmed.length <= maxLength) return [trimmed];

    final chunks = <String>[];
    var remaining = trimmed;

    while (remaining.length > maxLength) {
      var splitAt = -1;
      final window = remaining.substring(0, maxLength);

      final paraBreak = window.lastIndexOf('\n\n');
      if (paraBreak > maxLength ~/ 3) {
        splitAt = paraBreak;
      } else {
        final lineBreak = window.lastIndexOf('\n');
        if (lineBreak > maxLength ~/ 3) {
          splitAt = lineBreak;
        } else {
          final spaceBreak = window.lastIndexOf(' ');
          if (spaceBreak > maxLength ~/ 3) {
            splitAt = spaceBreak;
          }
        }
      }

      if (splitAt <= 0) {
        splitAt = maxLength;
      }

      final part = remaining.substring(0, splitAt).trimRight();
      if (part.isNotEmpty) chunks.add(part);
      remaining = remaining.substring(splitAt).trimLeft();
    }

    if (remaining.isNotEmpty) chunks.add(remaining);
    return chunks;
  }

  Future<void> init() async {
    _activeInstance = this;
    _ensureStopObserverRegistered();
    await HitlSettingsService().init();
    final prefs = await SharedPreferences.getInstance();
    _botToken = prefs.getString('telegram_bot_token') ?? '';
    _isEnabled = prefs.getBool('telegram_enabled') ?? false;
    _lastActiveChatId = prefs.getString('telegram_last_chat_id');
    _autoProceedOnPersonaTimeout =
        prefs.getBool('telegram_auto_proceed_persona_timeout') ?? false;
    _attachScreenshotOnTaskComplete =
        prefs.getBool('telegram_attach_task_screenshot') ?? false;

    final scheduler = RoutineSchedulerService();
    scheduler.onTelegramMessageCallback = (
      chatId,
      text, {
      String? messageId,
      String? replyToMessageId,
    }) {
      unawaited(
        _handleIncomingMessage(
          chatId,
          text,
          messageId: messageId,
          replyToMessageId: replyToMessageId,
        ),
      );
    };
    scheduler.onTelegramCallbackCallback =
        (callbackId, chatId, messageId, data) {
      unawaited(_handleCallbackQuery(callbackId, chatId, messageId, data));
    };

    if (_isEnabled && _botToken.isNotEmpty) {
      await startPolling();
    }
  }

  /// Drain any pending Telegram messages and callback queries queued natively before Dart was ready.
  Future<void> checkPendingMessages() async {
    final screenService = ScreenAutomationService();
    final pendingList = await screenService.getPendingTelegramMessages();
    for (final pendingMsg in pendingList) {
      final cId = pendingMsg['chatId'];
      final msgText = pendingMsg['text'];
      final msgId = pendingMsg['messageId'];
      final replyToMsgId = pendingMsg['replyToMessageId'];
      if (cId != null &&
          msgText != null &&
          cId.isNotEmpty &&
          msgText.isNotEmpty) {
        unawaited(
          _handleIncomingMessage(
            cId,
            msgText,
            messageId: msgId,
            replyToMessageId: replyToMsgId,
          ),
        );
      }
    }

    final pendingCallbacks = await screenService.getPendingTelegramCallbacks();
    for (final cb in pendingCallbacks) {
      final cbId = cb['callbackId'] ?? '';
      final cId = cb['chatId'] ?? '';
      final mId = cb['messageId'] ?? '';
      final data = cb['data'] ?? '';
      if (cbId.isNotEmpty && cId.isNotEmpty && data.isNotEmpty) {
        unawaited(_handleCallbackQuery(cbId, cId, mId, data));
      }
    }
  }

  Future<void> saveSettings({
    required String botToken,
    required bool isEnabled,
    String? chatId,
    bool clearChatId = false,
    bool? autoProceedOnPersonaTimeout,
    bool? attachScreenshotOnTaskComplete,
    int? hitlTimeoutMinutes,
    bool? allowHitlScreenshots,
  }) async {
    final credentialsChanged = _botToken != botToken || _isEnabled != isEnabled;
    _botToken = botToken;
    _isEnabled = isEnabled;
    if (clearChatId) {
      _lastActiveChatId = null;
    } else if (chatId != null && chatId.trim().isNotEmpty) {
      _lastActiveChatId = chatId.trim();
    }
    if (autoProceedOnPersonaTimeout != null) {
      _autoProceedOnPersonaTimeout = autoProceedOnPersonaTimeout;
    }
    if (attachScreenshotOnTaskComplete != null) {
      _attachScreenshotOnTaskComplete = attachScreenshotOnTaskComplete;
    }
    if (hitlTimeoutMinutes != null || allowHitlScreenshots != null) {
      await HitlSettingsService().saveSettings(
        timeoutMinutes: hitlTimeoutMinutes,
        allowScreenshots: allowHitlScreenshots,
      );
    }

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('telegram_bot_token', _botToken);
    await prefs.setBool('telegram_enabled', _isEnabled);
    if (_lastActiveChatId != null && _lastActiveChatId!.isNotEmpty) {
      await prefs.setString('telegram_last_chat_id', _lastActiveChatId!);
    } else if (clearChatId) {
      await prefs.remove('telegram_last_chat_id');
    }
    if (autoProceedOnPersonaTimeout != null) {
      await prefs.setBool(
        'telegram_auto_proceed_persona_timeout',
        autoProceedOnPersonaTimeout,
      );
    }
    if (attachScreenshotOnTaskComplete != null) {
      await prefs.setBool(
        'telegram_attach_task_screenshot',
        attachScreenshotOnTaskComplete,
      );
    }

    if (_isEnabled && _botToken.isNotEmpty) {
      await startPolling(forceReload: credentialsChanged);
    } else {
      stopPolling();
    }
  }

  Future<void> startPolling({bool forceReload = false}) async {
    if (_isPolling && !forceReload) return;
    _isPolling = true;
    await ScreenAutomationService().startBackgroundService(
      botToken: _botToken,
      telegramEnabled: _isEnabled,
    );
    if (forceReload) {
      await ScreenAutomationService().reloadTelegramPoller(
        botToken: _botToken,
        telegramEnabled: _isEnabled,
      );
    }
  }

  void stopPolling() {
    _isPolling = false;
    _pollingTimer?.cancel();
    ScreenAutomationService().reloadTelegramPoller(
      botToken: _botToken,
      telegramEnabled: false,
    );
  }

  /// Resolves the Telegram chat ID for HITL prompts and notifications.
  Future<String?> _resolveHitlChatId() async {
    final active = _inFlightChatId?.trim();
    if (active != null && active.isNotEmpty) return active;
    final cached = _lastActiveChatId?.trim();
    if (cached != null && cached.isNotEmpty) return cached;
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString('telegram_last_chat_id')?.trim();
      if (saved != null && saved.isNotEmpty) {
        _lastActiveChatId = saved;
        return saved;
      }
    } catch (_) {}
    return null;
  }

  Duration _resolveHitlTimeout(Duration requestTimeout) {
    if (requestTimeout !=
        const Duration(minutes: HitlSettingsService.defaultTimeoutMinutes)) {
      return requestTimeout;
    }
    return HitlSettingsService().timeoutDuration;
  }

  static String _escapeMd(String text) {
    return text
        .replaceAll('*', '∗')
        .replaceAll('_', '\\_')
        .replaceAll('`', '\'')
        .replaceAll('[', '(')
        .replaceAll(']', ')');
  }

  static String _formatDurationShort(Duration d) {
    if (d.inMinutes >= 60) {
      final hours = d.inHours;
      final mins = d.inMinutes % 60;
      return mins == 0 ? '${hours}h' : '${hours}h ${mins}m';
    }
    if (d.inMinutes >= 1) {
      return '${d.inMinutes}m';
    }
    return '${d.inSeconds.clamp(1, 59)}s';
  }

  void _removeCheckpoint(String reqId) {
    _pendingCheckpoints.remove(reqId);
    _messageIdToCheckpointId.removeWhere((_, id) => id == reqId);
  }

  /// Request approval from user via Telegram for supervised checkpoints or skill confirmations.
  Future<bool> requestConfirmation(String prompt) async {
    final response = await requestHumanInput(
      HumanInputRequest(
        question: prompt,
        inputType: HumanInputType.confirm,
        originChannel: 'telegram',
      ),
    );
    return response.answered && response.approved == true;
  }

  /// Requests structured human input (`confirm`, `choice`, or `text`) via Telegram.
  /// Tracks outgoing message IDs so `reply_to_message.message_id` routes replies
  /// cleanly even when multiple suspended tasks have open checkpoints.
  Future<HumanInputResponse> requestHumanInput(
    HumanInputRequest request,
  ) async {
    final chatId = await _resolveHitlChatId();
    if (!_isEnabled || _botToken.trim().isEmpty || chatId == null || chatId.isEmpty) {
      return HumanInputResponse.cancelled(
        channel: 'telegram',
        waitDurationMs: 0,
      );
    }

    final reqId = request.id.length <= 32
        ? request.id
        : 'cp_${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
    final taskId = TaskQueueService().currentTaskId;
    final effectiveTimeout = _resolveHitlTimeout(request.timeout);
    final createdAt = DateTime.now();
    final completer = Completer<HumanInputResponse>();
    final pending = _PendingCheckpoint(
      requestId: reqId,
      chatId: chatId,
      taskId: taskId,
      request: request,
      completer: completer,
      createdAt: createdAt,
    );
    _pendingCheckpoints[reqId] = pending;

    if (request.includeScreenshot &&
        allowHitlScreenshots &&
        request.screenshotBase64 != null &&
        request.screenshotBase64!.trim().isNotEmpty) {
      try {
        final bytes = base64Decode(request.screenshotBase64!);
        final photoRes = await sendPhotoBytesTrackingId(
          chatId,
          bytes,
          filename: 'hitl_${DateTime.now().millisecondsSinceEpoch}.jpg',
          caption:
              '📷 Context for "${_truncate(request.taskTitle ?? "Agent Task", 80)}"',
        );
        if (photoRes.ok &&
            photoRes.messageId != null &&
            photoRes.messageId!.isNotEmpty) {
          pending.promptMessageIds.add(photoRes.messageId!);
          _messageIdToCheckpointId[photoRes.messageId!] = reqId;
        }
      } catch (e) {
        developer.log(
          'Failed to upload HITL screenshot: $e',
          name: 'TelegramService',
        );
      }
    }

    final promptText = _buildHitlPromptText(request, effectiveTimeout);
    final replyMarkup = _buildHitlReplyMarkup(reqId, request);
    final sentIds = await _sendMessageTrackingIds(
      chatId,
      promptText,
      parseMode: 'Markdown',
      replyMarkup: replyMarkup,
    );

    if (sentIds == null) {
      _removeCheckpoint(reqId);
      return HumanInputResponse.cancelled(
        channel: 'telegram',
        waitDurationMs: DateTime.now().difference(createdAt).inMilliseconds,
      );
    }

    for (final msgId in sentIds) {
      pending.promptMessageIds.add(msgId);
      _messageIdToCheckpointId[msgId] = reqId;
    }
    if (sentIds.isNotEmpty) {
      pending.primaryMessageId = sentIds.last;
    }

    final timer = Timer(effectiveTimeout, () {
      if (!completer.isCompleted) {
        _removeCheckpoint(reqId);
        completer.complete(
          HumanInputResponse.timedOut(
            channel: 'telegram',
            waitDurationMs:
                DateTime.now().difference(createdAt).inMilliseconds,
          ),
        );
        final primaryId = pending.primaryMessageId;
        final timeoutText =
            '⌛ Input request timed out after ${_formatDurationShort(effectiveTimeout)}; action skipped.';
        if (primaryId != null && primaryId.isNotEmpty) {
          unawaited(_editMessageText(chatId, primaryId, timeoutText));
        } else {
          unawaited(_sendMessage(chatId, timeoutText));
        }
      }
    });

    try {
      return await completer.future;
    } finally {
      timer.cancel();
      _removeCheckpoint(reqId);
    }
  }

  String _buildHitlPromptText(
    HumanInputRequest request,
    Duration effectiveTimeout,
  ) {
    final buf = StringBuffer();
    switch (request.inputType) {
      case HumanInputType.confirm:
        buf.writeln('⚠️ *CONFIRMATION REQUIRED*');
        break;
      case HumanInputType.choice:
        buf.writeln('❓ *CHOOSE AN OPTION*');
        break;
      case HumanInputType.text:
        buf.writeln('💬 *INPUT NEEDED*');
        break;
    }
    final title = request.taskTitle?.trim() ?? '';
    if (title.isNotEmpty) {
      buf.writeln('📌 *Task:* ${_escapeMd(_truncate(title, 90))}');
    }
    buf.writeln();
    buf.writeln(_escapeMd(request.question));

    if (request.inputType == HumanInputType.choice &&
        request.options.isNotEmpty) {
      buf.writeln();
      for (int i = 0; i < request.options.length; i++) {
        buf.writeln('${i + 1}. ${_escapeMd(request.options[i])}');
      }
    }

    if (request.sensitive) {
      buf.writeln();
      buf.writeln(
        '🔒 _Sensitive input (e.g. OTP/code) — reply here or swipe-reply to this message. Secret value is redacted from logs._',
      );
    }

    buf.writeln();
    switch (request.inputType) {
      case HumanInputType.confirm:
        buf.write('Tap a button below or reply YES / NO:');
        break;
      case HumanInputType.choice:
        buf.write(
          'Tap an option below, reply with its number/text, or swipe-reply to this message:',
        );
        break;
      case HumanInputType.text:
        buf.write(
          'Reply with your response (or swipe-reply to this message if multiple tasks are waiting):',
        );
        break;
    }
    buf.write('\n⏱ _Waiting up to ${_formatDurationShort(effectiveTimeout)}_');
    return buf.toString();
  }

  Map<String, dynamic> _buildHitlReplyMarkup(
    String reqId,
    HumanInputRequest request,
  ) {
    final rows = <List<Map<String, String>>>[];
    switch (request.inputType) {
      case HumanInputType.confirm:
        rows.add([
          {'text': '✅ Approve', 'callback_data': 'confirm_approve:$reqId'},
          {'text': '❌ Reject', 'callback_data': 'confirm_reject:$reqId'},
        ]);
        break;
      case HumanInputType.choice:
        for (int i = 0; i < request.options.length; i += 2) {
          final row = <Map<String, String>>[];
          row.add({
            'text': _truncate(request.options[i], 32),
            'callback_data': 'hitl_choice:$reqId:$i',
          });
          if (i + 1 < request.options.length) {
            row.add({
              'text': _truncate(request.options[i + 1], 32),
              'callback_data': 'hitl_choice:$reqId:${i + 1}',
            });
          }
          rows.add(row);
        }
        rows.add([
          {'text': '✖️ Cancel Wait', 'callback_data': 'hitl_cancel:$reqId'},
        ]);
        break;
      case HumanInputType.text:
        rows.add([
          {'text': '✖️ Cancel Wait', 'callback_data': 'hitl_cancel:$reqId'},
        ]);
        break;
    }
    return {'inline_keyboard': rows};
  }

  /// Sends a non-blocking update message (and optional screenshot) to Telegram.
  Future<bool> sendHumanNotification(
    HumanNotificationRequest notification,
  ) async {
    final chatId = await _resolveHitlChatId();
    if (!_isEnabled || _botToken.trim().isEmpty || chatId == null || chatId.isEmpty) {
      return false;
    }

    final title = notification.taskTitle?.trim() ?? '';
    final titleLine =
        title.isNotEmpty ? '📌 *${_escapeMd(_truncate(title, 90))}*\n' : '';
    final msgText =
        '🔔 *Agent Update*\n$titleLine\n${_escapeMd(notification.message)}';
    final ok = await _sendMessage(chatId, msgText, parseMode: 'Markdown');

    if (notification.includeScreenshot &&
        allowHitlScreenshots &&
        notification.screenshotBase64 != null &&
        notification.screenshotBase64!.trim().isNotEmpty) {
      try {
        final bytes = base64Decode(notification.screenshotBase64!);
        await sendPhotoBytes(
          chatId,
          bytes,
          filename: 'notify_${DateTime.now().millisecondsSinceEpoch}.jpg',
          caption: '📷 ${_truncate(notification.message, 200)}',
        );
      } catch (e) {
        developer.log(
          'Failed to send notification screenshot: $e',
          name: 'TelegramService',
        );
      }
    }
    return ok;
  }

  /// Sends a brief Telegram acknowledgment when a suspended task or routine
  /// reacquires the screen.
  static Future<void> notifyHitlResumed({
    required String routineName,
    String? message,
  }) {
    final text = message ??
        '⏳ Response received, resuming "${_truncate(routineName, 70)}"...';
    final active = _activeInstance;
    if (active != null &&
        active._isEnabled &&
        active._botToken.trim().isNotEmpty) {
      final chatId = active._inFlightChatId?.trim().isNotEmpty == true
          ? active._inFlightChatId!.trim()
          : active._lastActiveChatId?.trim();
      if (chatId != null && chatId.isNotEmpty) {
        return active._sendMessage(chatId, text).then((_) {});
      }
    }
    return _enqueueRoutineNotification(() async {
      final target = await _resolveRoutineNotificationTarget();
      if (!target.isEnabled ||
          target.botToken.isEmpty ||
          target.chatId.isEmpty) {
        return;
      }
      await _postRoutineNotificationText(
        botToken: target.botToken,
        chatId: target.chatId,
        message: text,
      );
    });
  }

  /// Yields the [TaskQueueService] screen slot while waiting for a Telegram reply,
  /// releases wake/execution locks while suspended, and restores execution mode
  /// when the resumed task reacquires the slot.
  Future<HumanInputResponse> suspendQueuedTaskForHumanInput(
    HumanInputRequest request,
    Future<HumanInputResponse> Function() waitFn, {
    String keepAwakeOwner = 'telegram_service',
    String? resumeLabel,
  }) async {
    final screenService = ScreenAutomationService();
    return await TaskQueueService().awaitWhileYieldingScreen<HumanInputResponse>(
      waitFn: waitFn,
      onCancelledFallback: () => HumanInputResponse.cancelled(
        channel: 'telegram',
        waitDurationMs: 0,
      ),
      waitingReason: 'Waiting for Telegram reply',
      checkpointId: request.id,
      expiresAt: DateTime.now().add(_resolveHitlTimeout(request.timeout)),
      hitlQuestion: request.question,
      hitlOrigin: 'telegram',
      onCancelWaiting: () {
        _cancelCheckpointById(request.id);
        _actionHandler.cancelTask();
      },
      onYielded: () async {
        await screenService.setTaskKeepAwake(false, owner: keepAwakeOwner);
        await screenService.setTaskKeepAwake(false, owner: 'fgs_execution');
        if (!TaskQueueService().isBusy &&
            !RoutineSchedulerService().isRoutineRunning) {
          await screenService.setKeepScreenOn(false);
          await screenService.stopExecutionMode(returnToListener: true);
        }
      },
      onResuming: (response) async {
        if (!response.cancelled && !response.timedOut) {
          await screenService.wakeScreen();
          final title = _truncate(
            resumeLabel ?? request.taskTitle ?? 'Resuming task',
            60,
          );
          await screenService.startExecutionMode('Resuming: $title');
          await screenService.setTaskKeepAwake(true, owner: keepAwakeOwner);
          final label = resumeLabel ?? request.taskTitle;
          if (label != null && label.trim().isNotEmpty) {
            unawaited(
              TelegramService.notifyHitlResumed(routineName: label),
            );
          }
        }
      },
    );
  }

  Future<void> _handleCallbackQuery(
    String callbackId,
    String chatId,
    String messageId,
    String data,
  ) async {
    if (callbackId.isNotEmpty && !_processedCallbackIds.add(callbackId)) {
      return;
    }
    if (_processedCallbackIds.length > 200) {
      _processedCallbackIds.remove(_processedCallbackIds.first);
    }

    _lastActiveChatId = chatId;
    if (chatId.isNotEmpty) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('telegram_last_chat_id', chatId);
      } catch (_) {}
    }
    unawaited(answerCallbackQuery(callbackId));

    final parts = data.split(':');
    final action = parts.first;

    if (action == 'pc' ||
        action == 'pp' ||
        action == 'persona_confirm' ||
        action == 'persona_pick') {
      if (parts.length >= 3) {
        final reqId = parts[1];
        final target = parts.sublist(2).join(':');
        final pending = _pendingPersonaSelection;
        if (pending != null &&
            pending.requestId == reqId &&
            !pending.completer.isCompleted) {
          final optionIndex = int.tryParse(target);
          final AgentPersona chosen = (optionIndex != null &&
                  optionIndex >= 0 &&
                  optionIndex < pending.options.length)
              ? pending.options[optionIndex]
              : (PersonaService().getPersonaById(target) ??
                  pending.suggestedPersona);
          pending.completer.complete(chosen);
          await _editMessageText(
            chatId,
            messageId,
            '🎭 Using persona: *${chosen.name}*',
          );
          return;
        }
      }
    } else if (action == 'px' || action == 'persona_cancel') {
      if (parts.length >= 2) {
        final reqId = parts[1];
        final pending = _pendingPersonaSelection;
        if (pending != null &&
            pending.requestId == reqId &&
            !pending.completer.isCompleted) {
          pending.completer.complete(null);
          await _editMessageText(chatId, messageId, '❌ Task cancelled.');
          return;
        }
      }
    } else if (action == 'confirm_approve' || action == 'confirm_reject') {
      if (parts.length >= 2) {
        final reqId = parts[1];
        final pending = _pendingCheckpoints[reqId];
        if (pending != null && !pending.completer.isCompleted) {
          final approved = action == 'confirm_approve';
          _removeCheckpoint(reqId);
          pending.completer.complete(
            HumanInputResponse.approvedChoice(
              approved: approved,
              channel: 'telegram',
              waitDurationMs: DateTime.now()
                  .difference(pending.createdAt)
                  .inMilliseconds,
            ),
          );
          await _editMessageText(
            chatId,
            messageId,
            approved
                ? '✅ Action approved. Continuing...'
                : '❌ Action rejected. Skipping.',
          );
          return;
        }
      }
    } else if (action == 'hitl_choice' && parts.length >= 3) {
      final reqId = parts[1];
      final idx = int.tryParse(parts[2]);
      final pending = _pendingCheckpoints[reqId];
      if (pending != null &&
          !pending.completer.isCompleted &&
          idx != null &&
          idx >= 0 &&
          idx < pending.request.options.length) {
        final chosen = pending.request.options[idx];
        _removeCheckpoint(reqId);
        pending.completer.complete(
          HumanInputResponse.answeredValue(
            chosen,
            channel: 'telegram',
            waitDurationMs:
                DateTime.now().difference(pending.createdAt).inMilliseconds,
          ),
        );
        final ack = pending.request.sensitive
            ? '🔒 Choice recorded (redacted). Resuming...'
            : '✅ Selected: "$chosen". Resuming...';
        await _editMessageText(chatId, messageId, ack);
        return;
      }
    } else if (action == 'hitl_cancel' && parts.length >= 2) {
      final reqId = parts[1];
      final pending = _pendingCheckpoints[reqId];
      if (pending != null && !pending.completer.isCompleted) {
        _removeCheckpoint(reqId);
        pending.completer.complete(
          HumanInputResponse.cancelled(
            channel: 'telegram',
            waitDurationMs:
                DateTime.now().difference(pending.createdAt).inMilliseconds,
          ),
        );
        await _editMessageText(chatId, messageId, '🛑 Input request cancelled.');
        return;
      }
    } else if (action == 'persona_mode' && parts.length >= 2 && parts[1] == 'auto') {
      await PersonaService().setAutoPersonaMode(true);
      await _editMessageText(
        chatId,
        messageId,
        '🤖 Switched to *Auto-Select Persona* mode.',
      );
      return;
    } else if (action == 'persona_pin' && parts.length >= 2) {
      final pid = parts.sublist(1).join(':');
      final p = PersonaService().getPersonaById(pid);
      if (p != null) {
        await PersonaService().pinPersona(p.id);
        await _editMessageText(
          chatId,
          messageId,
          '📌 Pinned persona: *${p.name}* (use `/persona auto` to restore smart routing).',
        );
      }
      return;
    } else if (action == 'routine_run' && parts.length >= 2) {
      final rId = parts.sublist(1).join(':');
      await _triggerRoutineFromTelegram(chatId, rId);
      return;
    } else if (action == 'routine_toggle' && parts.length >= 2) {
      final rId = parts.sublist(1).join(':');
      await RoutineService().init();
      final routine = RoutineService().getRoutineById(rId);
      if (routine != null) {
        final next = !routine.isEnabled;
        await RoutineService().toggleRoutine(rId, next);
        await RoutineSchedulerService().syncAllSchedules();
        await _sendMessage(
          chatId,
          '${next ? '🟢 Enabled' : '⚪ Disabled'} routine *${routine.name}*.',
          parseMode: 'Markdown',
        );
      }
      return;
    } else if (action == 'queue_stop_current') {
      await _handleStopRequest(chatId, clearQueue: false);
      return;
    } else if (action == 'queue_stop_all') {
      await _handleStopRequest(chatId, clearQueue: true);
      return;
    }
  }

  Future<void> _handleIncomingMessage(
    String chatId,
    String text, {
    String? messageId,
    String? replyToMessageId,
  }) async {
    if (messageId != null && messageId.isNotEmpty) {
      if (!_processedMessageIds.add(messageId)) {
        return;
      }
      if (_processedMessageIds.length > 200) {
        _processedMessageIds.remove(_processedMessageIds.first);
      }
    }

    _lastActiveChatId = chatId;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('telegram_last_chat_id', chatId);
    } catch (_) {}

    final trimmed = text.trim();
    if (trimmed.isEmpty) return;

    // 1. Resolve targeted swipe-reply against an open HITL checkpoint via reply_to_message.
    final replyRef = replyToMessageId?.trim();
    if (replyRef != null && replyRef.isNotEmpty && !trimmed.startsWith('/')) {
      final reqId = _messageIdToCheckpointId[replyRef];
      final targeted = reqId != null ? _pendingCheckpoints[reqId] : null;
      if (targeted != null && !targeted.completer.isCompleted) {
        final resolved = await _tryResolveCheckpointWithText(
          chatId,
          targeted,
          trimmed,
          explicitReply: true,
        );
        if (resolved) {
          await _clearFgsExecutionIfIdle();
          return;
        }
      }
    }

    // 2. Resolve any pending persona confirmation text fallback
    if (_pendingPersonaSelection != null &&
        !_pendingPersonaSelection!.completer.isCompleted &&
        !trimmed.startsWith('/')) {
      final pending = _pendingPersonaSelection!;
      final lower = trimmed.toLowerCase();
      if (lower == 'yes' || lower == 'y' || lower == 'ok' || lower == 'confirm') {
        pending.completer.complete(pending.suggestedPersona);
        await _sendMessage(
          chatId,
          '🎭 Confirmed persona: *${pending.suggestedPersona.name}*',
          parseMode: 'Markdown',
        );
        return;
      }
      if (lower == 'no' || lower == 'cancel' || lower == 'stop') {
        pending.completer.complete(null);
        await _sendMessage(chatId, '❌ Request cancelled.');
        return;
      }
      final livePersonas = PersonaService().getAllPersonas();
      final idx = int.tryParse(lower);
      if (idx != null && idx >= 1 && idx <= livePersonas.length) {
        final chosen = livePersonas[idx - 1];
        pending.completer.complete(chosen);
        await _sendMessage(
          chatId,
          '🔄 Selected persona: *${chosen.name}*',
          parseMode: 'Markdown',
        );
        return;
      }
      final byName = PersonaService().findPersonaByQuery(trimmed);
      if (byName != null) {
        pending.completer.complete(byName);
        await _sendMessage(
          chatId,
          '🔄 Selected persona: *${byName.name}*',
          parseMode: 'Markdown',
        );
        return;
      }
    }

    // 3. Immediate Stop Handling (slash commands & natural-language stop)
    final stopIntent = parseStopIntent(trimmed);
    if (stopIntent != null) {
      await _handleStopRequest(chatId, clearQueue: stopIntent.clearQueue);
      return;
    }

    // 4. Slash Commands
    if (trimmed.startsWith('/')) {
      final handled = await _handleSlashCommand(chatId, trimmed);
      if (handled) return;
    }

    // 4.5 Resolve open HITL checkpoint from plain-text reply (when user didn't
    //     explicitly swipe-reply and did not invoke a stop/slash command).
    final openForChat = _pendingCheckpoints.values
        .where((cp) => cp.chatId == chatId && !cp.completer.isCompleted)
        .toList();
    if (openForChat.isNotEmpty) {
      for (final candidate in openForChat.reversed) {
        final resolved = await _tryResolveCheckpointWithText(
          chatId,
          candidate,
          trimmed,
          explicitReply: false,
        );
        if (resolved) {
          await _clearFgsExecutionIfIdle();
          return;
        }
      }
    }

    // 5. Interactive Guard (only block overlapping pre-queue confirmation/routing calls;
    //    tasks already executing in TaskQueueService allow new requests to enqueue FIFO)
    if (_isExecutingCommand) {
      await _sendMessage(
        chatId,
        '⏳ Another request is currently running or awaiting confirmation. Wait a moment or send `/stop` (or "stop") to cancel.',
        parseMode: 'Markdown',
      );
      return;
    }

    _ensureStopObserverRegistered();
    _isExecutingCommand = true;
    final int reqGen = ++_requestGeneration;
    final Completer<void> preQueueCancel = Completer<void>();
    _activePreQueueCancelCompleter = preQueueCancel;
    _inFlightChatId = chatId;
    onUiMessage?.call('user', '📩 [Telegram] $trimmed');
    unawaited(sendChatAction(chatId, 'typing'));

    final screenService = ScreenAutomationService();
    bool screenElevated = false;
    bool wasLockedInitially = false;
    bool deliberatelyLocked = false;

    try {
      await PersonaService().init();
      await CustomSkillService().init();
      await RoutineService().init();
      if (reqGen != _requestGeneration || preQueueCancel.isCompleted) return;

      // 6. Determine Persona & Ecosystem Intent
      final router = PersonaRouterService(_aiService);
      final decision = await _racePreQueue(
        router.resolveRequest(trimmed),
        reqGen,
        preQueueCancel,
      );
      if (decision == null ||
          reqGen != _requestGeneration ||
          preQueueCancel.isCompleted) {
        return;
      }

      AgentPersona chosenPersona = decision.persona;

      // 7. Ask user confirmation via Inline Keyboard if auto-selected and non-trivial
      final livePersonas = PersonaService().getAllPersonas();
      if (decision.wasAutoSelected &&
          !decision.isTrivialChat &&
          livePersonas.length > 1) {
        final confirmed = await _promptPersonaConfirmation(
          chatId: chatId,
          decision: decision,
          allPersonas: livePersonas,
        );
        if (reqGen != _requestGeneration || preQueueCancel.isCompleted) {
          return;
        }
        if (confirmed == null) {
          onUiMessage?.call('assistant', '❌ [Telegram] Cancelled by user.');
          return;
        }
        chosenPersona = confirmed;
      }

      // 8. Routine Intent Execution / Toggle
      if (decision.intentType == EcosystemIntentType.routine &&
          decision.matchedRoutineId != null) {
        final routine =
            RoutineService().getRoutineById(decision.matchedRoutineId!);
        if (routine != null) {
          if (decision.routineAction == 'enable' ||
              decision.routineAction == 'disable') {
            final enable = decision.routineAction == 'enable';
            await RoutineService().toggleRoutine(routine.id, enable);
            await RoutineSchedulerService().syncAllSchedules();
            final msg =
                '${enable ? '🟢 Enabled' : '⚪ Disabled'} routine *${routine.name}*.';
            onUiMessage?.call('assistant', msg);
            await _sendMessage(chatId, msg, parseMode: 'Markdown');
            return;
          }
          _isExecutingCommand = false; // Hand off execution to TaskQueueService
          await _triggerRoutineFromTelegram(chatId, routine.id);
          return;
        }
      }

      // 9. Build Persona Ecosystem Context & Memory
      final originDirective = AgentToolRegistry.buildOriginDirective(
        TaskOriginContext.telegram(chatId: chatId),
      );
      final personaSkillsCtx = _buildEcosystemContext(chosenPersona);
      final ecosystemContext = personaSkillsCtx.isNotEmpty
          ? '$originDirective\n\n$personaSkillsCtx'
          : originDirective;
      final memoryContext = await PersonaMemoryService().buildPromptContext(
        chosenPersona,
        queryText: decision.effectiveQuery,
      );
      if (reqGen != _requestGeneration || preQueueCancel.isCompleted) return;

      unawaited(sendChatAction(chatId, 'typing'));
      final aiResponse = await _racePreQueue(
        _aiService.sendMessage(
          decision.effectiveQuery,
          systemPromptAppendix: chosenPersona.systemPromptModifier,
          temperatureOverride: chosenPersona.temperatureOverride,
          memoryContext: memoryContext,
          ecosystemContext: ecosystemContext,
          historyOverride: _telegramConversationHistory,
        ),
        reqGen,
        preQueueCancel,
      );
      if (aiResponse == null ||
          reqGen != _requestGeneration ||
          preQueueCancel.isCompleted) {
        return;
      }

      final action = _aiService.parseAction(aiResponse);

      if (action != null) {
        const uiOnlySingleStep = {
          'open_app',
          'launch_package',
          'read_screen',
          'click_element',
          'type_on_screen',
          'scroll_screen',
          'press_back',
          'lock_screen',
          'take_screenshot',
          'open_url',
        };
        final needsScreenAccess = uiOnlySingleStep.contains(action.action);
        if (needsScreenAccess) {
          screenElevated = true;
          await screenService.setKeepScreenOn(true);
          await screenService.startExecutionMode(
            'Telegram (${chosenPersona.name}): ${_truncate(decision.effectiveQuery, 32)}',
          );
          await screenService.setTaskKeepAwake(true, owner: 'telegram_service');

          wasLockedInitially = await screenService.isKeyguardLocked();
          final isInteractive = await screenService.isScreenInteractive();
          if (!isInteractive || wasLockedInitially) {
            await screenService.wakeScreen();
            await screenService.dismissKeyguard();
            await Future.any<void>([
              Future<void>.delayed(const Duration(milliseconds: 500)),
              preQueueCancel.future,
            ]);
            if (reqGen != _requestGeneration || preQueueCancel.isCompleted) {
              return;
            }
            if (await screenService.isKeyguardLocked()) {
              await screenService.setShowWhenLocked(false);
              await Future.any<void>([
                Future<void>.delayed(const Duration(milliseconds: 400)),
                preQueueCancel.future,
              ]);
              if (reqGen != _requestGeneration || preQueueCancel.isCompleted) {
                return;
              }
              await screenService.swipe(540, 1800, 540, 400);
              await Future.any<void>([
                Future<void>.delayed(const Duration(milliseconds: 700)),
                preQueueCancel.future,
              ]);
              if (reqGen != _requestGeneration || preQueueCancel.isCompleted) {
                return;
              }
            }
          }

          if (await screenService.isKeyguardLocked()) {
            const lockedMsg =
                '🔒 Device is locked with a secure PIN/Pattern and could not be unlocked automatically.';
            onUiMessage?.call('assistant', lockedMsg);
            await _sendMessage(chatId, lockedMsg);
            return;
          }
        }

        if (reqGen != _requestGeneration || preQueueCancel.isCompleted) {
          return;
        }

        if (action.action == 'execute_task') {
          // Hand off to serialized TaskQueueService so new stop/queued requests aren't blocked
          _isExecutingCommand = false;
        }

        deliberatelyLocked = action.action == 'lock_screen';
        final result = await _actionHandler.execute(
          action,
          aiService: _aiService,
          persona: chosenPersona,
          taskSource: QueuedTaskSource.telegram,
          originContext: TaskOriginContext.telegram(chatId: chatId),
          onDeliverMedia: (att) => _deliverTaskAttachmentToTelegram(chatId, att),
          onQueued: (position) {
            onUiMessage?.call(
              'assistant',
              '⏳ [Telegram] Task added to queue at position #$position.',
            );
            unawaited(
              _sendMessage(
                chatId,
                '⏳ Another task is currently running. Added to execution queue at position `#$position`.\nSend `stop` or `/stop` to halt the active task.',
                parseMode: 'Markdown',
              ),
            );
          },
          onProgress: (msg) {
            onUiMessage?.call('assistant', '⏳ $msg');
            unawaited(_sendMessage(chatId, '⏳ $msg'));
          },
          onConfirmationRequired: requestConfirmation,
          onHumanInputRequired: requestHumanInput,
          onNotifyHuman: sendHumanNotification,
          onSuspendForHumanInput: (req, waitFn) => suspendQueuedTaskForHumanInput(
            req,
            waitFn,
            keepAwakeOwner: 'telegram_service',
          ),
          hitlChannelLabel: 'Telegram',
        );

        // Handle media returned by take_screenshot / send_media
        await _dispatchActionResultMedia(chatId, result);

        // Optional post-task screenshot attachment
        if (_attachScreenshotOnTaskComplete &&
            action.action == 'execute_task' &&
            result.success) {
          final snap = await screenService.takeScreenshot();
          if (snap != null && snap.isNotEmpty) {
            await sendPhotoBytes(
              chatId,
              base64Decode(snap),
              filename: 'task_result.jpg',
              caption: '📷 Final screen after "${_truncate(decision.effectiveQuery, 60)}"',
            );
          }
        }

        if (action.action != 'execute_task' && result.success) {
          unawaited(PersonaMemoryService().recordExecution(
            persona: chosenPersona,
            aiService: _aiService,
            source: 'telegram',
            goalOrQuery: decision.effectiveQuery,
            outcome: 'success',
            finalReply: result.details ?? action.response,
          ));
        }

        final replyBody = result.details != null && result.details!.trim().isNotEmpty
            ? result.details!.trim()
            : (action.response.trim().isNotEmpty ? action.response.trim() : 'Done.');
        final statusPrefix = result.success ? '✅' : '⚠️';
        final finalText = '$statusPrefix [${chosenPersona.name}]\n$replyBody';
        onUiMessage?.call('assistant', finalText);
        await _sendMessage(chatId, finalText);
      } else {
        // Plain conversational answer
        final replyText = '💬 [${chosenPersona.name}]\n$aiResponse';
        onUiMessage?.call('assistant', replyText);
        await _sendMessage(chatId, replyText);
        unawaited(PersonaMemoryService().recordExecution(
          persona: chosenPersona,
          aiService: _aiService,
          source: 'telegram',
          goalOrQuery: decision.effectiveQuery,
          outcome: 'info',
          finalReply: aiResponse,
        ));
      }
    } catch (e) {
      final errMsg = '❌ Error: $e';
      onUiMessage?.call('assistant', errMsg);
      await _sendMessage(chatId, errMsg);
    } finally {
      _isExecutingCommand = false;
      if (identical(_activePreQueueCancelCompleter, preQueueCancel)) {
        _activePreQueueCancelCompleter = null;
      }
      if (reqGen == _requestGeneration) {
        _inFlightChatId = null;
      }
      if (screenElevated) {
        await screenService.setTaskKeepAwake(false, owner: 'telegram_service');
        if (!TaskQueueService().isBusy &&
            !RoutineSchedulerService().isRoutineRunning) {
          await screenService.setKeepScreenOn(false);
          await screenService.stopExecutionMode(returnToListener: true);
        }
        final currentlyLocked = await screenService.isKeyguardLocked();
        if (wasLockedInitially && !deliberatelyLocked && !currentlyLocked) {
          try {
            await screenService.pressHome();
            await Future.delayed(const Duration(milliseconds: 500));
            await screenService.lockScreen();
            await Future.delayed(const Duration(milliseconds: 300));
          } catch (_) {}
        }
        await screenService.setShowWhenLocked(true);
      } else if (!RoutineSchedulerService().isRoutineRunning &&
          !TaskQueueService().isBusy) {
        await screenService.stopExecutionMode(returnToListener: true);
      }
    }
  }

  Future<bool> _handleSlashCommand(String chatId, String trimmed) async {
    final parts = trimmed.split(RegExp(r'\s+'));
    final cmd = parts.first.toLowerCase().split('@').first;
    final args = parts.length > 1 ? trimmed.substring(parts.first.length).trim() : '';

    switch (cmd) {
      case '/start':
      case '/help':
        await _sendMessage(
          chatId,
          '''🤖 *PrivateAgent Telegram Ecosystem*

*Smart Persona Routing:*
• Send any request normally — the agent auto-selects the best persona and confirms with you.
• Prefix with `@PersonaName <task>` or `/persona <name> <task>` to skip confirmation.

*Commands:*
• `/personas` — List personas & switch Auto/Pinned mode
• `/persona <name|auto> [task]` — Pin persona, restore Auto, or run one-shot task
• `/skills` — List enabled Custom Skills
• `/routines` or `/macros` — List Autonomous Routines (with quick Run/Toggle buttons)
• `/run <routine>` — Execute or queue a routine
• `/queue` — View active & queued tasks
• `/stop` (or `"stop"`, `"cancel task"`, `"abort"`) — Stop current task and advance queue
• `/stop all` (or `"stop all"`, `"clear queue"`) — Stop current task & flush queue
• `/screenshot` — Capture & send current phone screen
• `/history` — View recent task/routine runs
• `/status` — View device & service status''',
          parseMode: 'Markdown',
        );
        return true;

      case '/stop':
        await _handleStopRequest(
          chatId,
          clearQueue: args.toLowerCase() == 'all',
        );
        return true;

      case '/queue':
        final snapshot = TaskQueueService().snapshotNotifier.value;
        final active = snapshot.activeTask;
        final queued = snapshot.queuedTasks;
        final waiting = snapshot.waitingTasks;
        if (!snapshot.hasAnyTasks) {
          await _sendMessage(chatId, '✅ Execution queue is currently empty.');
          return true;
        }
        final qBuf = StringBuffer('🗂 *Execution Queue*\n\n');
        if (active != null) {
          qBuf.writeln('▶ *Running:* ${active.title} _(${active.triggerType})_');
        }
        if (waiting.isNotEmpty) {
          qBuf.writeln('\n⏸ *Waiting for Human Input (${waiting.length}):*');
          for (int i = 0; i < waiting.length; i++) {
            final w = waiting[i];
            final rem = w.expiresAt?.difference(DateTime.now());
            final remLabel = (rem != null && !rem.isNegative)
                ? ' • ${_formatDurationShort(rem)} left'
                : '';
            qBuf.writeln(
              '${i + 1}. ${w.title} _(${w.hitlOrigin ?? w.triggerType}$remLabel)_',
            );
          }
        }
        if (queued.isNotEmpty) {
          qBuf.writeln('\n⏳ *Queued (${queued.length}):*');
          for (int i = 0; i < queued.length; i++) {
            qBuf.writeln('${i + 1}. ${queued[i].title} _(${queued[i].triggerType})_');
          }
        }
        await _sendMessage(
          chatId,
          qBuf.toString(),
          parseMode: 'Markdown',
          replyMarkup: {
            'inline_keyboard': [
              [
                if (active != null)
                  {'text': '⏹ Stop Current', 'callback_data': 'queue_stop_current'},
                if (queued.isNotEmpty || waiting.isNotEmpty)
                  {'text': '🗑 Clear All', 'callback_data': 'queue_stop_all'},
              ],
            ],
          },
        );
        return true;

      case '/personas':
        await PersonaService().init();
        final personaSvc = PersonaService();
        final personas = personaSvc.getAllPersonas();
        final isAuto = personaSvc.isAutoPersonaMode;
        final active = personaSvc.getActivePersona();
        final buf = StringBuffer(
          isAuto
              ? '🎭 *Personas* (Mode: *Auto-Select*, Fallback: *${personaSvc.getDefaultFallbackPersona().name}*)\n\n'
              : '🎭 *Personas* (Pinned: *${active.name}*)\n\n',
        );
        for (final p in personas) {
          final marker = !isAuto && p.id == active.id
              ? '📌 '
              : (p.isDefault ? '⭐ ' : '• ');
          buf.writeln(
              '$marker*${p.name}* — ${p.description} (${p.assignedSkillIds.length} skills)');
        }
        final keyboard = <List<Map<String, String>>>[
          [
            {
              'text': isAuto ? '✅ Auto-Select (Active)' : '🤖 Switch to Auto-Select',
              'callback_data': 'persona_mode:auto',
            }
          ],
          for (int i = 0; i < personas.length; i += 2)
            [
              {
                'text': '📌 ${personas[i].name}',
                'callback_data': 'persona_pin:${personas[i].id}',
              },
              if (i + 1 < personas.length)
                {
                  'text': '📌 ${personas[i + 1].name}',
                  'callback_data': 'persona_pin:${personas[i + 1].id}',
                },
            ],
        ];
        await _sendMessage(
          chatId,
          buf.toString(),
          parseMode: 'Markdown',
          replyMarkup: {'inline_keyboard': keyboard},
        );
        return true;

      case '/persona':
        await PersonaService().init();
        if (args.isEmpty) {
          final mode = PersonaService().isAutoPersonaMode
              ? 'Auto-Select'
              : 'Pinned: ${PersonaService().getActivePersona().name}';
          await _sendMessage(
            chatId,
            '🎭 Current mode: *$mode*\nUsage: `/persona auto` or `/persona <name> [optional task]`',
            parseMode: 'Markdown',
          );
          return true;
        }
        if (args.toLowerCase() == 'auto') {
          await PersonaService().setAutoPersonaMode(true);
          await _sendMessage(
            chatId,
            '🤖 Persona mode set to *Auto-Select*.',
            parseMode: 'Markdown',
          );
          return true;
        }
        // Check if args is a pure persona name vs "<name> <task>"
        final personas = PersonaService().getAllPersonas();
        final directMatch = PersonaService().findPersonaByQuery(args);
        if (directMatch != null) {
          await PersonaService().pinPersona(directMatch.id);
          await _sendMessage(
            chatId,
            '📌 Pinned persona: *${directMatch.name}* (send `/persona auto` to restore Auto-Select).',
            parseMode: 'Markdown',
          );
          return true;
        }
        // Try matching longest persona name prefix for one-shot `/persona <name> <task>`
        final sorted = List<AgentPersona>.from(personas)
          ..sort((a, b) => b.name.length.compareTo(a.name.length));
        for (final p in sorted) {
          final lowerArgs = args.toLowerCase();
          if (lowerArgs.startsWith('${p.name.toLowerCase()} ') ||
              lowerArgs.startsWith('${p.id.toLowerCase()} ')) {
            final prefixLen = lowerArgs.startsWith('${p.name.toLowerCase()} ')
                ? p.name.length
                : p.id.length;
            final taskText = args.substring(prefixLen).trim();
            if (taskText.isNotEmpty) {
              await _handleIncomingMessage(chatId, '@${p.name} $taskText');
              return true;
            }
          }
        }
        await _sendMessage(
          chatId,
          '❌ Persona "$args" not found. Send `/personas` to see available personas.',
          parseMode: 'Markdown',
        );
        return true;

      case '/skills':
        await CustomSkillService().init();
        final skills = CustomSkillService()
            .getAllSkills(includeDisabled: false, includeDrafts: false);
        if (skills.isEmpty) {
          await _sendMessage(chatId, '⚡ No enabled Custom Skills configured.');
          return true;
        }
        final buf = StringBuffer('⚡ *Enabled Custom Skills (${skills.length}):*\n\n');
        for (final s in skills) {
          final params = s.parameters.isNotEmpty
              ? ' [${s.parameters.map((p) => '{${p.name}}').join(', ')}]'
              : '';
          buf.writeln('• *${s.name}* (${s.category})$params — ${s.description}');
        }
        await _sendMessage(chatId, buf.toString(), parseMode: 'Markdown');
        return true;

      case '/macros':
      case '/routines':
        await RoutineService().init();
        final routines = RoutineService().getAllRoutines();
        if (routines.isEmpty) {
          await _sendMessage(chatId, '📋 No autonomous routines configured yet.');
          return true;
        }
        final buffer = StringBuffer('📋 *Autonomous Routines:*\n\n');
        final keyboard = <List<Map<String, String>>>[];
        for (final r in routines) {
          final status = r.isEnabled ? '🟢 ACTIVE' : '⚪ DISABLED';
          final last = r.lastRunStatus != null
              ? ' (Last: ${r.lastRunStatus})'
              : '';
          final triggerSummary = TriggerRegistry().summarizeRoutineTriggers(r);
          buffer.writeln('• *${r.name}* [${r.id}]');
          buffer.writeln(
              '  $status | Persona: ${r.personaId} | $triggerSummary$last');
          keyboard.add([
            {'text': '▶ Run ${r.name}', 'callback_data': 'routine_run:${r.id}'},
            {
              'text': r.isEnabled ? '⏸ Disable' : '▶ Enable',
              'callback_data': 'routine_toggle:${r.id}',
            },
          ]);
        }
        buffer.writeln('\nUse `/run <name>` or tap a button below.');
        await _sendMessage(
          chatId,
          buffer.toString(),
          parseMode: 'Markdown',
          replyMarkup: {'inline_keyboard': keyboard},
        );
        return true;

      case '/run':
      case '/macro':
        if (args.isEmpty) {
          await _sendMessage(chatId, 'Usage: `/run <routine name or id>`',
              parseMode: 'Markdown');
          return true;
        }
        await RoutineService().init();
        final query = args.toLowerCase();
        final routines = RoutineService().getAllRoutines();
        final target = routines.firstWhere(
          (r) =>
              r.id.toLowerCase() == query ||
              r.name.toLowerCase().contains(query),
          orElse: () => const AutonomousRoutine(
            id: '',
            name: '',
            description: '',
            personaId: '',
            goalPrompt: '',
            successCriteria: '',
          ),
        );
        if (target.id.isEmpty) {
          await _sendMessage(
            chatId,
            '❌ Routine "$args" not found. Type `/routines` to list available routines.',
            parseMode: 'Markdown',
          );
          return true;
        }
        await _triggerRoutineFromTelegram(chatId, target.id);
        return true;

      case '/screenshot':
        unawaited(sendChatAction(chatId, 'upload_photo'));
        final b64 = await ScreenAutomationService().takeScreenshot();
        if (b64 == null || b64.isEmpty) {
          await _sendMessage(
            chatId,
            '⚠️ Could not capture screenshot. Verify Accessibility Service is enabled (Android 11+).',
          );
        } else {
          await sendPhotoBytes(
            chatId,
            base64Decode(b64),
            filename: 'screenshot_${DateTime.now().millisecondsSinceEpoch}.jpg',
            caption: '📷 Live device screen',
          );
        }
        return true;

      case '/status':
        await PersonaService().init();
        final screenSvc = ScreenAutomationService();
        final accRunning = await screenSvc.isServiceRunning();
        final bgRunning = await screenSvc.isBackgroundServiceRunning();
        final shizukuOk = await _actionHandler.shizuku.checkAvailability();
        final personaSvc = PersonaService();
        final queueSnap = TaskQueueService().snapshotNotifier.value;
        final modeStr = personaSvc.isAutoPersonaMode
            ? 'Auto-Select (Fallback: ${personaSvc.getDefaultFallbackPersona().name})'
            : 'Pinned: ${personaSvc.getActivePersona().name}';
        final activeName = queueSnap.activeTask?.title;
        final waitNote = queueSnap.hasWaitingTasks
            ? ' • ${queueSnap.waitingCount} waiting reply'
            : '';
        final queueStr = queueSnap.isBusy
            ? (activeName != null
                  ? '⏳ Running "$activeName" (${queueSnap.queuedCount} queued$waitNote)'
                  : '⏳ Busy (${queueSnap.queuedCount} queued$waitNote)')
            : (queueSnap.hasWaitingTasks
                  ? '⏸ Waiting for human reply (${queueSnap.waitingCount} suspended)'
                  : (isBusy ? '⏳ Busy' : '✅ Idle'));
        await _sendMessage(
          chatId,
          '''📊 *PrivateAgent Status*
• Accessibility Service: ${accRunning ? '🟢 Running' : '🔴 Stopped'}
• Background Listener: ${bgRunning ? '🟢 Active' : '⚪ Inactive'}
• Shizuku ADB: ${shizukuOk ? '🟢 Connected' : '⚪ Unavailable'}
• Persona Mode: $modeStr
• Active Execution: $queueStr''',
          parseMode: 'Markdown',
        );
        return true;

      case '/history':
        final history = await TaskHistoryLogger.readHistory();
        if (history.isEmpty) {
          await _sendMessage(chatId, '📜 No recorded task history yet.');
          return true;
        }
        final buf = StringBuffer('📜 *Recent Task History:*\n\n');
        for (final item in history.take(8)) {
          final status = item['status'] ?? 'Unknown';
          final goal = _truncate(item['goal']?.toString() ?? '', 70);
          final steps = item['steps_taken'] ?? 0;
          buf.writeln('• [$status • ${steps}s] $goal');
        }
        await _sendMessage(chatId, buf.toString(), parseMode: 'Markdown');
        return true;

      default:
        return false;
    }
  }

  Future<void> _handleStopRequest(
    String chatId, {
    required bool clearQueue,
  }) async {
    final hadPendingPrompt = cancelPendingWork(clearQueue: clearQueue);

    _suppressNextExternalStopObserver = true;
    late final TaskQueueCancelResult result;
    try {
      result = clearQueue
          ? TaskQueueService().cancelAll()
          : TaskQueueService().cancelCurrent();
      if (result.stoppedTitle == null) {
        RoutineSchedulerService().cancelActiveRoutine(clearQueue: clearQueue);
        _actionHandler.cancelTask(clearQueue: clearQueue);
      }
    } finally {
      _suppressNextExternalStopObserver = false;
    }

    if (!TaskQueueService().isBusy) {
      unawaited(
        ScreenAutomationService().stopExecutionMode(returnToListener: true),
      );
    }

    String reply;
    if (clearQueue) {
      final stoppedPart = result.stoppedTitle != null
          ? 'Stopped *${result.stoppedTitle}*'
          : 'Stopped active execution';
      reply =
          '🛑 Emergency stop sent: $stoppedPart and cleared ${result.clearedQueuedCount} queued task(s).';
    } else if (result.stoppedTitle != null) {
      final nextPart = result.nextTaskTitle != null
          ? '\n▶ Next queued task starting: *${result.nextTaskTitle}*'
          : '';
      reply =
          '🛑 Emergency stop sent to active task: *${result.stoppedTitle}*.$nextPart';
    } else if (hadPendingPrompt) {
      reply = '🛑 Emergency stop sent to pending confirmation prompt.';
    } else {
      reply =
          '🛑 Emergency stop sent to active task, routine, and pending prompts.';
    }

    onUiMessage?.call('assistant', reply);
    await _sendMessage(chatId, reply, parseMode: 'Markdown');
  }

  Future<void> _triggerRoutineFromTelegram(
    String chatId,
    String routineId,
  ) async {
    await RoutineService().init();
    final target = RoutineService().getRoutineById(routineId);
    if (target == null) {
      await _sendMessage(chatId, '❌ Routine not found.');
      return;
    }
    onUiMessage?.call('user', '📩 [Telegram] Trigger routine: ${target.name}');
    await _sendMessage(
      chatId,
      '🚀 Triggering routine: *${target.name}* (Persona: *${target.personaId}*)...',
      parseMode: 'Markdown',
    );
    final result = await RoutineSchedulerService().triggerRoutine(
      target.id,
      isManual: true,
      triggerType: 'telegram',
      onQueued: (position) {
        unawaited(
          _sendMessage(
            chatId,
            '⏳ Routine *${target.name}* added to queue at position `#$position`.',
            parseMode: 'Markdown',
          ),
        );
      },
    );
    onUiMessage?.call('assistant', '🏁 Routine finished (${target.name}): $result');
    await _sendMessage(chatId, '🏁 Routine finished (${target.name}): $result');
  }

  Future<AgentPersona?> _promptPersonaConfirmation({
    required String chatId,
    required PersonaRoutingDecision decision,
    required List<AgentPersona> allPersonas,
  }) async {
    final reqId = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    final others = allPersonas
        .where((p) => p.id != decision.persona.id)
        .toList();
    final orderedOptions = <AgentPersona>[decision.persona, ...others];

    final completer = Completer<AgentPersona?>();
    _pendingPersonaSelection = _PendingPersonaSelection(
      requestId: reqId,
      chatId: chatId,
      suggestedPersona: decision.persona,
      options: orderedOptions,
      completer: completer,
    );

    final keyboard = <List<Map<String, String>>>[
      [
        {
          'text': '✅ Use ${decision.persona.name}',
          'callback_data': 'pc:$reqId:0',
        },
      ],
      for (int i = 0; i < others.length; i += 2)
        [
          {
            'text': '🔄 ${others[i].name}',
            'callback_data': 'pp:$reqId:${i + 1}',
          },
          if (i + 1 < others.length)
            {
              'text': '🔄 ${others[i + 1].name}',
              'callback_data': 'pp:$reqId:${i + 2}',
            },
        ],
      [
        {'text': '❌ Cancel', 'callback_data': 'px:$reqId'},
      ],
    ];

    final pct = (decision.confidence * 100).round();
    final intentLabel = switch (decision.intentType) {
      EcosystemIntentType.routine => 'Autonomous Routine',
      EcosystemIntentType.mediaShare => 'Media Share',
      EcosystemIntentType.skillOrTask => 'Task / Custom Skill',
      EcosystemIntentType.directAction => 'Device Action',
      EcosystemIntentType.chat => 'Persona Chat',
    };

    await _sendMessage(
      chatId,
      '🎭 *Persona Auto-Selected:* ${decision.persona.name} ($pct%)\n'
      '• Intent: $intentLabel\n'
      '• Reason: ${decision.rationale}\n\n'
      'Confirm to proceed or choose another persona:',
      parseMode: 'Markdown',
      replyMarkup: {'inline_keyboard': keyboard},
    );

    bool timedOut = false;
    final timer = Timer(_confirmationTimeout, () {
      if (!completer.isCompleted) {
        timedOut = true;
        if (_autoProceedOnPersonaTimeout) {
          completer.complete(decision.persona);
        } else {
          completer.complete(null);
        }
      }
    });

    final selected = await completer.future;
    timer.cancel();
    if (_pendingPersonaSelection?.requestId == reqId) {
      _pendingPersonaSelection = null;
    }
    if (timedOut) {
      if (_autoProceedOnPersonaTimeout) {
        await _sendMessage(
          chatId,
          '⏱️ Confirmation timed out — auto-proceeding with *${decision.persona.name}*.',
          parseMode: 'Markdown',
        );
      } else {
        await _sendMessage(
          chatId,
          '⌛ Persona confirmation timed out. Request cancelled safely.',
        );
      }
    }
    return selected;
  }

  String _buildEcosystemContext(AgentPersona persona) {
    final skills = CustomSkillService().getSkillsByIds(
      persona.assignedSkillIds,
      includeDisabled: false,
      includeDrafts: false,
    );
    if (skills.isEmpty) return '';

    final buf = StringBuffer('ACTIVE PERSONA CUSTOM SKILLS (${persona.name}):\n');
    for (final s in skills.take(15)) {
      final triggers =
          s.triggerKeywords.isNotEmpty ? ' [triggers: ${s.triggerKeywords.take(4).join(', ')}]' : '';
      buf.writeln('- ${s.name}: ${s.description}$triggers');
    }
    return buf.toString().trim();
  }

  Future<bool> _deliverTaskAttachmentToTelegram(
    String chatId,
    TaskAttachment att,
  ) async {
    final norm = att.mediaType.toLowerCase();
    final caption = (att.caption != null && att.caption!.trim().isNotEmpty)
        ? att.caption!.trim()
        : (att.sourceTool == 'take_photo'
            ? '📷 Captured photo'
            : (att.sourceTool == 'record_audio'
                ? '🎙️ Recorded audio'
                : '📎 ${att.fileName}'));

    if (att.path.isNotEmpty && await File(att.path).exists()) {
      final chatAct = norm == 'video'
          ? 'upload_video'
          : ((norm == 'photo' || norm == 'image')
              ? 'upload_photo'
              : (norm == 'audio' ? 'upload_voice' : 'upload_document'));
      unawaited(sendChatAction(chatId, chatAct));
      return sendMediaFile(
        chatId,
        att.path,
        mediaType: norm,
        caption: caption,
      );
    }

    if (att.base64Data != null && att.base64Data!.isNotEmpty) {
      unawaited(sendChatAction(chatId, 'upload_photo'));
      return sendPhotoBytes(
        chatId,
        base64Decode(att.base64Data!),
        filename: att.fileName.isNotEmpty ? att.fileName : 'screenshot.jpg',
        caption: caption,
      );
    }
    return false;
  }

  Future<void> _dispatchActionResultMedia(
    String chatId,
    AgentActionResult result,
  ) async {
    if (!result.success) return;

    final attachments = result.attachments;
    if (attachments.isNotEmpty) {
      for (final att in attachments) {
        if (att.deliveredLive) continue;
        await _deliverTaskAttachmentToTelegram(chatId, att);
      }
      return;
    }

    final meta = result.metadata;
    if (meta == null) return;

    final mediaType = meta['media_type']?.toString() ?? '';
    final base64Str = meta['base64']?.toString();
    final filePath = meta['file_path']?.toString();
    final fileName = meta['file_name']?.toString() ?? 'attachment';

    if (mediaType == 'screenshot' && base64Str != null && base64Str.isNotEmpty) {
      unawaited(sendChatAction(chatId, 'upload_photo'));
      await sendPhotoBytes(
        chatId,
        base64Decode(base64Str),
        filename: 'screenshot_${DateTime.now().millisecondsSinceEpoch}.jpg',
        caption: '📷 Device screenshot',
      );
      return;
    }

    if (filePath != null && filePath.isNotEmpty) {
      final chatAct = mediaType == 'video'
          ? 'upload_video'
          : (mediaType == 'photo' ? 'upload_photo' : 'upload_document');
      unawaited(sendChatAction(chatId, chatAct));
      await sendMediaFile(
        chatId,
        filePath,
        mediaType: mediaType,
        caption: '📎 $fileName',
        deleteAfterSend: true,
      );
    }
  }

  Future<void> _clearFgsExecutionIfIdle() async {
    if (!TaskQueueService().isBusy &&
        !RoutineSchedulerService().isRoutineRunning) {
      try {
        final screenService = ScreenAutomationService();
        await screenService.setTaskKeepAwake(false, owner: 'fgs_execution');
        await screenService.stopExecutionMode(returnToListener: true);
      } catch (_) {}
    }
  }

  Future<bool> _tryResolveCheckpointWithText(
    String chatId,
    _PendingCheckpoint pending,
    String trimmed, {
    required bool explicitReply,
  }) async {
    final lower = trimmed.toLowerCase();
    final elapsedMs = DateTime.now().difference(pending.createdAt).inMilliseconds;

    switch (pending.request.inputType) {
      case HumanInputType.confirm:
        final isYes = lower == 'yes' ||
            lower == 'approve' ||
            lower == 'y' ||
            lower == 'ok' ||
            lower == 'confirm';
        final isNo = lower == 'no' ||
            lower == 'reject' ||
            lower == 'n' ||
            lower == 'cancel';
        if (!isYes && !isNo) {
          if (explicitReply) {
            await _sendMessage(
              chatId,
              '⚠️ Reply *YES* or *NO* (or tap the buttons above).',
              parseMode: 'Markdown',
            );
            return true;
          }
          return false;
        }
        _removeCheckpoint(pending.requestId);
        pending.completer.complete(
          HumanInputResponse.approvedChoice(
            approved: isYes,
            channel: 'telegram',
            waitDurationMs: elapsedMs,
          ),
        );
        final ack = isYes
            ? '✅ Action approved. Continuing...'
            : '❌ Action rejected. Skipping.';
        if (pending.primaryMessageId != null) {
          unawaited(_editMessageText(chatId, pending.primaryMessageId!, ack));
        }
        await _sendMessage(chatId, ack);
        return true;

      case HumanInputType.choice:
        String? matchedOption;
        final idx = int.tryParse(lower);
        if (idx != null &&
            idx >= 1 &&
            idx <= pending.request.options.length) {
          matchedOption = pending.request.options[idx - 1];
        } else {
          for (final opt in pending.request.options) {
            if (opt.toLowerCase() == lower) {
              matchedOption = opt;
              break;
            }
          }
        }
        if (matchedOption == null) {
          if (explicitReply) {
            _removeCheckpoint(pending.requestId);
            pending.completer.complete(
              HumanInputResponse.answeredValue(
                trimmed,
                channel: 'telegram',
                waitDurationMs: elapsedMs,
              ),
            );
            final ack = pending.request.sensitive
                ? '🔒 Reply recorded (redacted). Resuming...'
                : '✅ Received: "$trimmed". Resuming...';
            if (pending.primaryMessageId != null) {
              unawaited(_editMessageText(chatId, pending.primaryMessageId!, ack));
            }
            await _sendMessage(chatId, ack);
            return true;
          }
          return false;
        }
        _removeCheckpoint(pending.requestId);
        pending.completer.complete(
          HumanInputResponse.answeredValue(
            matchedOption,
            channel: 'telegram',
            waitDurationMs: elapsedMs,
          ),
        );
        final ack = pending.request.sensitive
            ? '🔒 Choice recorded (redacted). Resuming...'
            : '✅ Selected: "$matchedOption". Resuming...';
        if (pending.primaryMessageId != null) {
          unawaited(_editMessageText(chatId, pending.primaryMessageId!, ack));
        }
        await _sendMessage(chatId, ack);
        return true;

      case HumanInputType.text:
        _removeCheckpoint(pending.requestId);
        pending.completer.complete(
          HumanInputResponse.answeredValue(
            trimmed,
            channel: 'telegram',
            waitDurationMs: elapsedMs,
          ),
        );
        final ack = pending.request.sensitive
            ? '🔒 Sensitive response received (redacted). Resuming...'
            : '✅ Response received. Resuming...';
        if (pending.primaryMessageId != null) {
          unawaited(_editMessageText(chatId, pending.primaryMessageId!, ack));
        }
        await _sendMessage(chatId, ack);
        return true;
    }
  }

  // --- Telegram Bot API Transport Helpers ---

  static String? _extractMessageId(dynamic decoded) {
    if (decoded is! Map) return null;
    final result = decoded['result'];
    if (result is Map) {
      final msgId = result['message_id']?.toString().trim();
      if (msgId != null && msgId.isNotEmpty) return msgId;
    }
    return null;
  }

  Future<bool> _sendMessage(
    String chatId,
    String text, {
    String? parseMode,
    Map<String, dynamic>? replyMarkup,
  }) async {
    final ids = await _sendMessageTrackingIds(
      chatId,
      text,
      parseMode: parseMode,
      replyMarkup: replyMarkup,
    );
    return ids != null;
  }

  Future<List<String>?> _sendMessageTrackingIds(
    String chatId,
    String text, {
    String? parseMode,
    Map<String, dynamic>? replyMarkup,
  }) async {
    if (_botToken.isEmpty) return null;
    final chunks = chunkMessage(text);
    if (chunks.isEmpty) return null;

    bool allSucceeded = true;
    final sentIds = <String>[];
    for (int i = 0; i < chunks.length; i++) {
      final isLast = i == chunks.length - 1;
      final res = await _postMessageChunkWithResult(
        chatId: chatId,
        text: chunks[i],
        parseMode: parseMode,
        replyMarkup: isLast ? replyMarkup : null,
      );
      if (!res.ok) {
        allSucceeded = false;
      } else if (res.messageId != null && res.messageId!.isNotEmpty) {
        sentIds.add(res.messageId!);
      }
    }
    return allSucceeded ? sentIds : null;
  }

  Future<bool> _postMessageChunk({
    required String chatId,
    required String text,
    String? parseMode,
    Map<String, dynamic>? replyMarkup,
  }) async {
    final res = await _postMessageChunkWithResult(
      chatId: chatId,
      text: text,
      parseMode: parseMode,
      replyMarkup: replyMarkup,
    );
    return res.ok;
  }

  Future<({bool ok, String? messageId})> _postMessageChunkWithResult({
    required String chatId,
    required String text,
    String? parseMode,
    Map<String, dynamic>? replyMarkup,
  }) async {
    final client = _clientFactory();
    try {
      final url =
          Uri.parse('https://api.telegram.org/bot$_botToken/sendMessage');
      final payload = <String, dynamic>{
        'chat_id': chatId,
        'text': text,
        if (parseMode != null) 'parse_mode': parseMode,
        if (replyMarkup != null) 'reply_markup': replyMarkup,
      };
      final resp = await client
          .post(
            url,
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 15));

      if (resp.statusCode == 200) {
        final decoded = jsonDecode(resp.body);
        if (decoded is Map && decoded['ok'] == true) {
          return (ok: true, messageId: _extractMessageId(decoded));
        }
      }

      // Retry without parse_mode if Markdown entity parsing failed
      if (parseMode != null) {
        final plainPayload = <String, dynamic>{
          'chat_id': chatId,
          'text': text,
          if (replyMarkup != null) 'reply_markup': replyMarkup,
        };
        final retryResp = await client
            .post(
              url,
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode(plainPayload),
            )
            .timeout(const Duration(seconds: 15));
        if (retryResp.statusCode == 200) {
          final decoded = jsonDecode(retryResp.body);
          if (decoded is Map && decoded['ok'] == true) {
            return (ok: true, messageId: _extractMessageId(decoded));
          }
        }
      }
      return (ok: false, messageId: null);
    } catch (e) {
      developer.log('Failed to send telegram message: $e', name: 'TelegramService');
      return (ok: false, messageId: null);
    } finally {
      client.close();
    }
  }

  Future<void> _editMessageText(
    String chatId,
    String messageId,
    String text,
  ) async {
    if (_botToken.isEmpty || messageId.isEmpty) return;
    final parsedMsgId = int.tryParse(messageId);
    if (parsedMsgId == null) return;
    final client = _clientFactory();
    try {
      final url =
          Uri.parse('https://api.telegram.org/bot$_botToken/editMessageText');
      final resp = await client
          .post(
            url,
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'chat_id': chatId,
              'message_id': parsedMsgId,
              'text': text,
              'parse_mode': 'Markdown',
            }),
          )
          .timeout(const Duration(seconds: 10));
      if (resp.statusCode != 200) {
        await client
            .post(
              url,
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({
                'chat_id': chatId,
                'message_id': parsedMsgId,
                'text': text,
              }),
            )
            .timeout(const Duration(seconds: 10));
      }
    } catch (e) {
      developer.log('editMessageText failed: $e', name: 'TelegramService');
    } finally {
      client.close();
    }
  }

  Future<void> answerCallbackQuery(String callbackId, {String? text}) async {
    if (_botToken.isEmpty || callbackId.isEmpty) return;
    final client = _clientFactory();
    try {
      final url = Uri.parse(
          'https://api.telegram.org/bot$_botToken/answerCallbackQuery');
      await client
          .post(
            url,
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({
              'callback_query_id': callbackId,
              if (text != null) 'text': text,
            }),
          )
          .timeout(const Duration(seconds: 10));
    } catch (_) {
    } finally {
      client.close();
    }
  }

  Future<void> sendChatAction(String chatId, String action) async {
    if (_botToken.isEmpty) return;
    final client = _clientFactory();
    try {
      final url =
          Uri.parse('https://api.telegram.org/bot$_botToken/sendChatAction');
      await client
          .post(
            url,
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'chat_id': chatId, 'action': action}),
          )
          .timeout(const Duration(seconds: 8));
    } catch (_) {
    } finally {
      client.close();
    }
  }

  Future<bool> sendPhotoBytes(
    String chatId,
    Uint8List bytes, {
    String filename = 'screenshot.jpg',
    String? caption,
  }) async {
    final res = await sendPhotoBytesTrackingId(
      chatId,
      bytes,
      filename: filename,
      caption: caption,
    );
    return res.ok;
  }

  Future<({bool ok, String? messageId})> sendPhotoBytesTrackingId(
    String chatId,
    Uint8List bytes, {
    String filename = 'screenshot.jpg',
    String? caption,
    Map<String, dynamic>? replyMarkup,
  }) async {
    if (_botToken.isEmpty || bytes.isEmpty) {
      return (ok: false, messageId: null);
    }
    if (bytes.length > maxUploadBytes) {
      await _sendMessage(
        chatId,
        '⚠️ Image exceeds Telegram 50MB Bot API upload limit.',
      );
      return (ok: false, messageId: null);
    }

    final client = _clientFactory();
    try {
      final url = Uri.parse('https://api.telegram.org/bot$_botToken/sendPhoto');
      final request = http.MultipartRequest('POST', url)
        ..fields['chat_id'] = chatId;
      if (caption != null && caption.trim().isNotEmpty) {
        request.fields['caption'] = _truncate(caption, 1024);
      }
      if (replyMarkup != null) {
        request.fields['reply_markup'] = jsonEncode(replyMarkup);
      }
      request.files.add(
        http.MultipartFile.fromBytes('photo', bytes, filename: filename),
      );

      final streamed =
          await client.send(request).timeout(const Duration(seconds: 45));
      final body = await streamed.stream.bytesToString();
      if (streamed.statusCode == 200) {
        final decoded = jsonDecode(body);
        if (decoded is Map && decoded['ok'] == true) {
          return (ok: true, messageId: _extractMessageId(decoded));
        }
      }
      return (ok: false, messageId: null);
    } catch (e) {
      developer.log('sendPhotoBytes failed: $e', name: 'TelegramService');
      return (ok: false, messageId: null);
    } finally {
      client.close();
    }
  }

  Future<bool> sendMediaFile(
    String chatId,
    String filePath, {
    required String mediaType,
    String? caption,
    bool deleteAfterSend = false,
  }) async {
    if (_botToken.isEmpty) return false;
    final file = File(filePath);
    try {
      if (!await file.exists()) {
        await _sendMessage(chatId, '⚠️ Media file could not be found.');
        return false;
      }
      final length = await file.length();
      if (length > maxUploadBytes) {
        await _sendMessage(
          chatId,
          '⚠️ File exceeds Telegram 50MB Bot API upload limit (${(length / (1024 * 1024)).toStringAsFixed(1)} MB).',
        );
        return false;
      }

      final normalized = mediaType.toLowerCase();
      final endpoint = (normalized == 'photo' || normalized == 'image')
          ? 'sendPhoto'
          : (normalized == 'video'
              ? 'sendVideo'
              : (normalized == 'audio' ? 'sendAudio' : 'sendDocument'));
      final fieldName = (normalized == 'photo' || normalized == 'image')
          ? 'photo'
          : (normalized == 'video'
              ? 'video'
              : (normalized == 'audio' ? 'audio' : 'document'));

      final client = _clientFactory();
      try {
        final url =
            Uri.parse('https://api.telegram.org/bot$_botToken/$endpoint');
        final request = http.MultipartRequest('POST', url)
          ..fields['chat_id'] = chatId;
        if (caption != null && caption.trim().isNotEmpty) {
          request.fields['caption'] = _truncate(caption, 1024);
        }
        request.files.add(await http.MultipartFile.fromPath(fieldName, filePath));

        final streamed =
            await client.send(request).timeout(const Duration(minutes: 2));
        final body = await streamed.stream.bytesToString();
        if (streamed.statusCode == 200) {
          final decoded = jsonDecode(body);
          return decoded is Map && decoded['ok'] == true;
        }
        await _sendMessage(
          chatId,
          '⚠️ Telegram upload failed (${streamed.statusCode}).',
        );
        return false;
      } finally {
        client.close();
      }
    } catch (e) {
      developer.log('sendMediaFile failed: $e', name: 'TelegramService');
      return false;
    } finally {
      if (deleteAfterSend) {
        try {
          if (await file.exists()) await file.delete();
        } catch (_) {}
      }
    }
  }

  /// Sends an audio file via Telegram Bot API `sendAudio` endpoint.
  Future<bool> sendAudioFile(
    String chatId,
    String filePath, {
    String? caption,
    bool deleteAfterSend = false,
  }) =>
      sendMediaFile(
        chatId,
        filePath,
        mediaType: 'audio',
        caption: caption,
        deleteAfterSend: deleteAfterSend,
      );

  /// Delivers media produced inside an autonomous routine when permitted by [notifyLevel].
  static Future<bool> notifyRoutineMedia({
    required AutonomousRoutine routine,
    required TaskAttachment attachment,
  }) async {
    if (!routine.telegramNotifyLevel.sendsStatusSummary &&
        !routine.telegramNotifyLevel.allowsHitl) {
      return false;
    }
    final inst = _activeInstance;
    if (inst == null) return false;
    final target = await _resolveRoutineNotificationTarget();
    if (!target.isEnabled || target.botToken.isEmpty || target.chatId.isEmpty) {
      return false;
    }
    return inst._deliverTaskAttachmentToTelegram(target.chatId, attachment);
  }

  static String _triggerLabel(String? triggerType) {
    switch (triggerType) {
      case BuiltinTriggerTypes.newNotification:
        return '🔔 Notification Trigger';
      case BuiltinTriggerTypes.newSms:
        return '💬 New SMS Trigger';
      case BuiltinTriggerTypes.incomingCall:
        return '📞 Incoming Call Trigger';
      case BuiltinTriggerTypes.bootCompleted:
        return '🔌 Boot Trigger';
      case BuiltinTriggerTypes.timeDaily:
      case BuiltinTriggerTypes.timeInterval:
      case 'timer':
      case null:
        return '⏰ Scheduled Routine';
      default:
        return '⚡ Trigger ($triggerType)';
    }
  }

  static Future<void> _enqueueRoutineNotification(
    Future<void> Function() action,
  ) {
    final next = _routineNotifyQueue.then((_) => action()).catchError((Object e) {
      developer.log(
        'Routine notification queue error: $e',
        name: 'TelegramService',
      );
    });
    _routineNotifyQueue = next;
    return next;
  }

  static Future<
      ({
        bool isEnabled,
        String botToken,
        String chatId,
      })> _resolveRoutineNotificationTarget({
    String? botTokenOverride,
    String? chatIdOverride,
  }) async {
    bool isEnabled = _activeInstance?._isEnabled ?? false;
    String botToken = (botTokenOverride ?? _activeInstance?._botToken ?? '').trim();
    String chatId = (chatIdOverride ?? _activeInstance?._lastActiveChatId ?? '').trim();

    try {
      final prefs = await SharedPreferences.getInstance();
      try {
        await prefs.reload();
      } catch (_) {}

      final prefEnabled = prefs.getBool('telegram_enabled');
      if (prefEnabled != null) {
        isEnabled = prefEnabled;
      }

      if (botTokenOverride == null) {
        final prefToken = (prefs.getString('telegram_bot_token') ?? '').trim();
        if (prefToken.isNotEmpty) {
          botToken = prefToken;
        }
      }

      if (chatIdOverride == null) {
        final prefChatId = (prefs.getString('telegram_last_chat_id') ?? '').trim();
        if (prefChatId.isNotEmpty) {
          chatId = prefChatId;
        }
      }
    } catch (e) {
      developer.log(
        'Failed to read SharedPreferences for Telegram notification: $e',
        name: 'TelegramService',
      );
    }

    return (
      isEnabled: isEnabled,
      botToken: botToken,
      chatId: chatId,
    );
  }

  static Future<({bool ok, String statusMessage})> _postRoutineNotificationText({
    required String botToken,
    required String chatId,
    required String message,
  }) async {
    final clientFactory =
        routineNotifyClientFactoryForTest ??
            _activeInstance?._clientFactory ??
            http.Client.new;
    final url = Uri.parse('https://api.telegram.org/bot$botToken/sendMessage');
    final chunks = chunkMessage(message);

    for (final chunk in chunks) {
      bool delivered = false;
      String lastError = 'Unknown error';

      for (var attempt = 0; attempt < 2 && !delivered; attempt++) {
        final client = clientFactory();
        try {
          final resp = await client
              .post(
                url,
                headers: {'Content-Type': 'application/json'},
                body: jsonEncode({'chat_id': chatId, 'text': chunk}),
              )
              .timeout(const Duration(seconds: 15));

          if (resp.statusCode == 200) {
            final decoded = jsonDecode(resp.body);
            if (decoded is Map && decoded['ok'] == true) {
              delivered = true;
              break;
            }
            lastError = 'Telegram API rejected payload: ${resp.body}';
          } else {
            lastError = 'HTTP ${resp.statusCode}: ${resp.body}';
            final shouldRetry =
                attempt == 0 && (resp.statusCode >= 500 || resp.statusCode == 429);
            if (shouldRetry) {
              await Future.delayed(routineNotifyRetryDelay);
              continue;
            }
          }
          break;
        } catch (e) {
          lastError = '$e';
          if (attempt == 0) {
            await Future.delayed(routineNotifyRetryDelay);
          }
        } finally {
          client.close();
        }
      }

      if (!delivered) {
        final detail =
            'Telegram routine notification delivery failed (chat=$chatId): $lastError';
        developer.log(detail, name: 'TelegramService');
        unawaited(ScreenAutomationService.logToNative('[TelegramService] $detail'));
        return (ok: false, statusMessage: detail);
      }
    }

    return (ok: true, statusMessage: 'Sent to chat $chatId.');
  }

  /// Sends a test notification to verify bot token and linked chat ID from Settings.
  static Future<({bool ok, String statusMessage})> sendRoutineTestMessage({
    String? botTokenOverride,
    String? chatIdOverride,
  }) {
    return _enqueueRoutineNotificationFuture(() async {
      final target = await _resolveRoutineNotificationTarget(
        botTokenOverride: botTokenOverride,
        chatIdOverride: chatIdOverride,
      );
      if (target.botToken.isEmpty) {
        return (
          ok: false,
          statusMessage: 'Enter your Telegram Bot Token first.',
        );
      }
      if (target.chatId.isEmpty) {
        return (
          ok: false,
          statusMessage:
              'No Telegram Chat ID linked yet. Send any message (e.g. /start) to your bot in Telegram or paste your Chat ID above.',
        );
      }

      return _postRoutineNotificationText(
        botToken: target.botToken,
        chatId: target.chatId,
        message:
            '✅ PrivateAgent routine notifications are connected!\n'
            '📱 Chat ID: ${target.chatId}\n'
            '🤖 Enabled in Settings: ${target.isEnabled ? "Yes" : "Not yet — turn on Enable Telegram Bot"}',
      );
    });
  }

  static Future<T> _enqueueRoutineNotificationFuture<T>(
    Future<T> Function() action,
  ) {
    final completer = Completer<T>();
    final next = _routineNotifyQueue.then((_) async {
      try {
        final result = await action();
        if (!completer.isCompleted) completer.complete(result);
      } catch (e, st) {
        if (!completer.isCompleted) completer.completeError(e, st);
      }
    });
    _routineNotifyQueue = next.catchError((_) {});
    return completer.future;
  }

  /// Returns true if [update] should be delivered to Telegram under [level].
  static bool shouldEmitProgressForLevel(
    RoutineTelegramNotifyLevel level,
    RoutineProgressUpdate update,
  ) {
    switch (level) {
      case RoutineTelegramNotifyLevel.off:
      case RoutineTelegramNotifyLevel.hitlOnly:
      case RoutineTelegramNotifyLevel.basic:
        return false;
      case RoutineTelegramNotifyLevel.important:
        if (update.kind == 'skill_matched' ||
            update.kind == 'blocked' ||
            update.kind == 'recovery') {
          return true;
        }
        if (update.kind == 'action') {
          if (update.action == 'done') return false;
          if (update.success == false) return true;
          return _importantProgressActions.contains(update.action);
        }
        return false;
      case RoutineTelegramNotifyLevel.detailed:
        return true;
    }
  }

  static String _formatProgressActionLine(RoutineProgressUpdate update) {
    final action = update.action ?? '';
    final params = update.params ?? const <String, dynamic>{};
    switch (action) {
      case 'open_app':
        final target =
            (params['app_name'] ?? params['package'] ?? params['name'] ?? '')
                .toString()
                .trim();
        return target.isEmpty ? 'Open app' : 'Open app "$target"';
      case 'type_text':
        final text = (params['text'] ?? '').toString();
        return 'Type "${_truncate(text, 70)}"';
      case 'click_text':
        final target = (params['text'] ?? '').toString();
        return 'Tap "${_truncate(target, 60)}"';
      case 'click_at':
        return 'Tap (${params['x']}, ${params['y']})';
      case 'long_press':
        return 'Long press (${params['x']}, ${params['y']})';
      case 'scroll':
        return 'Scroll ${params['direction'] ?? 'down'}';
      case 'swipe':
        return 'Swipe screen';
      case 'press_back':
        return 'Press Back';
      case 'press_home':
        return 'Press Home';
      case 'press_enter':
        return 'Press Enter';
      case 'wait':
        return 'Wait';
      case 'lock_screen':
        return 'Lock screen';
      case 'done':
        return 'Signal done: ${_truncate(update.message, 120)}';
      default:
        return update.message;
    }
  }

  /// Sends step-level routine progress to Telegram according to [routine.telegramNotifyLevel].
  static Future<void> notifyRoutineProgress({
    required AutonomousRoutine routine,
    required RoutineProgressUpdate update,
    String? triggerType,
    Map<String, dynamic>? triggerPayload,
  }) {
    if (!shouldEmitProgressForLevel(routine.telegramNotifyLevel, update)) {
      return Future<void>.value();
    }

    final isDetailed =
        routine.telegramNotifyLevel == RoutineTelegramNotifyLevel.detailed;
    final stepBadge = update.maxSteps > 0 && update.step > 0
        ? ' [Step ${update.step}/${update.maxSteps}]'
        : '';
    final llmBadge = isDetailed && (update.llmDurationMs ?? 0) > 0
        ? ' (${(update.llmDurationMs! / 1000).toStringAsFixed(1)}s LLM)'
        : '';

    String message;
    switch (update.kind) {
      case 'skill_matched':
        message = '🧩 ${routine.name}$stepBadge\n• ${update.message}';
        break;
      case 'recovery':
        message = '🛟 ${routine.name}$stepBadge\n• ${update.message}';
        break;
      case 'blocked':
        message = '⚠️ ${routine.name}$stepBadge\n• ${update.message}';
        break;
      case 'evaluator':
        final reasonLine =
            isDetailed && (update.reasoning ?? '').trim().isNotEmpty
                ? '\n💭 ${_truncate(update.reasoning!, 140)}'
                : '';
        message =
            '🔎 ${routine.name}$stepBadge$llmBadge\n• ${update.message}$reasonLine';
        break;
      case 'phase':
        message = '🤖 ${routine.name}$stepBadge\n• ${update.message}';
        break;
      case 'action':
      default:
        final icon = update.success == false ? '❌' : '▶️';
        final actionLine = _formatProgressActionLine(update);
        final statusSuffix =
            update.success == false ? ' — FAILED' : (isDetailed ? ' — ok' : '');
        final reasonLine =
            isDetailed && (update.reasoning ?? '').trim().isNotEmpty
                ? '\n💭 ${_truncate(update.reasoning!, 140)}'
                : '';
        message =
            '$icon ${routine.name}$stepBadge$llmBadge\n• $actionLine$statusSuffix$reasonLine';
        break;
    }

    return _enqueueRoutineNotification(() async {
      final target = await _resolveRoutineNotificationTarget();
      if (!target.isEnabled ||
          target.botToken.isEmpty ||
          target.chatId.isEmpty) {
        return;
      }
      await _postRoutineNotificationText(
        botToken: target.botToken,
        chatId: target.chatId,
        message: message,
      );
    });
  }

  /// Notify the user via Telegram about autonomous routine activities
  static Future<void> notifyRoutineActivity({
    required String routineName,
    required String event, // 'triggered', 'postponed', 'completed', 'failed'
    RoutineTelegramNotifyLevel? notifyLevel,
    String? goalPrompt,
    String? reason,
    String? result,
    String? triggerType,
    Map<String, dynamic>? triggerPayload,
  }) {
    if (notifyLevel != null && !notifyLevel.sendsStatusSummary) {
      return Future<void>.value();
    }

    final label = _triggerLabel(triggerType);
    final audit = TriggerRegistry.extractAuditFields(triggerType, triggerPayload);
    final eventContext = (audit['sender']!.isNotEmpty || audit['snippet']!.isNotEmpty)
        ? '\n🔎 Event: ${_truncate([audit['sender']!, audit['snippet']!].where((s) => s.isNotEmpty).join(' — '), 120)}'
        : '';

    String message;
    switch (event) {
      case 'triggered':
        message = '$label Triggered\n\n'
            '📌 Routine: $routineName$eventContext\n'
            '🎯 Goal: ${goalPrompt ?? "Autonomous routine"}\n'
            '⏳ Status: Executing in background...';
        break;
      case 'postponed':
        message = '⏳ $label Postponed\n\n'
            '📌 Routine: $routineName$eventContext\n'
            '⚠️ Reason: ${reason ?? "User is actively using the screen."}\n'
            '🔁 Will retry in 5 minutes.';
        break;
      case 'completed':
        message = '✅ $label Completed\n\n'
            '📌 Routine: $routineName$eventContext\n'
            '🏁 Result: ${result ?? "Done."}';
        break;
      case 'failed':
        message = '❌ $label Failed\n\n'
            '📌 Routine: $routineName$eventContext\n'
            '⚠️ Details: ${reason ?? result ?? "Routine did not complete."}';
        break;
      case 'cancelled':
        message = '🛑 $label Stopped\n\n'
            '📌 Routine: $routineName$eventContext\n'
            'ℹ️ Status: ${reason ?? result ?? "Cancelled by user."}';
        break;
      case 'paused':
        message = '⏸️ Routine Auto-Paused\n\n'
            '📌 Routine: $routineName$eventContext\n'
            '⚠️ Reason: ${reason ?? "Reached consecutive failure limit."}';
        break;
      default:
        message = '🤖 Routine Update: $routineName ($event)';
    }

    return _enqueueRoutineNotification(() async {
      final target = await _resolveRoutineNotificationTarget();
      if (!target.isEnabled ||
          target.botToken.isEmpty ||
          target.chatId.isEmpty) {
        final missing = !target.isEnabled
            ? 'telegram_enabled=false'
            : (target.botToken.isEmpty ? 'missing bot_token' : 'missing chat_id');
        final skipMsg =
            'Skipped Telegram "$event" update for "$routineName" ($missing).';
        developer.log(skipMsg, name: 'TelegramService');
        unawaited(
          ScreenAutomationService.logToNative('[TelegramService] $skipMsg'),
        );
        return;
      }

      await _postRoutineNotificationText(
        botToken: target.botToken,
        chatId: target.chatId,
        message: message,
      );
    });
  }

  static String _truncate(String text, int maxLen) {
    final clean = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (clean.length <= maxLen) return clean;
    return '${clean.substring(0, maxLen - 1).trimRight()}…';
  }

  void dispose() {
    if (identical(_activeInstance, this)) {
      _activeInstance = null;
    }
    _stopObserverDisposer?.call();
    _stopObserverDisposer = null;
    stopPolling();
  }
}

class _PendingPersonaSelection {
  final String requestId;
  final String chatId;
  final AgentPersona suggestedPersona;
  final List<AgentPersona> options;
  final Completer<AgentPersona?> completer;

  const _PendingPersonaSelection({
    required this.requestId,
    required this.chatId,
    required this.suggestedPersona,
    required this.options,
    required this.completer,
  });
}

class _PendingCheckpoint {
  final String requestId;
  final String chatId;
  final String? taskId;
  final HumanInputRequest request;
  final Completer<HumanInputResponse> completer;
  final DateTime createdAt;
  final List<String> promptMessageIds = [];
  String? primaryMessageId;

  _PendingCheckpoint({
    required this.requestId,
    required this.chatId,
    this.taskId,
    required this.request,
    required this.completer,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();
}
