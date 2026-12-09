import 'dart:async';
import 'dart:developer' as developer;
import 'package:shared_preferences/shared_preferences.dart';
import '../models/chat_message.dart';
import 'action_handler.dart';
import 'ai_service.dart';
import 'app_launcher_service.dart';
import 'custom_skill_service.dart';
import 'persona_memory_service.dart';
import 'persona_service.dart';
import 'routine_ledger_service.dart';
import 'routine_scheduler_service.dart';
import 'routine_service.dart';
import 'screen_automation_service.dart';
import 'task_executor.dart';
import 'telegram_service.dart';

/// Shared singleton runtime that initializes and hosts background automation
/// services ([AiService], [ActionHandler], [RoutineSchedulerService],
/// [TelegramService]) independently of any Android Activity lifecycle.
///
/// Initializing this before `runApp()` lets the cached background `FlutterEngine`
/// handle Telegram commands, Persona routing, and autonomous routines even while
/// the screen is locked or [MainActivity] is closed.
class AgentRuntimeService {
  static final AgentRuntimeService _instance = AgentRuntimeService._internal();
  factory AgentRuntimeService() => _instance;
  AgentRuntimeService._internal();

  final AiService aiService = AiService();
  final ActionHandler actionHandler = ActionHandler();
  late final TelegramService telegramService = TelegramService(
    actionHandler,
    aiService,
  );

  final List<ChatMessage> _pendingUiMessages = [];
  final StreamController<ChatMessage> _uiMessageController =
      StreamController<ChatMessage>.broadcast();

  bool _initialized = false;
  Future<void>? _initFuture;
  bool hasAttachedUiListener = false;

  bool get isInitialized => _initialized;
  Stream<ChatMessage> get telegramUiStream => _uiMessageController.stream;

  void _recordTelegramUiMessage(String role, String text) {
    final msg = ChatMessage(role: role, content: text);
    if (!hasAttachedUiListener) {
      if (_pendingUiMessages.length >= 100) {
        _pendingUiMessages.removeAt(0);
      }
      _pendingUiMessages.add(msg);
    }
    if (!_uiMessageController.isClosed) {
      _uiMessageController.add(msg);
    }
  }

  /// Drains any Telegram log messages accumulated while UI was detached.
  List<ChatMessage> takePendingUiMessages() {
    if (_pendingUiMessages.isEmpty) return const [];
    final copy = List<ChatMessage>.from(_pendingUiMessages);
    _pendingUiMessages.clear();
    return copy;
  }

  Future<void> ensureInitialized() {
    if (_initialized) return Future<void>.value();
    return _initFuture ??= _doInit().whenComplete(() {
      if (!_initialized) {
        _initFuture = null;
      }
    });
  }

  Future<void> _doInit() async {
    try {
      await aiService.init();
    } catch (e) {
      developer.log('AiService init error: $e', name: 'PrivateAgent');
    }
    try {
      await CustomSkillService().init();
    } catch (e) {
      developer.log('CustomSkillService init error: $e', name: 'PrivateAgent');
    }
    try {
      await PersonaService().init();
    } catch (e) {
      developer.log('PersonaService init error: $e', name: 'PrivateAgent');
    }
    try {
      await PersonaMemoryService().loadMemory(
        PersonaService().getActivePersona().id,
      );
    } catch (e) {
      developer.log('PersonaMemoryService init error: $e', name: 'PrivateAgent');
    }
    try {
      await RoutineService().init();
    } catch (e) {
      developer.log('RoutineService init error: $e', name: 'PrivateAgent');
    }
    try {
      await RoutineLedgerService().init();
    } catch (e) {
      developer.log('RoutineLedgerService init error: $e', name: 'PrivateAgent');
    }

    TaskExecutor? activeRoutineExecutor;
    try {
      await RoutineSchedulerService().init(
        onExecuteRoutineWithTrigger: (
          routine, {
          wasLockedInitially = false,
          triggerType,
          triggerPayload,
        }) async {
          activeRoutineExecutor = TaskExecutor(
            aiService: aiService,
            screenService: ScreenAutomationService(),
            appLauncher: AppLauncherService(),
            shizukuService: actionHandler.shizuku,
            onProgress: (msg) {
              developer.log('Routine progress: $msg', name: 'PrivateAgent');
            },
            onRoutineProgress: (update) {
              RoutineSchedulerService().emitRoutineProgress(routine, update);
            },
            onConfirmationRequired: (prompt) async {
              if (telegramService.isEnabled) {
                return await telegramService.requestConfirmation(prompt);
              }
              return true;
            },
          );
          return await activeRoutineExecutor!.executeAutonomousRoutine(
            routine,
            wasLockedInitially: wasLockedInitially,
            triggerType: triggerType,
            triggerPayload: triggerPayload,
          );
        },
        onCancelExecution: () {
          activeRoutineExecutor?.cancel();
        },
        onGetLastRoutineOutcome: () =>
            activeRoutineExecutor?.lastRoutineOutcomeStatus,
      );
    } catch (e) {
      developer.log('RoutineSchedulerService init error: $e', name: 'PrivateAgent');
    }

    telegramService.onUiMessage = _recordTelegramUiMessage;

    try {
      await telegramService.init();
    } catch (e) {
      developer.log('TelegramService init error: $e', name: 'PrivateAgent');
    }

    final screenService = ScreenAutomationService();
    try {
      await screenService.markDartReady();
      unawaited(RoutineSchedulerService().drainPendingRoutines());
      unawaited(telegramService.checkPendingMessages());
    } catch (e) {
      developer.log('Dart ready / queue drain error: $e', name: 'PrivateAgent');
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      final bgServiceEnabled =
          prefs.getBool('background_service_enabled') ?? true;
      final hasActiveRoutineTriggers = RoutineService()
          .getActiveRoutines()
          .any((r) => r.enabledTriggers.isNotEmpty);
      if (bgServiceEnabled ||
          telegramService.isEnabled ||
          hasActiveRoutineTriggers) {
        await screenService.startBackgroundService(
          botToken: telegramService.botToken,
          telegramEnabled: telegramService.isEnabled,
        );
      }
    } catch (e) {
      developer.log('Background service start error: $e', name: 'PrivateAgent');
    }

    unawaited(() async {
      try {
        await actionHandler.shizuku.checkAvailability().timeout(
              const Duration(seconds: 3),
            );
      } catch (e) {
        developer.log('Shizuku check skipped: $e', name: 'PrivateAgent');
      }
    }());

    _initialized = true;
  }
}
