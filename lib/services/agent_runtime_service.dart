import 'dart:async';
import 'dart:developer' as developer;
import 'package:shared_preferences/shared_preferences.dart';
import '../models/agent_tool.dart';
import '../models/chat_message.dart';
import '../models/hitl_request.dart';
import 'action_handler.dart';
import 'ai_service.dart';
import 'app_launcher_service.dart';
import 'custom_skill_service.dart';
import 'hardware_settings_service.dart';
import 'hitl_settings_service.dart';
import 'in_app_hitl_service.dart';
import 'persona_memory_service.dart';
import 'persona_service.dart';
import 'routine_ledger_service.dart';
import 'routine_scheduler_service.dart';
import 'routine_service.dart';
import 'screen_automation_service.dart';
import 'task_executor.dart';
import 'task_queue_service.dart';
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
      await HardwareSettingsService().init();
    } catch (e) {
      developer.log('HardwareSettingsService init error: $e', name: 'PrivateAgent');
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
    try {
      await HitlSettingsService().init();
    } catch (e) {
      developer.log('HitlSettingsService init error: $e', name: 'PrivateAgent');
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
          final normalizedTrigger = (triggerType ?? '').trim().toLowerCase();
          final isLocalUiManual =
              normalizedTrigger.isEmpty || normalizedTrigger == 'manual';
          final telegramCanHitl = telegramService.canDeliverHitl &&
              routine.telegramNotifyLevel.allowsHitl;

          final bool useInAppHitl = isLocalUiManual;
          final bool useTelegramHitl = !isLocalUiManual && telegramCanHitl;
          final String? channelLabel =
              useInAppHitl ? 'In-App' : (useTelegramHitl ? 'Telegram' : null);

          Future<HumanInputResponse> Function(HumanInputRequest)?
              humanInputHandler;
          Future<bool> Function(HumanNotificationRequest)? notifyHandler;
          HitlSuspendWaiter? suspendWaiter;

          if (useInAppHitl) {
            humanInputHandler = (req) => InAppHitlService().requestHumanInput(
                  req,
                  taskId: TaskQueueService().currentTaskId,
                  bringToForeground: true,
                );
            notifyHandler = (req) async {
              await InAppHitlService().sendHumanNotification(req);
              return true;
            };
            suspendWaiter = (req, waitFn) =>
                RoutineSchedulerService().suspendCurrentRunForHitl(
                  routine: routine,
                  request: req,
                  waitFn: waitFn,
                  isInAppChannel: true,
                  onAfterInAppResume: (preYieldPackage) async {
                    if (preYieldPackage != null &&
                        preYieldPackage.isNotEmpty &&
                        !preYieldPackage.startsWith(
                          'com.orailnoor.privateagent',
                        )) {
                      await ScreenAutomationService()
                          .launchPackage(preYieldPackage);
                      await Future<void>.delayed(
                        const Duration(milliseconds: 350),
                      );
                    }
                  },
                );
          } else if (useTelegramHitl) {
            humanInputHandler = telegramService.requestHumanInput;
            notifyHandler = telegramService.sendHumanNotification;
            suspendWaiter = (req, waitFn) =>
                RoutineSchedulerService().suspendCurrentRunForHitl(
                  routine: routine,
                  request: req,
                  waitFn: waitFn,
                  isInAppChannel: false,
                );
          }

          final executor = TaskExecutor(
            aiService: aiService,
            screenService: ScreenAutomationService(),
            appLauncher: AppLauncherService(),
            shizukuService: actionHandler.shizuku,
            originContext: TaskOriginContext.routine(
              isManual: isLocalUiManual,
              allowTelegramMedia: telegramCanHitl ||
                  (!isLocalUiManual && routine.telegramNotifyLevel.sendsStatusSummary),
              routineName: routine.name,
            ),
            onDeliverMedia: (!isLocalUiManual &&
                    (telegramCanHitl ||
                        routine.telegramNotifyLevel.sendsStatusSummary))
                ? (att) => TelegramService.notifyRoutineMedia(
                      routine: routine,
                      attachment: att,
                    )
                : null,
            onProgress: (msg) {
              developer.log('Routine progress: $msg', name: 'PrivateAgent');
            },
            onRoutineProgress: (update) {
              RoutineSchedulerService().emitRoutineProgress(routine, update);
            },
            onConfirmationRequired: (prompt) async {
              if (useTelegramHitl) {
                return await telegramService.requestConfirmation(prompt);
              }
              if (useInAppHitl) {
                final resp = await InAppHitlService().requestHumanInput(
                  HumanInputRequest(
                    question: prompt,
                    inputType: HumanInputType.confirm,
                    timeout: HitlSettingsService().timeoutDuration,
                    taskTitle: routine.name,
                    originChannel: 'in_app',
                  ),
                  taskId: TaskQueueService().currentTaskId,
                  bringToForeground: true,
                );
                return resp.answered && resp.approved == true;
              }
              return true;
            },
            onHumanInputRequired: humanInputHandler,
            onNotifyHuman: notifyHandler,
            onSuspendForHumanInput: suspendWaiter,
            hitlChannelLabel: channelLabel,
          );
          activeRoutineExecutor = executor;
          RoutineSchedulerService().registerCurrentRunCancelHandler(
            executor.cancel,
          );
          try {
            return await executor.executeAutonomousRoutine(
              routine,
              wasLockedInitially: wasLockedInitially,
              triggerType: triggerType,
              triggerPayload: triggerPayload,
            );
          } finally {
            RoutineSchedulerService().setCurrentRunOutcome(
              executor.lastRoutineOutcomeStatus,
            );
          }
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
