import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'ai_service.dart';
import 'screen_automation_service.dart';
import 'app_launcher_service.dart';
import 'notification_service.dart';
import 'task_history_logger.dart';
import 'shizuku_service.dart';
import 'skill_memory_service.dart';
import 'recovery_engine.dart';
import 'skill_router_service.dart';
import '../models/saved_skill.dart';
import '../models/custom_skill.dart';
import '../models/agent_persona.dart';
import '../models/autonomous_routine.dart';
import '../models/hitl_request.dart';
import '../models/routine_trigger.dart';
import 'hitl_settings_service.dart';
import 'persona_service.dart';
import 'persona_memory_service.dart';
import 'routine_ledger_service.dart';
import 'custom_skill_service.dart';
import 'trigger_registry.dart';
import '../models/agent_tool.dart';
import 'agent_tool_registry.dart';

/// Structured progress update emitted while executing an autonomous routine.
class RoutineProgressUpdate {
  final int step;
  final int maxSteps;

  /// One of `'skill_matched'`, `'phase'`, `'action'`, `'evaluator'`,
  /// `'recovery'`, or `'blocked'`.
  final String kind;
  final String message;
  final String? action;
  final Map<String, dynamic>? params;
  final String? reasoning;
  final bool? success;
  final int? llmDurationMs;

  const RoutineProgressUpdate({
    required this.step,
    required this.maxSteps,
    required this.kind,
    required this.message,
    this.action,
    this.params,
    this.reasoning,
    this.success,
    this.llmDurationMs,
  });
}

/// Executes multi-step UI automation tasks using LLM-guided screen reading.
///
/// Flow: User gives high-level goal → LLM reads screen → decides next action →
/// executes → reads screen again → repeats until goal is complete.
class TaskExecutor {
  final AiService _aiService;
  final ScreenAutomationService _screenService;
  final AppLauncherService _appLauncher;
  final ShizukuService _shizukuService;
  final NotificationService _notificationService = NotificationService();
  final SkillMemoryService _skillMemory = SkillMemoryService();
  final RecoveryEngine _recoveryEngine = RecoveryEngine();
  final PersonaMemoryService _personaMemory;

  /// Callback to report progress messages to the UI
  final void Function(String message)? onProgress;

  /// Callback to emit structured progress updates during autonomous routines.
  final void Function(RoutineProgressUpdate update)? onRoutineProgress;

  /// Callback to request user confirmation at sensitive checkpoints
  final Future<bool> Function(String prompt)? onConfirmationRequired;

  /// Callback to request structured human input (`confirm`, `choice`, `text`)
  /// during task or routine execution.
  final Future<HumanInputResponse> Function(HumanInputRequest request)?
      onHumanInputRequired;

  /// Callback to deliver non-blocking progress notifications to the user.
  final Future<bool> Function(HumanNotificationRequest notification)?
      onNotifyHuman;

  /// Optional suspend/yield wrapper invoked around [onHumanInputRequired] so
  /// long human waits release queued screen slots and wake locks.
  final HitlSuspendWaiter? onSuspendForHumanInput;

  /// Human-readable label for the active HITL channel (e.g. `'In-App'`, `'Telegram'`).
  final String? hitlChannelLabel;

  /// Explicit origin context for channel-aware tool prompting and attachment delivery.
  final TaskOriginContext? originContext;

  /// Optional live callback fired when `deliver_media` sends an attachment mid-task.
  final DeliverMediaCallback? onDeliverMedia;

  /// Shared unified registry of native device, file, camera, and OS tools.
  final AgentToolRegistry _toolRegistry;

  /// Attachments captured or prepared during the latest task/routine execution.
  List<TaskAttachment> lastTaskAttachments = [];

  bool _hasAccessibility = true;
  String? _latestCapturePath;
  bool _usedDynamicTools = false;

  /// Set to true to cancel the running task
  bool _cancelled = false;
  Completer<void>? _cancelCompleter;

  /// Explicit outcome status of the latest [executeAutonomousRoutine] invocation:
  /// `'success'`, `'failed'`, `'cancelled'`, `'timeout'`, `'hitl_timeout'`, or `'max_steps'`.
  String? lastRoutineOutcomeStatus;

  TaskExecutor({
    required AiService aiService,
    required ScreenAutomationService screenService,
    required AppLauncherService appLauncher,
    required ShizukuService shizukuService,
    PersonaMemoryService? personaMemoryService,
    this.onProgress,
    this.onRoutineProgress,
    this.onConfirmationRequired,
    this.onHumanInputRequired,
    this.onNotifyHuman,
    this.onSuspendForHumanInput,
    this.hitlChannelLabel,
    this.originContext,
    this.onDeliverMedia,
    AgentToolRegistry? toolRegistry,
  }) : _aiService = aiService,
       _screenService = screenService,
       _appLauncher = appLauncher,
       _shizukuService = shizukuService,
       _personaMemory = personaMemoryService ?? PersonaMemoryService(),
       _toolRegistry = toolRegistry ??
           AgentToolRegistry(
             screenAutomation: screenService,
             appLauncher: appLauncher,
             shizuku: shizukuService,
           );

  /// Cancel the currently running task — takes effect immediately
  void cancel() {
    _cancelled = true;
    final completer = _cancelCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  /// Waits for [duration] unless [cancel] is invoked, returning `false` on cancel.
  Future<bool> _cancellableDelay(Duration duration) async {
    if (_cancelled) return false;
    final completer = _cancelCompleter;
    if (completer == null) {
      await Future.delayed(duration);
      return !_cancelled;
    }
    if (completer.isCompleted) return false;
    await Future.any<void>([
      Future<void>.delayed(duration),
      completer.future,
    ]);
    return !_cancelled;
  }

  /// Races an async operation against [cancel], returning `null` if cancelled.
  Future<T?> _raceWithCancel<T>(Future<T?> operation) async {
    if (_cancelled) return null;
    final completer = _cancelCompleter ??= Completer<void>();
    if (completer.isCompleted) return null;
    final result = await Future.any<T?>([
      operation.then<T?>((value) => value).catchError((Object e, StackTrace st) {
        if (_cancelled) return null;
        return Future<T?>.error(e, st);
      }),
      completer.future.then<T?>((_) => null),
    ]);
    return _cancelled ? null : result;
  }

  static const String _taskSystemPrompt = '''
You are a phone automation agent. You are given a TASK and the current SCREEN content.
You must decide what single action to take next to accomplish the task.

Respond with ONLY a JSON object (no markdown, no code fences):
{
  "action": "action_name",
  "params": {"key": "value"},
  "reasoning": "why you chose this action",
  "is_complete": false,
  "final_response": "optional full answer or extracted text for the user when completing an informational task"
}

Available actions:
- click_text: {"text": "exact text to click"} - Click an element by its visible text
- click_at: {"x": 540, "y": 960} - Click at screen coordinates (use bounds from screen dump)
- type_text: {"text": "hello", "field_hint": "optional hint"} - Type into the focused/first edit field
- press_enter: {} - Press the Enter/Search key on the keyboard to submit a search/form
- scroll: {"direction": "down"} - Scroll down/up on the current view
- swipe: {"startX": 540, "startY": 2000, "endX": 540, "endY": 500} - Swipe from start to end coordinates (e.g. open app drawer, navigate carousels)
- press_back: {} - Press the back button
- press_home: {} - Press the home button
- open_app: {"app_name": "WhatsApp"} - Open an app
- lock_screen: {} - Lock the phone screen (ONLY use when the user deliberately asks to lock the phone)
- wait: {} - Wait a moment for content to load
- done: {} - Task is complete

Rules:
- You will receive a TEXT DUMP of the accessibility tree containing exact text strings and center coordinates.
- ALWAYS use the text dump to decide your next action.
- If you need to click something, prefer using `click_text`. If the element does not have text, use `click_at` with the coordinates provided in the text dump.
- When typing in a search box, you MUST click it first, wait a step, and THEN type.
- After typing a search query, use `press_enter` once. If the screen does not change, click the exact visible suggestion text. Do not repeat the same submit action more than twice.
- Never scroll or swipe more than three times in a row. After three scrolls, choose the best visible result or take a different action instead of continuing to browse indefinitely.
- Set is_complete=true ONLY when the task is fully done.
- Once a message has been typed and Send is clicked, NEVER click Send or a Voice/Mic button again — immediately return {"action": "done", "is_complete": true}.
- When finishing an informational/reading task (e.g., summarizing messages, reading emails, checking values on screen), include the complete extracted details in "final_response".
- If you need to find something by scrolling, scroll and then check the screen again.
- If you need to open an app (like Wikipedia, Spotify, etc.) and you cannot find it after a couple of scrolls, ASSUME it is not installed. Immediately open Chrome or Google to search for the info on the web instead.
- If stuck after 3 attempts, set is_complete=true and explain in reasoning.
- Keep reasoning very brief (1 sentence)
''';

  bool get isHitlEnabled =>
      onHumanInputRequired != null || onNotifyHuman != null;

  TaskOriginContext get _effectiveOriginContext {
    if (originContext != null) return originContext!;
    final lower = (hitlChannelLabel ?? '').toLowerCase();
    if (lower.contains('telegram')) return TaskOriginContext.telegram();
    if (lower.contains('overlay')) return TaskOriginContext.overlay();
    return TaskOriginContext.homeChat();
  }

  String _buildTaskSystemPrompt() {
    final buf = StringBuffer(_taskSystemPrompt);
    buf.writeln();
    buf.writeln(_toolRegistry.buildTaskLoopToolsPrompt(origin: _effectiveOriginContext));
    if (!isHitlEnabled) return buf.toString();
    final channelDesc = hitlChannelLabel ?? _effectiveOriginContext.channelLabel;
    buf.writeln('\nHUMAN-IN-THE-LOOP TOOLS (Channel: $channelDesc):');
    if (onNotifyHuman != null) {
      buf.writeln(
        '- notify_user: {"message": "concise status update", "include_screenshot": false} - Send a non-blocking update to the user and immediately continue working (do not wait for a reply).',
      );
    }
    if (onHumanInputRequired != null) {
      buf.writeln(
        '- ask_human: {"question": "clear question for user", "input_type": "confirm|choice|text", "options": ["Option A", "Option B"], "include_screenshot": true, "sensitive": false} - Pause execution and wait for user approval, missing info, CAPTCHA/2FA/OTP (set "sensitive": true for OTP/passwords/secret codes so values are redacted from logs/memory), or a choice. Set is_complete=false when calling ask_human.',
      );
    }
    buf.writeln(
      'HITL Rules:\n'
      '- Only call ask_human when genuinely blocked, facing ambiguity, missing required details/2FA, or before high-risk irreversible actions (purchases, deletions, unfamiliar recipients).\n'
      '- When ask_human returns HUMAN REPLY, act immediately on the provided answer on your next step.',
    );
    return buf.toString();
  }

  static String _redactSensitiveText(String text, List<String> secrets) {
    var out = text;
    for (final s in secrets) {
      if (s.isNotEmpty) {
        out = out.replaceAll(s, '[REDACTED]');
      }
    }
    return out;
  }

  static String _formatWaitDurationForPrompt(int? durationMs) {
    if (durationMs == null || durationMs < 1000) return '';
    final d = Duration(milliseconds: durationMs);
    if (d.inMinutes >= 60) {
      return '${d.inHours}h ${d.inMinutes % 60}m';
    }
    if (d.inMinutes >= 1) {
      return '${d.inMinutes}m ${d.inSeconds % 60}s';
    }
    return '${d.inSeconds}s';
  }

  /// Extract JSON safely even if wrapped in markdown or conversational text
  String _extractJson(String text) => AiService.extractJsonObject(text);

  /// Execute a multi-step task with LLM guidance.
  /// Optional [sandboxSkill], [sandboxPersona], and [sandboxParameters] allow
  /// isolated on-device evaluation of draft Skills/Personas from the Hub without
  /// touching saved SkillMemory or global active persona settings.
  /// Optional [overridePersona] applies a per-request persona (e.g. from Auto-Select
  /// or Telegram confirmation) without changing global active settings.
  Future<String> executeTask(
    String userGoal, {
    CustomSkill? sandboxSkill,
    AgentPersona? sandboxPersona,
    AgentPersona? overridePersona,
    Map<String, String>? sandboxParameters,
  }) async {
    _cancelled = false;
    _cancelCompleter = Completer<void>();
    await _screenService.setTaskKeepAwake(true, owner: 'task_executor');
    if (_cancelled) {
      await _screenService.setTaskKeepAwake(false, owner: 'task_executor');
      return 'Task cancelled.';
    }
    try {
      return await _executeTaskInternal(
        userGoal,
        sandboxSkill: sandboxSkill,
        sandboxPersona: sandboxPersona,
        overridePersona: overridePersona,
        sandboxParameters: sandboxParameters,
      );
    } finally {
      await _screenService.setTaskKeepAwake(false, owner: 'task_executor');
    }
  }

  Future<String> _executeTaskInternal(
    String userGoal, {
    CustomSkill? sandboxSkill,
    AgentPersona? sandboxPersona,
    AgentPersona? overridePersona,
    Map<String, String>? sandboxParameters,
  }) async {
    final isSandboxMode = sandboxSkill != null || sandboxPersona != null;
    final effectivePersona = sandboxPersona ??
        overridePersona ??
        (PersonaService().isAutoPersonaMode
            ? PersonaService().getDefaultFallbackPersona()
            : PersonaService().getActivePersona());
    final personaModifier = effectivePersona.systemPromptModifier.trim().isNotEmpty
        ? '\nPERSONA INSTRUCTIONS (${effectivePersona.name}):\n${effectivePersona.systemPromptModifier.trim()}\n'
        : '';

    await ScreenAutomationService.logToNative(
      "[TaskExecutor] executeTask() CALLED with goal: $userGoal (sandbox=$isSandboxMode, persona=${effectivePersona.id})",
    );
    _cancelCompleter ??= Completer<void>();
    if (_cancelled) {
      return 'Task cancelled.';
    }

    lastTaskAttachments = [];
    _latestCapturePath = null;
    _usedDynamicTools = false;

    await ScreenAutomationService.logToNative(
      "[TaskExecutor] Checking if accessibility service is running...",
    );
    final isRunning = await _screenService.isServiceRunning();
    _hasAccessibility = isRunning;
    await ScreenAutomationService.logToNative(
      "[TaskExecutor] Accessibility service isRunning = $isRunning",
    );

    final results = <String>[];
    final executionTrace = <dynamic>[];
    final List<Map<String, dynamic>> memoryObservations = [];
    int totalTokens = 0;
    int totalLlmDurationMs = 0;
    int currentStepNumber = 0;
    bool historyLogged = false;
    Map<String, dynamic>? inFlightStepDebug;
    Stopwatch? activeLlmStopwatch;
    final runStopwatch = Stopwatch()..start();

    Future<void> logTerminalHistory(String status, int stepsTaken) async {
      if (historyLogged) return;
      historyLogged = true;
      runStopwatch.stop();
      if (activeLlmStopwatch != null) {
        activeLlmStopwatch!.stop();
        final partialMs = activeLlmStopwatch!.elapsedMilliseconds;
        totalLlmDurationMs += partialMs;
        inFlightStepDebug?['llm_duration_ms'] ??= partialMs;
        activeLlmStopwatch = null;
      }
      if (executionTrace.isNotEmpty && executionTrace.first is Map) {
        final summary = executionTrace.first as Map<String, dynamic>;
        summary['run_duration_ms'] = runStopwatch.elapsedMilliseconds;
        summary['total_llm_duration_ms'] = totalLlmDurationMs;
      }
      await TaskHistoryLogger.logTask(
        userGoal,
        status,
        totalTokens,
        stepsTaken,
        executionTrace.isNotEmpty ? executionTrace : results,
      );
    }

    results.add('Starting task: $userGoal');
    executionTrace.add({
      'info': 'Starting task: $userGoal',
      'execution_mode': isSandboxMode ? 'sandbox_task' : 'direct_task',
      'persona_id': effectivePersona.id,
      'persona_name': effectivePersona.name,
      'screen_compression': _aiService.useScreenCompression,
      'timestamp': DateTime.now().toIso8601String(),
    });
    _report('Starting task: $userGoal');

    try {
      // Wake and dismiss keyguard if device is currently locked or asleep
      final isInteractiveInitially = await _screenService.isScreenInteractive();
      final isLockedInitially = await _screenService.isKeyguardLocked();
      if (!isInteractiveInitially || isLockedInitially) {
        _report('Device is asleep/locked. Waking and requesting keyguard dismissal...');
        if (!await _wakeAndDismissKeyguardIfNeeded(postSwipeMs: 600)) {
          return 'Task cancelled.';
        }
      }

      // Check skill memory first (bypassed during sandbox evaluation runs)
      final savedSkill =
          isSandboxMode ? null : await _skillMemory.findSkill(userGoal);
      if (savedSkill != null && savedSkill.isReliable) {
        _report(
          'Found saved skill! Replaying ${savedSkill.steps.length} steps...',
        );
        final replaySuccess = await _replaySkill(savedSkill, results, executionTrace);
        if (replaySuccess) {
          results.add('Task complete via skill memory.');
          _report('Task complete (via skill memory).');
          await _notificationService.showTaskCompleteNotification(
            'Task Completed',
            'Agent finished its goal using memory.',
          );
          await logTerminalHistory('Success', savedSkill.steps.length);
          unawaited(_personaMemory.recordExecution(
            persona: effectivePersona,
            aiService: _aiService,
            source: 'task',
            goalOrQuery: userGoal,
            outcome: 'success',
            finalReply: 'Completed via saved skill memory replay.',
            observations: savedSkill.steps
                .asMap()
                .entries
                .map((e) => {
                      'step': e.key + 1,
                      'action': e.value.action,
                      'params': e.value.params,
                      'success': true,
                    })
                .toList(),
          ));
          await _screenService.showToast('Task Complete! (Memory)');
          return 'Done.';
        } else {
          _report('Replay failed, falling back to AI...');
          await _skillMemory.recordFailure(savedSkill.id);
        }
      }

      // Check Custom Skill Recipes (Hybrid Workflow SOPs)
      final skillSetup = await _resolveScopedSkillForExecution(
        goal: userGoal,
        routingInput: userGoal,
        persona: effectivePersona,
        executionMode: isSandboxMode ? 'sandbox_task' : 'direct_task',
        executionTrace: executionTrace,
        results: results,
        sandboxSkill: sandboxSkill,
        sandboxParameters: sandboxParameters,
        onLlmDurationMeasured: (ms) => totalLlmDurationMs += ms,
      );
      if (_cancelled) return 'Task cancelled.';

      final CustomSkill? activeRecipe = skillSetup.activeRecipe;
      final List<ResolvedRecipeStep> expandedRecipeSteps = skillSetup.expandedSteps;
      int recipeStepIndex = 0;
      final Set<int> confirmedRecipeSteps = {};
      final List<String> executedActionHistory = [];

      if (activeRecipe != null && expandedRecipeSteps.isNotEmpty) {
        _report(
          'Executing Skill Recipe: "${activeRecipe.name}" (${expandedRecipeSteps.length} steps)...',
        );
      }

      // Smart pre-launch shortcuts: execute common UI sequences without LLM
      // Skipped when executing a Custom Skill recipe, sandbox run, or without Accessibility.
      final shortcut = (_hasAccessibility && activeRecipe == null && !isSandboxMode)
          ? _getNavigationShortcut(userGoal)
          : null;
      String lastAction = '';
      String lastExactActionKey = '';
      int sameActionCount = 0;
      int sameExactActionCount = 0;
      String lastScreenContent = '';
      int unchangedScreenCount = 0;
      int consecutiveFailures = 0;
      String lastFailedAction = '';
      final List<ActionStep> executedSteps = [];
      final Map<String, int> actionFailureCounts = {};
      bool usedAskHuman = false;
      bool skipNextScreenStall = false;
      String? pendingHitlPromptResult;
      final List<String> sensitiveValues = [];

      if (shortcut != null && shortcut.isNotEmpty) {
        results.add('Using navigation shortcut: ${shortcut.length} steps');
        _report('Using navigation shortcut...');
        for (final step in shortcut) {
          if (_cancelled) break;

          bool success = false;
          if (step.action == 'open_app') {
            final appName = step.params['app_name'] as String? ?? '';
            final res = await _appLauncher.openApp(appName);
            success = res.startsWith('Opened');
            if (!await _cancellableDelay(const Duration(milliseconds: 3000))) {
              break;
            }
          } else if (step.action == 'click_text') {
            final text = step.params['text'] as String? ?? '';
            success = await _screenService.clickByText(text);
            if (!await _cancellableDelay(const Duration(milliseconds: 1500))) {
              break;
            }
          }

          if (success) {
            executedSteps.add(step);
            lastAction = step.action;
          } else {
            break; // Fall back to AI if shortcut step fails
          }
        }
        if (_cancelled) {
          _report('Task cancelled.');
          executionTrace.add({
            'info': 'Task cancelled by user.',
            'timestamp': DateTime.now().toIso8601String(),
          });
          await logTerminalHistory('Cancelled', 0);
          await _screenService.showToast('Task Cancelled');
          return 'Task cancelled.';
        }
      }

      // Only press Home upfront when a UI shortcut or UI-oriented skill recipe runs;
      // pure native tool tasks (camera, files, status, notifications) keep current focus cleanly.
      final recipeStartsWithUi = activeRecipe != null &&
          expandedRecipeSteps.isNotEmpty &&
          _isUiScreenAction(
            expandedRecipeSteps.first.step.actionTypeHint ?? 'custom',
          );
      if (_hasAccessibility && (shortcut != null || recipeStartsWithUi)) {
        final currentPkgAfterShortcut = await _screenService.getCurrentPackage();
        if (currentPkgAfterShortcut == 'com.orailnoor.privateagent' ||
            currentPkgAfterShortcut == 'com.orailnoor.privateagent.beta') {
          _report('Moving to background...');
          await _screenService.pressHome();
          if (!await _cancellableDelay(const Duration(milliseconds: 1500))) {
            _report('Task cancelled.');
            executionTrace.add({
              'info': 'Task cancelled by user.',
              'timestamp': DateTime.now().toIso8601String(),
            });
            await logTerminalHistory('Cancelled', 0);
            await _screenService.showToast('Task Cancelled');
            return 'Task cancelled.';
          }
        }
      }

      for (int step = 0; step < _aiService.maxSteps; step++) {
        currentStepNumber = step;
        inFlightStepDebug = null;

        // Check for cancellation
        if (_cancelled) {
          results.add('Task cancelled by user.');
          _report('Task cancelled.');
          await _notificationService.showTaskCompleteNotification(
            'Task Cancelled',
            'Task was stopped by the user.',
          );
          executionTrace.add({
            'info': 'Task cancelled by user at step ${step + 1}.',
            'timestamp': DateTime.now().toIso8601String(),
          });
          await logTerminalHistory('Cancelled', step);
          await _screenService.showToast('Task Cancelled');
          return 'Task cancelled.';
        }

        // Verify screen is still active & unlocked mid-execution
        final isInteractive = await _screenService.isScreenInteractive();
        final isLocked = await _screenService.isKeyguardLocked();
        if (!isInteractive || isLocked) {
          _report('Screen sleep/lock detected mid-execution. Restoring screen...');
          if (!await _wakeAndDismissKeyguardIfNeeded(postSwipeMs: 600)) {
            return 'Task cancelled.';
          }
        }

        // Adaptive delay: give Android apps time to transition screens, load data, or open keyboards
        final delay = _adaptiveStepDelayMs(lastAction);
        if (!await _cancellableDelay(Duration(milliseconds: delay))) {
          results.add('Task cancelled by user.');
          _report('Task cancelled.');
          executionTrace.add({
            'info': 'Task cancelled by user before step ${step + 1}.',
            'timestamp': DateTime.now().toIso8601String(),
          });
          await logTerminalHistory('Cancelled', step);
          await _screenService.showToast('Task Cancelled');
          return 'Task cancelled.';
        }

        // 1. Read the current screen text (cancellable)
        final screenContent = await _readScreenForTask(userGoal);
        if (screenContent == null || _cancelled) {
          return 'Task cancelled.';
        }
        if (skipNextScreenStall) {
          unchangedScreenCount = 0;
          skipNextScreenStall = false;
        } else if (step > 0 && screenContent == lastScreenContent) {
          unchangedScreenCount++;
        } else {
          unchangedScreenCount = 0;
        }
        lastScreenContent = screenContent;
        final safeScreenForTrace =
            _redactSensitiveText(screenContent, sensitiveValues);
        await _logExecutionDiagnostic(
          'SCREEN_DUMP_STEP_${step + 1}',
          safeScreenForTrace,
        );

        // Determine executed history & previous result string
        final historyBlock = executedActionHistory.isNotEmpty
            ? '\nEXECUTED ACTIONS SO FAR:\n${executedActionHistory.skip(executedActionHistory.length > 6 ? executedActionHistory.length - 6 : 0).join('\n')}\n'
            : '';
        final effectivePrevResult =
            pendingHitlPromptResult ??
            (step > 0 && results.isNotEmpty ? results.last : null);
        pendingHitlPromptResult = null;
        final prevResultStr = effectivePrevResult != null
            ? '\nPREVIOUS ACTION RESULT: $effectivePrevResult\n'
            : '';

        // Build failure hint if agent is stuck in a loop
        final failureHint = _buildLoopAndStuckWarning(
          consecutiveFailures: consecutiveFailures,
          unchangedScreenCount: unchangedScreenCount,
          actionFailureCounts: actionFailureCounts,
        );

        // Check recipe step and confirmation checkpoint
        if (activeRecipe != null && expandedRecipeSteps.isNotEmpty) {
          final confirmed = await _confirmRecipeStepIfNeeded(
            expandedRecipeSteps: expandedRecipeSteps,
            recipeStepIndex: recipeStepIndex,
            confirmedRecipeSteps: confirmedRecipeSteps,
          );
          if (_cancelled || !confirmed) {
            results.add('Task cancelled by user at confirmation checkpoint.');
            _report('Task cancelled by user.');
            executionTrace.add({
              'info': 'Task cancelled by user at confirmation checkpoint.',
              'timestamp': DateTime.now().toIso8601String(),
            });
            await logTerminalHistory('Cancelled', step);
            await _screenService.showToast('Task Cancelled');
            return 'Task cancelled at confirmation checkpoint.';
          }
        }
        final recipeDirective =
            activeRecipe != null && expandedRecipeSteps.isNotEmpty
                ? _buildRecipeDirective(
                    activeRecipe: activeRecipe,
                    expandedRecipeSteps: expandedRecipeSteps,
                    recipeStepIndex: recipeStepIndex,
                  )
                : '';

        // 2. Build dynamic Persona Memory + prompt (system prompt is sent separately via sendTaskMessage)
        final memoryLookupPersona = effectivePersona.isDraft &&
                effectivePersona.draftOfPersonaId != null
            ? effectivePersona.copyWith(id: effectivePersona.draftOfPersonaId)
            : effectivePersona;
        final memoryContext = await _raceWithCancel(
              _personaMemory.buildPromptContext(
                memoryLookupPersona,
                queryText: userGoal,
                screenContent: screenContent,
              ),
            ) ??
            '';
        if (_cancelled) return 'Task cancelled.';
        final memoryBlock = memoryContext.isNotEmpty ? '\n$memoryContext\n' : '';

        final prompt =
            '''TASK: $userGoal
$personaModifier$memoryBlock$recipeDirective$historyBlock
CURRENT SCREEN TEXT DUMP:
$screenContent$prevResultStr$failureHint
Step ${step + 1}/${_aiService.maxSteps}. Look at the text dump and coordinates. What is the next action?''';

        final scrubbedPrompt = _redactSensitiveText(prompt, sensitiveValues);
        inFlightStepDebug = _aiService.enableVerbosePromptTrace
            ? _buildStepDebugPayload(
                executionMode: isSandboxMode ? 'sandbox_task' : 'direct_task',
                persona: effectivePersona,
                matchedSkill: activeRecipe,
                recipeStepIndex: recipeStepIndex,
                hasPersonaModifier: personaModifier.isNotEmpty,
                hasMemoryBlock: memoryBlock.isNotEmpty,
                recipeDirective: recipeDirective,
                hasHistoryBlock: historyBlock.isNotEmpty,
                hasHitlTools: isHitlEnabled,
                screenContent: safeScreenForTrace,
                prompt: scrubbedPrompt,
                rawResponse: '',
                tokens: 0,
              )
            : null;
        await _logExecutionDiagnostic('AI_PROMPT_STEP_${step + 1}', scrubbedPrompt);

        // 3. Get AI response — races against cancel signal so Stop works immediately
        String response;
        int stepTokens = 0;
        int stepLlmDurationMs = 0;
        final llmStopwatch = Stopwatch()..start();
        activeLlmStopwatch = llmStopwatch;
        try {
          _cancelCompleter ??= Completer<void>();
          if (_cancelled) {
            llmStopwatch.stop();
            activeLlmStopwatch = null;
            results.add('Task cancelled by user.');
            _report('Task cancelled.');
            await _screenService.showToast('Task Cancelled');
            return 'Task cancelled.';
          }
          _report('Step ${step + 1}/${_aiService.maxSteps}: Asking AI...');
          final aiFuture = AiService.runWithCancellationCheck(
            () => _cancelled,
            () => _aiService.sendTaskMessage(
              _buildTaskSystemPrompt(),
              prompt,
              temperatureOverride: effectivePersona.temperatureOverride,
            ),
          );

          // Race: whichever finishes first wins
          final result = await Future.any([
            aiFuture.then((r) => r),
            _cancelCompleter!.future.then((_) => null),
          ]);

          llmStopwatch.stop();
          final elapsedMs = llmStopwatch.elapsedMilliseconds;
          stepLlmDurationMs += elapsedMs;
          totalLlmDurationMs += elapsedMs;
          activeLlmStopwatch = null;
          inFlightStepDebug?['llm_duration_ms'] = stepLlmDurationMs;

          if (result == null || _cancelled) {
            results.add('Task cancelled by user.');
            _report('Task cancelled.');
            await _notificationService.showTaskCompleteNotification(
              'Task Cancelled',
              'Task was stopped by the user.',
            );
            await _screenService.showToast('Task Cancelled');
            return 'Task cancelled.';
          }

          final aiResponse = result as AiResponse;
          response = aiResponse.content;
          stepTokens = aiResponse.totalTokens;
          totalTokens += stepTokens;

          await _logExecutionDiagnostic(
            'RAW_AI_RESPONSE_STEP_${step + 1}',
            '(${elapsedMs}ms)\n$response',
          );
        } catch (e) {
          llmStopwatch.stop();
          if (activeLlmStopwatch == llmStopwatch) {
            final elapsedMs = llmStopwatch.elapsedMilliseconds;
            stepLlmDurationMs += elapsedMs;
            totalLlmDurationMs += elapsedMs;
            inFlightStepDebug?['llm_duration_ms'] = stepLlmDurationMs;
            activeLlmStopwatch = null;
          }
          if (_cancelled) {
            results.add('Task cancelled by user.');
            _report('Task cancelled.');
            await _notificationService.showTaskCompleteNotification(
              'Task Cancelled',
              'Task was stopped by the user.',
            );
            await _screenService.showToast('Task Cancelled');
            return 'Task cancelled.';
          }
          results.add('AI error: $e');
          _report('Error: $e');
          await _notificationService.showTaskCompleteNotification(
            'Task Error',
            'AI encountered an error.',
          );
          await logTerminalHistory('Failed', step);
          await _screenService.showToast('AI Error: $e');
          await _cancellableDelay(const Duration(seconds: 3));
          return 'I could not complete the task because the AI service failed.';
        }

        // Check for cancellation after AI response
        if (_cancelled) {
          results.add('Task cancelled by user.');
          _report('Task cancelled.');
          await _notificationService.showTaskCompleteNotification(
            'Task Cancelled',
            'Task was stopped by the user.',
          );
          await _screenService.showToast('Task Cancelled');
          return 'Task cancelled.';
        }

        // 4. Parse the action (with one retry on failure)
        Map<String, dynamic>? actionJson;
        String? parsedJsonStr;
        try {
          String jsonStr = _extractJson(response);

          actionJson = jsonDecode(jsonStr) as Map<String, dynamic>;
          parsedJsonStr = jsonStr;
        } catch (firstError) {
          // First attempt failed — retry once
          developer.log(
            '=== JSON PARSE FAILED, RETRYING ===\nError: $firstError\nRaw: $response',
            name: 'PrivateAgent',
          );
          _report('Retrying step ${step + 1}...\n(Failed to parse: $firstError)');
          // Wait 2 seconds before retrying to prevent rate-limit spam
          if (!await _cancellableDelay(const Duration(seconds: 2))) {
            return 'Task cancelled.';
          }
          final retryStopwatch = Stopwatch()..start();
          activeLlmStopwatch = retryStopwatch;
          try {
            final retryResponse = await _raceWithCancel(
              AiService.runWithCancellationCheck(
                () => _cancelled,
                () => _aiService.sendTaskMessage(
                  _buildTaskSystemPrompt(),
                  prompt,
                  temperatureOverride: effectivePersona.temperatureOverride,
                ),
              ),
            );
            retryStopwatch.stop();
            final retryMs = retryStopwatch.elapsedMilliseconds;
            stepLlmDurationMs += retryMs;
            totalLlmDurationMs += retryMs;
            activeLlmStopwatch = null;
            inFlightStepDebug?['llm_duration_ms'] = stepLlmDurationMs;
            if (retryResponse == null || _cancelled) {
              return 'Task cancelled.';
            }
            stepTokens += retryResponse.totalTokens;
            totalTokens += retryResponse.totalTokens;
            response = retryResponse.content;
            developer.log(
              '=== RETRY AI RESPONSE (${retryMs}ms) ===\n$response',
              name: 'PrivateAgent',
            );

            String jsonStr = _extractJson(response);
            actionJson = jsonDecode(jsonStr) as Map<String, dynamic>;
            parsedJsonStr = jsonStr;
          } catch (e) {
            retryStopwatch.stop();
            if (activeLlmStopwatch == retryStopwatch) {
              final retryMs = retryStopwatch.elapsedMilliseconds;
              stepLlmDurationMs += retryMs;
              totalLlmDurationMs += retryMs;
              inFlightStepDebug?['llm_duration_ms'] = stepLlmDurationMs;
              activeLlmStopwatch = null;
            }
            if (_cancelled) return 'Task cancelled.';
            results.add('Step ${step + 1}: Error after retry: $e');

            String debugInfo = 'Error: $e';
            _report('AI Error: $debugInfo\n\nRaw output:\n${response}');

            await _notificationService.showTaskCompleteNotification(
              'Task Error',
              'AI formatting error.',
            );
            await logTerminalHistory('Failed', step);
            await _screenService.showToast('Agent Error: $e');
            await _cancellableDelay(const Duration(seconds: 3));
            return 'I could not understand the AI response. Please try again.';
          }
        }

        final rawAction = actionJson['action'] as String? ?? 'done';
        final params = actionJson['params'] as Map<String, dynamic>? ?? {};
        final reasoning = actionJson['reasoning'] as String? ?? '';
        final finalResponse =
            (actionJson['final_response']?.toString() ??
                    params['final_response']?.toString() ??
                    params['summary']?.toString() ??
                    '')
                .trim();
        final resolvedCompletionText = finalResponse.isNotEmpty
            ? finalResponse
            : (reasoning.trim().isEmpty ? 'Done.' : reasoning.trim());
        final isComplete = actionJson['is_complete'] == true;
        final isDuplicatePostRecipeSend = activeRecipe != null &&
            expandedRecipeSteps.isNotEmpty &&
            recipeStepIndex >= expandedRecipeSteps.length &&
            _isDuplicatePostRecipeTerminalClick(
              activeRecipe: activeRecipe,
              expandedSteps: expandedRecipeSteps,
              executedSteps: executedSteps,
              action: rawAction,
              params: params,
            );
        final action = isDuplicatePostRecipeSend ? 'done' : rawAction;

        developer.log(
          '=== PARSED ACTION ===\nAction: $action\nParams: $params\nReasoning: $reasoning\nIs Complete: $isComplete',
          name: 'PrivateAgent',
        );

        _report(
          isDuplicatePostRecipeSend
              ? 'Skill "${activeRecipe.name}" already completed — skipping duplicate terminal tap.'
              : 'Step ${step + 1}: $reasoning',
        );

        final exactKey = '$action:${jsonEncode(params)}';
        sameActionCount = action == lastAction ? sameActionCount + 1 : 1;
        sameExactActionCount =
            exactKey == lastExactActionKey ? sameExactActionCount + 1 : 1;
        lastExactActionKey = exactKey;

        final repeatLimit = action == 'press_enter'
            ? 2
            : (action == 'scroll' || action == 'swipe' ? 3 : 1000);
        if (sameActionCount > repeatLimit || sameExactActionCount > 3) {
          final blockedResult =
              'Blocked repeated $action action. Use a different action on the visible screen.';
          results.add(blockedResult);
          _report(blockedResult);
          executionTrace.add({
            'info': blockedResult,
            'timestamp': DateTime.now().toIso8601String(),
          });
          consecutiveFailures = 3;
          lastFailedAction = action;
          lastAction = action;
          inFlightStepDebug = null;
          continue;
        }
        lastAction = action; // Track for adaptive delay

        final scrubbedRawResponse = _redactSensitiveText(response, sensitiveValues);
        final scrubbedPromptForDebug = _redactSensitiveText(
          prompt,
          sensitiveValues,
        );
        final stepDebugPayload = _aiService.enableVerbosePromptTrace
            ? _buildStepDebugPayload(
                executionMode: isSandboxMode ? 'sandbox_task' : 'direct_task',
                persona: effectivePersona,
                matchedSkill: activeRecipe,
                recipeStepIndex: recipeStepIndex,
                hasPersonaModifier: personaModifier.isNotEmpty,
                hasMemoryBlock: memoryBlock.isNotEmpty,
                recipeDirective: recipeDirective,
                hasHistoryBlock: historyBlock.isNotEmpty,
                hasHitlTools: isHitlEnabled,
                screenContent: safeScreenForTrace,
                prompt: scrubbedPromptForDebug,
                rawResponse: scrubbedRawResponse,
                tokens: stepTokens,
                llmDurationMs: stepLlmDurationMs,
              )
            : null;
        inFlightStepDebug = stepDebugPayload;

        // 4.5 Handle native HITL tools before screen-action execution / is_complete
        if (action == SkillActionTypes.notifyUser) {
          final notifyOutcome = await _handleNotifyUserAction(
            params: params,
            reasoning: reasoning,
            taskTitle: userGoal,
          );
          if (_cancelled) {
            return 'Task cancelled.';
          }
          final safeParams = _redactParams(params, sensitiveValues);
          final safeResult = _redactSensitiveText(
            notifyOutcome.resultText,
            sensitiveValues,
          );
          final safeReasoning = _redactSensitiveText(reasoning, sensitiveValues);
          results.add('Step ${step + 1}: $safeResult ($safeReasoning)');
          executedActionHistory.add(
            'Step ${step + 1}: ${_formatActionDescription(action, safeParams)} -> $safeResult',
          );
          executionTrace.add({
            'step': step + 1,
            'action': action,
            'params': safeParams,
            'reasoning': safeReasoning,
            'result': safeResult,
            'status': notifyOutcome.success ? 'success' : 'failed',
            if (stepDebugPayload != null) 'debug': stepDebugPayload,
            'timestamp': DateTime.now().toIso8601String(),
          });
          inFlightStepDebug = null;
          _recordObservation(
            memoryObservations,
            stepNumber: step + 1,
            action: action,
            params: safeParams,
            reasoning: safeReasoning,
            result: safeResult,
            success: notifyOutcome.success,
            screenContent: screenContent,
          );
          if (notifyOutcome.success &&
              activeRecipe != null &&
              recipeStepIndex < expandedRecipeSteps.length &&
              _shouldAdvanceRecipeStep(
                currentStep: expandedRecipeSteps[recipeStepIndex].step,
                executedAction: action,
              )) {
            recipeStepIndex++;
          }
          if (isComplete) {
            final safeFinal = _redactSensitiveText(
              finalResponse.isNotEmpty
                  ? finalResponse
                  : notifyOutcome.message,
              sensitiveValues,
            );
            await _notificationService.showTaskCompleteNotification(
              'Task Completed',
              safeFinal,
            );
            await logTerminalHistory('Success', step + 1);
            if (!isSandboxMode) {
              if (!usedAskHuman && !_usedDynamicTools) {
                await _skillMemory.saveSkill(userGoal, executedSteps);
              }
              unawaited(_personaMemory.recordExecution(
                persona: effectivePersona,
                aiService: _aiService,
                source: 'task',
                goalOrQuery: userGoal,
                outcome: 'success',
                finalReply: safeFinal,
                observations: memoryObservations,
              ));
            }
            await _screenService.showToast('Task Complete!');
            await _cancellableDelay(const Duration(seconds: 4));
            return safeFinal;
          }
          continue;
        }

        if (action == SkillActionTypes.askHuman) {
          usedAskHuman = true;
          final askOutcome = await _handleAskHumanAction(
            params: params,
            reasoning: reasoning,
            taskTitle: userGoal,
            runStopwatch: runStopwatch,
          );
          if (askOutcome.rawSecret != null && askOutcome.rawSecret!.isNotEmpty) {
            sensitiveValues.add(askOutcome.rawSecret!);
          }
          final safeParams = _redactParams(params, sensitiveValues);
          final safeResult = askOutcome.safeResultText;
          final safeReasoning = _redactSensitiveText(reasoning, sensitiveValues);
          results.add('Step ${step + 1}: $safeResult ($safeReasoning)');
          executedActionHistory.add(
            'Step ${step + 1}: ${_formatActionDescription(action, safeParams)} -> $safeResult',
          );
          executionTrace.add({
            'step': step + 1,
            'action': action,
            'params': safeParams,
            'reasoning': safeReasoning,
            'result': safeResult,
            'status': askOutcome.cancelled
                ? 'cancelled'
                : (askOutcome.timedOut
                      ? 'timeout'
                      : (askOutcome.success ? 'success' : 'failed')),
            if (askOutcome.response.channel != null)
              'hitl_channel': askOutcome.response.channel,
            if (askOutcome.response.waitDurationMs != null)
              'hitl_wait_ms': askOutcome.response.waitDurationMs,
            if (stepDebugPayload != null) 'debug': stepDebugPayload,
            'timestamp': DateTime.now().toIso8601String(),
          });
          inFlightStepDebug = null;
          _recordObservation(
            memoryObservations,
            stepNumber: step + 1,
            action: action,
            params: safeParams,
            reasoning: safeReasoning,
            result: safeResult,
            success: askOutcome.success,
            screenContent: screenContent,
          );
          if (askOutcome.cancelled || _cancelled) {
            await logTerminalHistory('Cancelled', step + 1);
            if (!isSandboxMode && memoryObservations.isNotEmpty) {
              unawaited(_personaMemory.recordExecution(
                persona: effectivePersona,
                aiService: _aiService,
                source: 'task',
                goalOrQuery: userGoal,
                outcome: 'cancelled',
                finalReply: 'Task cancelled during human input wait.',
                observations: memoryObservations,
              ));
            }
            await _screenService.showToast('Task Cancelled');
            return 'Task cancelled.';
          }
          skipNextScreenStall = true;
          pendingHitlPromptResult = askOutcome.modelResultText;
          if (askOutcome.success &&
              activeRecipe != null &&
              recipeStepIndex < expandedRecipeSteps.length &&
              _shouldAdvanceRecipeStep(
                currentStep: expandedRecipeSteps[recipeStepIndex].step,
                executedAction: action,
              )) {
            recipeStepIndex++;
          }
          continue;
        }

        // 4.6 Execute unified native device, filesystem, camera & OS tools
        if (AgentToolRegistry.supportsTool(action)) {
          final toolResult = await _executeNativeToolInLoop(
            action,
            params,
            taskTitle: userGoal,
            runStopwatch: runStopwatch,
          );
          if (_cancelled) {
            return 'Task cancelled.';
          }
          final safeParams = _redactParams(params, sensitiveValues);
          final safeResult =
              _redactSensitiveText(toolResult.message, sensitiveValues);
          final safeReasoning =
              _redactSensitiveText(reasoning, sensitiveValues);
          if (toolResult.success) {
            consecutiveFailures = 0;
            lastFailedAction = '';
            actionFailureCounts[action] = 0;
            executedSteps.add(ActionStep(action: action, params: safeParams));
            executedActionHistory.add(
              'Step ${step + 1}: ${_formatActionDescription(action, safeParams)} -> $safeResult',
            );
            if (activeRecipe != null &&
                recipeStepIndex < expandedRecipeSteps.length &&
                _shouldAdvanceRecipeStep(
                  currentStep: expandedRecipeSteps[recipeStepIndex].step,
                  executedAction: action,
                )) {
              recipeStepIndex++;
            }
          } else {
            consecutiveFailures++;
            lastFailedAction = action;
            actionFailureCounts[action] =
                (actionFailureCounts[action] ?? 0) + 1;
          }

          results.add('Step ${step + 1}: $safeResult ($safeReasoning)');
          executionTrace.add({
            'step': step + 1,
            'action': action,
            'params': safeParams,
            'reasoning': safeReasoning,
            'result': safeResult,
            'status': toolResult.success ? 'success' : 'failed',
            if (stepDebugPayload != null) 'debug': stepDebugPayload,
            'timestamp': DateTime.now().toIso8601String(),
          });
          inFlightStepDebug = null;
          _recordObservation(
            memoryObservations,
            stepNumber: step + 1,
            action: action,
            params: safeParams,
            reasoning: safeReasoning,
            result: safeResult,
            success: toolResult.success,
            screenContent: safeScreenForTrace,
          );
          skipNextScreenStall = true;

          if (isComplete && toolResult.success) {
            final rawDone = finalResponse.isNotEmpty
                ? finalResponse
                : toolResult.message;
            final safeFinal = _redactSensitiveText(rawDone, sensitiveValues);
            await _notificationService.showTaskCompleteNotification(
              'Task Completed',
              safeFinal,
            );
            await logTerminalHistory('Success', step + 1);
            if (!isSandboxMode) {
              unawaited(_personaMemory.recordExecution(
                persona: effectivePersona,
                aiService: _aiService,
                source: 'task',
                goalOrQuery: userGoal,
                outcome: 'success',
                finalReply: safeFinal,
                observations: memoryObservations,
              ));
            }
            await _screenService.showToast('Task Complete!');
            return safeFinal;
          }
          continue;
        }

        // 5. Execute UI / screen action
        if (!_hasAccessibility && _isUiScreenAction(action)) {
          results.add(
            'Step ${step + 1}: Accessibility service is disabled; UI action "$action" is unavailable. Use native tools instead.',
          );
          consecutiveFailures++;
          inFlightStepDebug = null;
          continue;
        }
        if (_hasAccessibility && _isUiScreenAction(action) && action != 'open_app') {
          final curPkg = await _screenService.getCurrentPackage();
          if (curPkg == 'com.orailnoor.privateagent' ||
              curPkg == 'com.orailnoor.privateagent.beta') {
            await _screenService.pressHome();
            await _cancellableDelay(const Duration(milliseconds: 1000));
          }
        }

        bool success = false;
        String actionResult = '';

        switch (action) {
          case 'click_text':
            final text = params['text'] as String? ?? '';
            success = await _screenService.clickByText(text);
            actionResult = success
                ? 'Clicked "$text"'
                : 'Could not find "$text" to click';
            break;

          case 'click_at':
            final x = (params['x'] as num?)?.toDouble() ?? 0;
            final y = (params['y'] as num?)?.toDouble() ?? 0;
            success = await _screenService.clickAt(x, y);
            actionResult = success ? 'Clicked at ($x, $y)' : 'Click failed';
            break;

          case 'type_text':
            final text = params['text'] as String? ?? '';
            final hint = params['field_hint'] as String?;
            success = await _screenService.typeText(text, fieldHint: hint);
            actionResult = success ? 'Typed "$text"' : 'Could not type text';
            break;

          case 'press_enter':
            success = await _submitKeyboardAction();
            actionResult = success
                ? 'Submitted the focused search/form field'
                : 'Could not submit the focused field';
            break;

          case 'swipe':
            final startX = (params['startX'] as num?)?.toDouble() ?? 540;
            final startY = (params['startY'] as num?)?.toDouble() ?? 2000;
            final endX = (params['endX'] as num?)?.toDouble() ?? 540;
            final endY = (params['endY'] as num?)?.toDouble() ?? 500;

            success = await _performSwipe(startX, startY, endX, endY);
            actionResult = 'Swiped from ($startX,$startY) to ($endX,$endY)';
            break;

          case 'scroll':
            final direction = params['direction'] as String? ?? 'down';
            success = await _performScroll(direction);
            actionResult = success
                ? 'Scrolled $direction'
                : 'Could not scroll $direction';
            break;

          case 'press_back':
            success = await _screenService.pressBack();
            actionResult = 'Pressed back';
            break;

          case 'press_home':
            success = await _screenService.pressHome();
            actionResult = 'Pressed home';
            break;

          case 'open_app':
            final appName = params['app_name'] as String? ?? '';
            actionResult = await _appLauncher.openApp(appName);
            success = actionResult.startsWith('Opened');
            break;

          case 'lock_screen':
            _report('Locking screen as requested...');
            await _screenService.setTaskKeepAwake(false, owner: 'task_executor');
            await _screenService.setKeepScreenOn(false);
            await _screenService.stopExecutionMode(returnToListener: true);
            await Future.delayed(const Duration(milliseconds: 150));
            success = await _screenService.lockScreen();
            actionResult = success ? 'Screen locked' : 'Failed to lock screen';
            if (success) {
              executionTrace.add({
                'step': step + 1,
                'action': action,
                'params': params,
                'reasoning': reasoning,
                'result': actionResult,
                'status': 'success',
                if (stepDebugPayload != null) 'debug': stepDebugPayload,
                'timestamp': DateTime.now().toIso8601String(),
              });
              inFlightStepDebug = null;
              results.add('Step ${step + 1}: $actionResult ($reasoning)');
              await logTerminalHistory('Success', step + 1);
              _recordObservation(
                memoryObservations,
                stepNumber: step + 1,
                action: action,
                params: params,
                reasoning: reasoning,
                result: actionResult,
                success: true,
                screenContent: screenContent,
              );
              if (!isSandboxMode) {
                unawaited(_personaMemory.recordExecution(
                  persona: effectivePersona,
                  aiService: _aiService,
                  source: 'task',
                  goalOrQuery: userGoal,
                  outcome: 'success',
                  finalReply: reasoning.trim().isEmpty
                      ? 'Screen locked.'
                      : reasoning.trim(),
                  observations: memoryObservations,
                ));
              }
              return reasoning.trim().isEmpty
                  ? 'Screen locked.'
                  : reasoning.trim();
            }
            break;

          case 'wait':
            await _cancellableDelay(const Duration(seconds: 1));
            actionResult = 'Waited';
            success = true;
            break;

          case 'done':
            final rawDoneSummary =
                isDuplicatePostRecipeSend && activeRecipe != null
                    ? 'Completed "${activeRecipe.name}".'
                    : resolvedCompletionText;
            final doneSummary = _redactSensitiveText(
              rawDoneSummary,
              sensitiveValues,
            );
            final safeDoneParams = _redactParams(params, sensitiveValues);
            final safeDoneReasoning =
                _redactSensitiveText(reasoning, sensitiveValues);
            results.add('Task complete: $doneSummary');
            _report('Task complete: $doneSummary');
            await _notificationService.showTaskCompleteNotification(
              'Task Completed',
              doneSummary,
            );
            executionTrace.add({
              'step': step + 1,
              'action': 'done',
              'params': safeDoneParams,
              'reasoning': safeDoneReasoning,
              'result': doneSummary,
              'status': 'success',
              if (stepDebugPayload != null) 'debug': stepDebugPayload,
              'timestamp': DateTime.now().toIso8601String(),
            });
            inFlightStepDebug = null;
            await logTerminalHistory('Success', step + 1);
            _recordObservation(
              memoryObservations,
              stepNumber: step + 1,
              action: action,
              params: safeDoneParams,
              reasoning: safeDoneReasoning,
              result: doneSummary,
              success: true,
              screenContent: safeScreenForTrace,
            );
            if (!isSandboxMode) {
              unawaited(_personaMemory.recordExecution(
                persona: effectivePersona,
                aiService: _aiService,
                source: 'task',
                goalOrQuery: userGoal,
                outcome: 'success',
                finalReply: doneSummary,
                observations: memoryObservations,
              ));
            }
            await _screenService.showToast('Task completed');
            return doneSummary;

          default:
            actionResult = 'Unknown action: $action';
        }

        final safeActionParams = _redactParams(params, sensitiveValues);
        final safeActionResult =
            _redactSensitiveText(actionResult, sensitiveValues);
        final safeActionReasoning =
            _redactSensitiveText(reasoning, sensitiveValues);

        developer.log(
          '=== NATIVE EXECUTION RESULT ===\n$safeActionResult',
          name: 'PrivateAgent',
        );

        // Track consecutive failures to detect stuck loops
        if (!success) {
          actionFailureCounts[action] = (actionFailureCounts[action] ?? 0) + 1;
          if (action == lastFailedAction) {
            consecutiveFailures++;
          } else {
            consecutiveFailures = 1;
            lastFailedAction = action;
          }

          // If stuck for 5+ consecutive failures, give up on this task
          if (consecutiveFailures >= 5) {
            results.add(
              'Agent is stuck. Stopping task after $consecutiveFailures consecutive failures.',
            );
            _report('Agent stuck — stopping task.');
            await _notificationService.showTaskCompleteNotification(
              'Task Stuck',
              'Agent could not complete the task after repeated failures.',
            );
            executionTrace.add({
              'step': step + 1,
              'action': action,
              'params': safeActionParams,
              'reasoning': safeActionReasoning,
              'result': safeActionResult,
              'status': 'failed',
              if (stepDebugPayload != null) 'debug': stepDebugPayload,
              'timestamp': DateTime.now().toIso8601String(),
            });
            inFlightStepDebug = null;
            await logTerminalHistory('Failed', step + 1);
            if (!isSandboxMode && memoryObservations.isNotEmpty) {
              unawaited(_personaMemory.recordExecution(
                persona: effectivePersona,
                aiService: _aiService,
                source: 'task',
                goalOrQuery: userGoal,
                outcome: 'failed',
                finalReply: 'Stopped after $consecutiveFailures consecutive failures.',
                observations: memoryObservations,
              ));
            }
            await _screenService.showToast('Agent stuck. Task stopped.');
            await _cancellableDelay(const Duration(seconds: 4));
            return 'I could not complete the task. Please try again.';
          }

          final recovery = await _recoveryEngine.diagnose(action, screenContent);
          _report('Recovering: ${recovery.description}');
          executionTrace.add({
            'step': step + 1,
            'action': action,
            'params': safeActionParams,
            'reasoning': safeActionReasoning,
            'result': '$safeActionResult (Recovery: ${recovery.description})',
            'status': 'failed',
            if (stepDebugPayload != null) 'debug': stepDebugPayload,
            'timestamp': DateTime.now().toIso8601String(),
          });
          inFlightStepDebug = null;

          if (recovery.action == 'wait') {
            await _cancellableDelay(const Duration(seconds: 2));
          } else if (recovery.action == 'press_back') {
            await _screenService.pressBack();
          } else if (recovery.action == 'scroll') {
            final dir = recovery.params['direction'] ?? 'down';
            if (dir == 'down') {
              await _shizukuService.runCommand(
                'input swipe 540 1800 540 600 600',
              );
            } else {
              await _shizukuService.runCommand(
                'input swipe 540 600 540 1800 600',
              );
            }
          } else if (recovery.action == 'press_home') {
            await _screenService.pressHome();
          }

          results.add(
            'Step ${step + 1} ($safeActionResult) failed; recovery (${recovery.action}): ${recovery.description}',
          );
          continue;
        } else {
          consecutiveFailures = 0;
          lastFailedAction = '';
          actionFailureCounts[action] = 0;
          executedSteps.add(ActionStep(action: action, params: safeActionParams));
          executedActionHistory.add(
            'Step ${step + 1}: ${_formatActionDescription(action, safeActionParams)} -> $safeActionResult',
          );

          if (activeRecipe != null &&
              recipeStepIndex < expandedRecipeSteps.length &&
              _shouldAdvanceRecipeStep(
                currentStep: expandedRecipeSteps[recipeStepIndex].step,
                executedAction: action,
              )) {
            recipeStepIndex++;
            if (recipeStepIndex >= expandedRecipeSteps.length) {
              _report('Skill recipe finished all planned steps.');
            }
          }
        }

        results.add('Step ${step + 1}: $safeActionResult ($safeActionReasoning)');
        executionTrace.add({
          'step': step + 1,
          'action': action,
          'params': safeActionParams,
          'reasoning': safeActionReasoning,
          'result': safeActionResult,
          'status': success ? 'success' : 'failed',
          if (stepDebugPayload != null) 'debug': stepDebugPayload,
          'timestamp': DateTime.now().toIso8601String(),
        });
        inFlightStepDebug = null;
        _recordObservation(
          memoryObservations,
          stepNumber: step + 1,
          action: action,
          params: safeActionParams,
          reasoning: safeActionReasoning,
          result: safeActionResult,
          success: success,
          screenContent: safeScreenForTrace,
        );

        // Provide progress feedback
        if (!isComplete && (step + 1) % 3 == 0) {
          await _screenService.showToast('Working... (Step ${step + 1})');
        }

        if (isComplete) {
          results.add('Task complete.');
          _report('Task complete.');
          await _notificationService.showTaskCompleteNotification(
            'Task Completed',
            'Agent finished its goal.',
          );
          await logTerminalHistory('Success', step + 1);

          // Save to skill memory (skip during isolated sandbox evaluation runs or HITL sessions)
          final safeFinalReply = _redactSensitiveText(
            resolvedCompletionText,
            sensitiveValues,
          );
          if (!isSandboxMode) {
            if (!usedAskHuman && !_usedDynamicTools) {
              await _skillMemory.saveSkill(userGoal, executedSteps);
            }
            unawaited(_personaMemory.recordExecution(
              persona: effectivePersona,
              aiService: _aiService,
              source: 'task',
              goalOrQuery: userGoal,
              outcome: 'success',
              finalReply: safeFinalReply,
              observations: memoryObservations,
            ));
          }

          await _screenService.showToast('Task Complete!');
          // Wait 4 seconds so the user can see the result before jumping back
          await _cancellableDelay(const Duration(seconds: 4));
          return safeFinalReply;
        }
      }

      results.add(
        'Reached maximum steps (${_aiService.maxSteps}). Task may be incomplete.',
      );
      executionTrace.add({
        'info': 'Reached maximum steps (${_aiService.maxSteps}). Task may be incomplete.',
        'timestamp': DateTime.now().toIso8601String(),
      });
      _report('Reached maximum steps.');
      await _notificationService.showTaskCompleteNotification(
        'Task Stopped',
        'Reached maximum steps (${_aiService.maxSteps}).',
      );
      await logTerminalHistory('Failed', _aiService.maxSteps);
      if (!isSandboxMode && memoryObservations.isNotEmpty) {
        unawaited(_personaMemory.recordExecution(
          persona: effectivePersona,
          aiService: _aiService,
          source: 'task',
          goalOrQuery: userGoal,
          outcome: 'failed',
          finalReply: 'Reached maximum steps (${_aiService.maxSteps}).',
          observations: memoryObservations,
        ));
      }
      await _screenService.showToast('Reached maximum steps.');
      await _cancellableDelay(const Duration(seconds: 4));

      return 'I could not complete the task within the allowed steps.';
    } finally {
      if (!historyLogged) {
        executionTrace.add({
          'info': _cancelled
              ? 'Task stopped by user${currentStepNumber > 0 ? ' during step ${currentStepNumber + 1}' : ''}.'
              : 'Task ended before reaching completion.',
          if (inFlightStepDebug != null) 'debug': inFlightStepDebug,
          'timestamp': DateTime.now().toIso8601String(),
        });
        await logTerminalHistory(
          _cancelled ? 'Cancelled' : 'Failed',
          currentStepNumber,
        );
        if (!isSandboxMode && _cancelled && memoryObservations.isNotEmpty) {
          unawaited(_personaMemory.recordExecution(
            persona: effectivePersona,
            aiService: _aiService,
            source: 'task',
            goalOrQuery: userGoal,
            outcome: 'cancelled',
            finalReply: 'Task stopped by user.',
            observations: memoryObservations,
          ));
        }
      }
    }
  }

  void _report(String message) {
    onProgress?.call(message);
  }

  String _buildRecipeDirective({
    required CustomSkill activeRecipe,
    required List<ResolvedRecipeStep> expandedRecipeSteps,
    required int recipeStepIndex,
  }) {
    if (expandedRecipeSteps.isEmpty) return '';

    final checklist = StringBuffer();
    for (int i = 0; i < expandedRecipeSteps.length; i++) {
      final s = expandedRecipeSteps[i];
      final marker = i < recipeStepIndex
          ? '[DONE]'
          : (i == recipeStepIndex ? '[CURRENT]' : '[PENDING]');
      checklist.writeln('  $marker ${i + 1}. ${s.applyParameters(s.step.instruction)}');
    }

    if (recipeStepIndex >= expandedRecipeSteps.length) {
      return '''
ACTIVE SKILL RECIPE "${activeRecipe.name}" COMPLETE:
All ${expandedRecipeSteps.length} planned steps have already been executed:
$checklist
COMPLETION RULES:
- Inspect EXECUTED ACTIONS SO FAR and CURRENT SCREEN TEXT DUMP.
- If the requested action (such as sending a message or toggling a setting) has already succeeded on screen, DO NOT click Send, Submit, Voice, or Mic buttons again.
- Immediately return {"action": "done", "is_complete": true, "reasoning": "All recipe steps completed."} (and include "final_response" if extracting screen information).
''';
    }

    final resolvedStep = expandedRecipeSteps[recipeStepIndex];
    final currentRecipeStep = resolvedStep.step;
    final instruction = resolvedStep.applyParameters(currentRecipeStep.instruction);
    final subSkillNote = resolvedStep.isFromSubSkill
        ? ' (from referenced skill "${resolvedStep.sourceSkillName}")'
        : '';
    final isLastStep = recipeStepIndex == expandedRecipeSteps.length - 1;
    final hintLine = currentRecipeStep.expectedElementHint != null
        ? 'HINT ELEMENT: "${resolvedStep.applyParameters(currentRecipeStep.expectedElementHint!)}"\n'
        : '';
    final actionLine = currentRecipeStep.actionTypeHint != null
        ? 'SUGGESTED ACTION TYPE: ${currentRecipeStep.actionTypeHint}\n'
        : '';

    return '''
ACTIVE SKILL RECIPE: "${activeRecipe.name}"$subSkillNote
RECIPE CHECKLIST:
$checklist${isLastStep ? 'FINAL ' : ''}RECIPE TARGET STEP (${recipeStepIndex + 1}/${expandedRecipeSteps.length}): $instruction
$hintLine${actionLine}Focus on accomplishing Step ${recipeStepIndex + 1}. If the screen shows the overall task was already completed by an earlier step (e.g. message already sent), return action="done" with is_complete=true instead of repeating clicks.${isLastStep ? ' This is the FINAL step: once accomplished, set is_complete=true or finish immediately without clicking Send/Voice/Mic again.' : ''}
''';
  }

  /// Prevents repeating an outgoing Send/Voice/Mic click after all planned steps
  /// of a non-voice skill recipe have already completed.
  bool _isDuplicatePostRecipeTerminalClick({
    required CustomSkill activeRecipe,
    required List<ResolvedRecipeStep> expandedSteps,
    required List<ActionStep> executedSteps,
    required String action,
    required Map<String, dynamic> params,
  }) {
    if (executedSteps.isEmpty) return false;
    if (action != 'click_text' && action != 'click_at') return false;

    final recipeCorpus = [
      activeRecipe.name,
      activeRecipe.description,
      ...expandedSteps.map((s) => s.step.instruction),
    ].join(' ').toLowerCase();
    final allowsVoiceAction = recipeCorpus.contains('voice') ||
        recipeCorpus.contains('audio') ||
        recipeCorpus.contains('record');
    if (allowsVoiceAction) return false;

    final lastStep = expandedSteps.last.step;
    final lastStepCorpus =
        '${lastStep.instruction} ${lastStep.expectedElementHint ?? ''}'
            .toLowerCase();
    final isTerminalSendRecipe = lastStepCorpus.contains('send') ||
        lastStepCorpus.contains('submit') ||
        lastStepCorpus.contains('post') ||
        lastStepCorpus.contains('pay') ||
        lastStepCorpus.contains('confirm');
    if (!isTerminalSendRecipe) return false;

    if (action == 'click_text') {
      final target = (params['text'] as String? ?? '').trim().toLowerCase();
      if (target.contains('voice') ||
          target.contains('mic') ||
          target.contains('audio') ||
          target == 'send') {
        return true;
      }
      return false;
    }

    // For click_at, block tapping near the previously executed terminal click coordinates
    final x = (params['x'] as num?)?.toDouble();
    final y = (params['y'] as num?)?.toDouble();
    if (x == null || y == null) return false;

    final prevClickAt = executedSteps.lastWhere(
      (s) => s.action == 'click_at',
      orElse: () => ActionStep(action: '', params: const {}),
    );
    if (prevClickAt.action == 'click_at') {
      final px = (prevClickAt.params['x'] as num?)?.toDouble();
      final py = (prevClickAt.params['y'] as num?)?.toDouble();
      if (px != null && py != null) {
        final dx = (x - px).abs();
        final dy = (y - py).abs();
        if (dx <= 60 && dy <= 60) {
          return true;
        }
      }
    }
    // Also block post-recipe bottom-right corner click if prior step already clicked "Send" text
    return executedSteps.any(
      (s) =>
          s.action == 'click_text' &&
          (s.params['text']?.toString().toLowerCase().contains('send') ??
              false),
    );
  }

  String _compactScreenExcerpt(String screenContent) {
    final lines = screenContent
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .take(10)
        .join(' | ');
    if (lines.length <= 320) return lines;
    return '${lines.substring(0, 319)}…';
  }

  void _recordObservation(
    List<Map<String, dynamic>> buffer, {
    required int stepNumber,
    required String action,
    required Map<String, dynamic> params,
    required String reasoning,
    required String result,
    required bool success,
    required String screenContent,
  }) {
    if (buffer.length >= 20) {
      buffer.removeAt(0);
    }
    buffer.add({
      'step': stepNumber,
      'action': action,
      'params': params,
      'reasoning': reasoning,
      'result': result,
      'success': success,
      'screen_excerpt': _compactScreenExcerpt(screenContent),
    });
  }

  Future<bool> _submitKeyboardAction() async {
    if (await _screenService.pressEnter()) return true;

    final shizukuAvailable = await _shizukuService.checkAvailability();
    if (!shizukuAvailable) return false;

    final result = await _shizukuService.runCommand('input keyevent 66');
    final normalized = result.toLowerCase();
    return !normalized.contains('not running') &&
        !normalized.contains('permission denied') &&
        !normalized.startsWith('error');
  }

  Future<bool> _performScroll(String direction) async {
    if (await _screenService.scroll(direction)) return true;

    final isDown = direction.toLowerCase() == 'down';
    return _performSwipe(540, isDown ? 1800 : 600, 540, isDown ? 600 : 1800);
  }

  Future<bool> _performSwipe(
    double startX,
    double startY,
    double endX,
    double endY,
  ) async {
    if (await _screenService.swipe(startX, startY, endX, endY)) return true;

    final shizukuAvailable = await _shizukuService.checkAvailability();
    if (!shizukuAvailable) return false;

    final result = await _shizukuService.runCommand(
      'input swipe ${startX.toInt()} ${startY.toInt()} '
      '${endX.toInt()} ${endY.toInt()} 600',
    );
    final normalized = result.toLowerCase();
    return !normalized.contains('not running') &&
        !normalized.contains('permission denied') &&
        !normalized.startsWith('error');
  }

  /// Replays a saved skill without using the LLM
  Future<bool> _replaySkill(SavedSkill skill, List<String> results, [List<dynamic>? trace]) async {
    for (int i = 0; i < skill.steps.length; i++) {
      if (_cancelled) return false;

      final step = skill.steps[i];
      _report('Replaying step ${i + 1}/${skill.steps.length}: ${step.action}');

      // Delay before executing each step
      int delay = 1200;
      if (step.action == 'open_app')
        delay = 3000;
      else if (step.action == 'type_text')
        delay = 2000;
      else if (step.action == 'click_text' || step.action == 'click_at')
        delay = 1500;
      else if (step.action == 'scroll')
        delay = 1000;

      if (!await _cancellableDelay(Duration(milliseconds: delay))) {
        return false;
      }

      bool success = false;
      String actionResult = '';

      switch (step.action) {
        case 'click_text':
          final text = step.params['text'] as String? ?? '';
          success = await _screenService.clickByText(text);
          actionResult = success
              ? 'Clicked "$text"'
              : 'Could not find "$text" to click';
          break;
        case 'click_at':
          final x = (step.params['x'] as num?)?.toDouble() ?? 0;
          final y = (step.params['y'] as num?)?.toDouble() ?? 0;
          success = await _screenService.clickAt(x, y);
          actionResult = success ? 'Clicked at ($x, $y)' : 'Click failed';
          break;
        case 'type_text':
          final text = step.params['text'] as String? ?? '';
          final hint = step.params['field_hint'] as String?;
          success = await _screenService.typeText(text, fieldHint: hint);
          actionResult = success ? 'Typed "$text"' : 'Could not type text';
          break;
        case 'press_enter':
          success = await _submitKeyboardAction();
          actionResult = success
              ? 'Submitted the focused search/form field'
              : 'Could not submit the focused field';
          break;
        case 'swipe':
          final startX = (step.params['startX'] as num?)?.toDouble() ?? 540;
          final startY = (step.params['startY'] as num?)?.toDouble() ?? 2000;
          final endX = (step.params['endX'] as num?)?.toDouble() ?? 540;
          final endY = (step.params['endY'] as num?)?.toDouble() ?? 500;
          success = await _performSwipe(startX, startY, endX, endY);
          actionResult = 'Swiped from ($startX,$startY) to ($endX,$endY)';
          break;
        case 'scroll':
          final direction = step.params['direction'] as String? ?? 'down';
          success = await _performScroll(direction);
          actionResult = success
              ? 'Scrolled $direction'
              : 'Could not scroll $direction';
          break;
        case 'press_back':
          success = await _screenService.pressBack();
          actionResult = 'Pressed back';
          break;
        case 'press_home':
          success = await _screenService.pressHome();
          actionResult = 'Pressed home';
          break;
        case 'open_app':
          final appName = step.params['app_name'] as String? ?? '';
          actionResult = await _appLauncher.openApp(appName);
          success = actionResult.startsWith('Opened');
          break;
        case 'wait':
          await _cancellableDelay(const Duration(seconds: 1));
          actionResult = 'Waited';
          success = true;
          break;
        case 'done':
          success = true;
          actionResult = 'Done step reached';
          break;
        case SkillActionTypes.notifyUser:
        case SkillActionTypes.askHuman:
          success = true;
          actionResult =
              'Skipped interactive HITL step during memory replay';
          break;
        default:
          success = false;
          actionResult = 'Unknown action: ${step.action}';
      }

      results.add('Memory Replay Step ${i + 1}: $actionResult');
      trace?.add({
        'step': i + 1,
        'action': step.action,
        'params': step.params,
        'reasoning': 'Skill Memory Replay: ${skill.task}',
        'result': actionResult,
        'status': success ? 'success' : 'failed',
        'timestamp': DateTime.now().toIso8601String(),
      });
      developer.log(
        '=== MEMORY REPLAY RESULT ===\n$actionResult',
        name: 'PrivateAgent',
      );

      if (!success) {
        return false; // Break out of replay if a step fails
      }
    }

    return true; // All steps succeeded
  }

  /// Returns predefined navigation steps for purely UI-driven tasks.
  /// Avoids intercepting tasks better served by native tools (camera, files,
  /// battery/status, notifications, SMS, call logs, Wi-Fi/Bluetooth toggles).
  List<ActionStep>? _getNavigationShortcut(String goal) {
    final lower = goal.toLowerCase();

    if (lower.contains('dark mode') || lower.contains('dark theme')) {
      return [
        ActionStep(action: 'open_app', params: {'app_name': 'Settings'}),
        ActionStep(action: 'click_text', params: {'text': 'Display'}),
      ];
    }

    final appPatterns = <String, List<String>>{
      'Settings': ['open settings', 'open the settings'],
      'Play Store': [
        'play store',
        'playstore',
        'install app',
        'google play',
      ],
      'YouTube': ['youtube'],
      'WhatsApp': ['whatsapp'],
      'Chrome': ['chrome', 'browse', 'search google'],
      'Gmail': ['gmail'],
      'Maps': ['google maps', 'navigate to', 'directions to'],
      'Calculator': ['calculator', 'calculate'],
    };

    for (final entry in appPatterns.entries) {
      for (final keyword in entry.value) {
        if (lower.contains(keyword)) {
          return [
            ActionStep(action: 'open_app', params: {'app_name': entry.key}),
          ];
        }
      }
    }

    // Generic fallback for explicit "open <AppName>"
    final openMatch = RegExp(r'^open\s+([a-zA-Z0-9]+)').firstMatch(lower);
    if (openMatch != null) {
      String app = openMatch.group(1)!;
      app = app[0].toUpperCase() + app.substring(1);
      return [
        ActionStep(action: 'open_app', params: {'app_name': app}),
      ];
    }

    return null;
  }

  /// Evaluates whether the screen state satisfies the routine's success criteria
  Future<
      ({
        bool criteriaMet,
        String reasoning,
        int tokens,
        String prompt,
        String rawResponse,
        int durationMs,
      })> _evaluateSuccessCriteria({
    required String goal,
    required String criteria,
    required String screenContent,
    required String lastAction,
    List<String> actionHistory = const [],
  }) async {
    const evalSystemPrompt = '''
You are an autonomous agent task evaluation auditor.
You are given a TASK GOAL, the SUCCESS CRITERIA, the RECENT ACTIONS TAKEN, the LAST ACTION executed, and the CURRENT SCREEN DUMP.
Evaluate whether the success criteria has been completely fulfilled.

Respond with ONLY a JSON object:
{
  "criteria_met": true,
  "reasoning": "brief 1-sentence evaluation"
}
''';

    final historySummary = actionHistory.isNotEmpty
        ? '\nRECENT ACTIONS TAKEN:\n${actionHistory.skip(actionHistory.length > 6 ? actionHistory.length - 6 : 0).join('\n')}\n'
        : '';

    final prompt = '''
TASK GOAL: $goal
SUCCESS CRITERIA: $criteria
LAST ACTION TAKEN: $lastAction$historySummary

CURRENT SCREEN:
$screenContent

Has the success criteria been completely met?
''';

    final evalStopwatch = Stopwatch()..start();
    var activePrompt = prompt;
    int totalTokens = 0;
    String lastRawResponse = '';
    Object? lastParseError;

    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final res = await _raceWithCancel(
          AiService.runWithCancellationCheck(
            () => _cancelled,
            () => _aiService.sendTaskMessage(evalSystemPrompt, activePrompt),
          ),
        );
        if (res == null || _cancelled) {
          evalStopwatch.stop();
          return (
            criteriaMet: false,
            reasoning: 'Cancelled',
            tokens: totalTokens,
            prompt: prompt,
            rawResponse: lastRawResponse,
            durationMs: evalStopwatch.elapsedMilliseconds,
          );
        }
        totalTokens += res.totalTokens;
        lastRawResponse = res.content;

        final jsonStr = _extractJson(res.content);
        final decoded = jsonDecode(jsonStr);
        if (decoded is! Map) {
          throw const FormatException(
            'Evaluator response did not contain a JSON object.',
          );
        }
        evalStopwatch.stop();
        final met = decoded['criteria_met'] == true;
        final reasoning = decoded['reasoning']?.toString() ?? '';
        return (
          criteriaMet: met,
          reasoning: reasoning,
          tokens: totalTokens,
          prompt: prompt,
          rawResponse: lastRawResponse,
          durationMs: evalStopwatch.elapsedMilliseconds,
        );
      } on FormatException catch (e) {
        lastParseError = e;
        developer.log(
          'Success criteria parse attempt ${attempt + 1} failed: $e\nRaw: $lastRawResponse',
          name: 'PrivateAgent',
        );
        if (attempt == 0 && !_cancelled) {
          activePrompt = '''
Your previous evaluation reply was not valid JSON (${e.message}).
Respond with ONLY a single valid JSON object (quote ALL string values properly):
{"criteria_met": true_or_false, "reasoning": "brief 1-sentence evaluation"}

$prompt''';
          continue;
        }
      } catch (e) {
        evalStopwatch.stop();
        developer.log('Success criteria evaluation error: $e',
            name: 'PrivateAgent');
        return (
          criteriaMet: false,
          reasoning: 'Evaluator check skipped: $e',
          tokens: totalTokens,
          prompt: prompt,
          rawResponse: lastRawResponse,
          durationMs: evalStopwatch.elapsedMilliseconds,
        );
      }
    }

    evalStopwatch.stop();
    // Safe boolean salvage if JSON formatting failed even after retry.
    final metMatch = RegExp(
      r'"criteria_met"\s*:\s*(true|false)',
      caseSensitive: false,
    ).firstMatch(lastRawResponse);
    final salvagedMet =
        metMatch != null && metMatch.group(1)!.toLowerCase() == 'true';
    developer.log(
      'Success criteria evaluation failed after retry: $lastParseError',
      name: 'PrivateAgent',
    );
    return (
      criteriaMet: salvagedMet,
      reasoning: salvagedMet
          ? 'Success criteria met (recovered from malformed JSON).'
          : 'Evaluator output was malformed JSON; continuing.',
      tokens: totalTokens,
      prompt: prompt,
      rawResponse: lastRawResponse,
      durationMs: evalStopwatch.elapsedMilliseconds,
    );
  }

  /// Executes an AutonomousRoutine with iterative screen evaluation, bounded guardrails,
  /// scoped custom skills, ledger deduplication, and optional supervised confirmation.
  Future<String> executeAutonomousRoutine(
    AutonomousRoutine routine, {
    bool wasLockedInitially = false,
    String? triggerType,
    Map<String, dynamic>? triggerPayload,
  }) async {
    _cancelled = false;
    lastRoutineOutcomeStatus = null;
    _cancelCompleter = Completer<void>();
    await _screenService.setTaskKeepAwake(true, owner: 'routine_executor');
    if (_cancelled) {
      lastRoutineOutcomeStatus = 'cancelled';
      await _screenService.setTaskKeepAwake(false, owner: 'routine_executor');
      return 'Routine cancelled.';
    }
    try {
      return await _executeAutonomousRoutineInternal(
        routine,
        wasLockedInitially: wasLockedInitially,
        triggerType: triggerType,
        triggerPayload: triggerPayload,
      );
    } finally {
      lastRoutineOutcomeStatus ??= (_cancelled ? 'cancelled' : 'failed');
      await _screenService.setTaskKeepAwake(false, owner: 'routine_executor');
    }
  }

  Future<String> _executeAutonomousRoutineInternal(
    AutonomousRoutine routine, {
    bool wasLockedInitially = false,
    String? triggerType,
    Map<String, dynamic>? triggerPayload,
  }) async {
    _cancelCompleter ??= Completer<void>();
    if (_cancelled) {
      lastRoutineOutcomeStatus = 'cancelled';
      return 'Routine cancelled.';
    }

    lastTaskAttachments = [];
    _latestCapturePath = null;
    _usedDynamicTools = false;
    final isRunning = await _screenService.isServiceRunning();
    _hasAccessibility = isRunning;

    final List<String> results = [];
    final List<dynamic> executionTrace = [];
    final List<Map<String, dynamic>> memoryObservations = [];
    int totalTokens = 0;
    int totalLlmDurationMs = 0;
    int currentStepNumber = 0;
    bool inStepLoop = false;
    bool historyLogged = false;
    Map<String, dynamic>? inFlightStepDebug;
    Stopwatch? activeLlmStopwatch;
    final activeRunStopwatch = Stopwatch()..start();
    bool hadHitlTimeout = false;
    bool skipNextStallAndEvaluator = false;
    bool skipNextScreenStall = false;
    String? pendingHitlPromptResult;
    final List<String> sensitiveValues = [];

    final TriggerEvent? triggerEvent =
        triggerType != null && triggerType.trim().isNotEmpty
            ? TriggerEvent(
                triggerType: triggerType.trim(),
                payload: triggerPayload ?? const {},
              )
            : null;
    final registry = TriggerRegistry();
    final effectiveGoal = triggerEvent != null
        ? registry.renderTemplate(routine.goalPrompt, triggerEvent)
        : routine.goalPrompt;
    final effectiveCriteria = triggerEvent != null
        ? registry.renderTemplate(routine.successCriteria, triggerEvent)
        : routine.successCriteria;
    final triggerContextBlock = triggerEvent != null
        ? '\n${registry.buildPromptContextBlock(triggerEvent)}\n'
        : '';
    final auditFields = TriggerRegistry.extractAuditFields(
      triggerType,
      triggerPayload,
    );

    Future<void> logTerminalHistory(
      String status,
      int stepsTaken, {
      String? routineOutcome,
    }) async {
      final resolvedOutcome =
          routineOutcome ?? (hadHitlTimeout ? 'hitl_timeout' : status.toLowerCase());
      lastRoutineOutcomeStatus ??= resolvedOutcome;
      if (historyLogged) return;
      historyLogged = true;
      activeRunStopwatch.stop();
      if (activeLlmStopwatch != null) {
        activeLlmStopwatch!.stop();
        final partialMs = activeLlmStopwatch!.elapsedMilliseconds;
        totalLlmDurationMs += partialMs;
        inFlightStepDebug?['llm_duration_ms'] ??= partialMs;
        activeLlmStopwatch = null;
      }
      if (executionTrace.isNotEmpty && executionTrace.first is Map) {
        final summary = executionTrace.first as Map<String, dynamic>;
        summary['run_duration_ms'] = activeRunStopwatch.elapsedMilliseconds;
        summary['total_llm_duration_ms'] = totalLlmDurationMs;
      }
      await TaskHistoryLogger.logTask(
        effectiveGoal,
        status,
        totalTokens,
        stepsTaken,
        executionTrace.isNotEmpty ? executionTrace : results,
      );
    }

    // Resolve Persona before starting so metadata & scoped skills are visible
    final allPersonas = PersonaService().getAllPersonas();
    final persona = allPersonas.firstWhere(
      (p) => p.id == routine.personaId,
      orElse: () => PersonaService().getActivePersona(),
    );
    final personaModifier = persona.systemPromptModifier.trim().isNotEmpty
        ? '\nPERSONA INSTRUCTIONS (${persona.name}):\n${persona.systemPromptModifier.trim()}\n'
        : '';

    _report('Starting autonomous routine: "${routine.name}"...');
    executionTrace.add({
      'info':
          'Starting routine "${routine.name}" (Mode: ${routine.executionMode.name}, Max Steps: ${routine.guardrails.maxStepsPerRun}${triggerType != null ? ', Trigger: $triggerType' : ''})',
      'execution_mode': 'autonomous_routine',
      'routine_id': routine.id,
      'routine_name': routine.name,
      'persona_id': persona.id,
      'persona_name': persona.name,
      'screen_compression': _aiService.useScreenCompression,
      if (triggerType != null) 'trigger_type': triggerType,
      if (auditFields['sender']!.isNotEmpty || auditFields['snippet']!.isNotEmpty)
        'trigger_summary': '${auditFields['sender']}: ${auditFields['snippet']}'.trim(),
      'timestamp': DateTime.now().toIso8601String(),
    });
    try {
    await _logExecutionDiagnostic(
      'ROUTINE_START',
      'Routine="${routine.name}" Persona="${persona.name}" Trigger=${triggerType ?? "none"} Goal="$effectiveGoal"',
    );

    // 1. If screen was locked initially, attempt unlock routine
    if (wasLockedInitially) {
      _report('Screen was locked. Waking device and requesting keyguard dismissal...');
      if (!await _wakeAndDismissKeyguardIfNeeded(
        setShowWhenLockedOnSwipe: true,
        postSwipeMs: 1000,
      )) {
        return 'Routine cancelled.';
      }

      if (routine.unlockSkillId != null) {
        _report('Attempting unlock skill: ${routine.unlockSkillId}...');
        final unlockSkill =
            CustomSkillService().getSkillById(routine.unlockSkillId!);
        if (unlockSkill != null && unlockSkill.steps.isNotEmpty) {
          final expandedUnlock =
              CustomSkillService().resolveExpandedSteps(unlockSkill);
          for (final resolved in expandedUnlock.steps) {
            if (_cancelled) break;
            final step = resolved.step;
            final actionType = step.actionTypeHint;
            if (actionType == SkillActionTypes.clickText &&
                step.expectedElementHint != null) {
              await _executeActionCommand(
                'click_text',
                {'text': resolved.applyParameters(step.expectedElementHint!)},
              );
            } else if (actionType == SkillActionTypes.typeText) {
              final text = resolved.applyParameters(
                step.expectedElementHint ?? step.instruction,
              );
              await _executeActionCommand('type_text', {'text': text});
            } else if (actionType == SkillActionTypes.pressEnter) {
              await _executeActionCommand('press_enter', const {});
            } else if (actionType == SkillActionTypes.swipe) {
              await _executeActionCommand(
                'swipe',
                {'startX': 540, 'startY': 1800, 'endX': 540, 'endY': 400},
              );
            } else if (actionType == SkillActionTypes.scroll) {
              await _executeActionCommand('scroll', {'direction': 'down'});
            } else if (actionType == SkillActionTypes.wait) {
              await _executeActionCommand('wait', const {});
            }
            if (!await _cancellableDelay(const Duration(milliseconds: 1000))) {
              break;
            }
          }
        }
      }
      if (_cancelled || !await _cancellableDelay(const Duration(milliseconds: 1500))) {
        return 'Routine cancelled.';
      }
      final stillLocked = await _screenService.isKeyguardLocked();
      if (stillLocked) {
        await _screenService.setShowWhenLocked(true);
        final msg =
            'Failed: Screen remained locked after unlock skill execution.';
        _report(msg);
        executionTrace.add({
          'info': msg,
          'timestamp': DateTime.now().toIso8601String(),
        });
        await logTerminalHistory('Failed', 0);
        return msg;
      }
    }

    // 2. Match Persona-scoped Custom Skill Recipes (same pipeline as direct tasks)
    final routingInput = triggerContextBlock.isNotEmpty
        ? '$effectiveGoal\n$triggerContextBlock'
        : effectiveGoal;
    final skillSetup = await _resolveScopedSkillForExecution(
      goal: effectiveGoal,
      routingInput: routingInput,
      persona: persona,
      executionMode: 'autonomous_routine',
      executionTrace: executionTrace,
      results: results,
      onLlmDurationMeasured: (ms) => totalLlmDurationMs += ms,
    );
    if (_cancelled) return 'Routine cancelled.';

    final CustomSkill? activeRecipe = skillSetup.activeRecipe;
    final List<ResolvedRecipeStep> expandedRecipeSteps = skillSetup.expandedSteps;
    int recipeStepIndex = 0;
    final Set<int> confirmedRecipeSteps = {};
    final List<String> executedActionHistory = [];
    final List<ActionStep> executedSteps = [];

    if (activeRecipe != null && expandedRecipeSteps.isNotEmpty) {
      _report(
        'Routine matched Skill Recipe: "${activeRecipe.name}" (${expandedRecipeSteps.length} steps)...',
      );
      onRoutineProgress?.call(RoutineProgressUpdate(
        step: 0,
        maxSteps: routine.guardrails.maxStepsPerRun,
        kind: 'skill_matched',
        message:
            'Matched skill "${activeRecipe.name}" (${expandedRecipeSteps.length} steps)',
      ));
    }

    // 3. Resolve recent ledger context for anti-looping / deduplication
    String ledgerContext = _buildLedgerContextBlock(routine.id);

    final maxSteps = routine.guardrails.maxStepsPerRun;
    final maxDurationSeconds = routine.guardrails.maxDurationSeconds;
    String lastAction = '';
    String lastExactActionKey = '';
    int sameActionCount = 0;
    int sameExactActionCount = 0;
    String lastScreenContent = '';
    int unchangedScreenCount = 0;
    int consecutiveFailures = 0;
    String lastFailedAction = '';
    final Map<String, int> actionFailureCounts = {};

    // If currently inside PrivateAgent app and Accessibility is running for UI routines,
    // keep PrivateAgent backgrounded only when the recipe/routine opens UI directly.
    final currentPkg = _hasAccessibility ? await _screenService.getCurrentPackage() : null;
    if (_hasAccessibility &&
        (currentPkg == 'com.orailnoor.privateagent' ||
            currentPkg == 'com.orailnoor.privateagent.beta') &&
        activeRecipe != null &&
        expandedRecipeSteps.isNotEmpty &&
        _isUiScreenAction(expandedRecipeSteps.first.step.actionTypeHint ?? 'custom')) {
      _report('Moving to background...');
      await _screenService.pressHome();
      if (!await _cancellableDelay(const Duration(milliseconds: 1500))) {
        return 'Routine cancelled.';
      }
    }

    for (int step = 0; step < maxSteps; step++) {
      currentStepNumber = step;
      inStepLoop = true;
      inFlightStepDebug = null;

      if (_cancelled) {
        _report('Routine cancelled by user.');
        results.add('Routine cancelled by user.');
        executionTrace.add({
          'info': 'Routine cancelled by user at step ${step + 1}.',
          'timestamp': DateTime.now().toIso8601String(),
        });
        await logTerminalHistory('Cancelled', step);
        return 'Routine cancelled.';
      }

      if (maxDurationSeconds > 0 &&
          activeRunStopwatch.elapsed.inSeconds >= maxDurationSeconds) {
        final timeoutMsg =
            'Routine timeout reached (${maxDurationSeconds}s) before fulfilling success criteria.';
        _report(timeoutMsg);
        results.add(timeoutMsg);
        executionTrace.add({
          'info': timeoutMsg,
          'timestamp': DateTime.now().toIso8601String(),
        });
        await logTerminalHistory('Timeout', step);
        return timeoutMsg;
      }

      // Verify screen is still active & unlocked mid-routine
      final isInteractive = await _screenService.isScreenInteractive();
      final isLocked = await _screenService.isKeyguardLocked();
      if (!isInteractive || isLocked) {
        _report('Screen sleep/lock detected mid-routine. Restoring screen...');
        if (!await _wakeAndDismissKeyguardIfNeeded(postSwipeMs: 600)) {
          return 'Routine cancelled.';
        }
      }

      final delay = _adaptiveStepDelayMs(lastAction);
      if (!await _cancellableDelay(Duration(milliseconds: delay))) {
        _report('Routine cancelled by user.');
        results.add('Routine cancelled by user.');
        executionTrace.add({
          'info': 'Routine cancelled by user before step ${step + 1}.',
          'timestamp': DateTime.now().toIso8601String(),
        });
        await logTerminalHistory('Cancelled', step);
        return 'Routine cancelled.';
      }

      // Read screen using shared compression setting
      final screenContent = await _readScreenForTask(effectiveGoal);
      if (screenContent == null || _cancelled) {
        return 'Routine cancelled.';
      }
      final justResumedFromHitl = skipNextStallAndEvaluator;
      if (justResumedFromHitl) {
        unchangedScreenCount = 0;
        skipNextStallAndEvaluator = false;
        skipNextScreenStall = false;
        ledgerContext = _buildLedgerContextBlock(routine.id);
      } else if (skipNextScreenStall) {
        unchangedScreenCount = 0;
        skipNextScreenStall = false;
      } else if (step > 0 && screenContent == lastScreenContent) {
        unchangedScreenCount++;
      } else {
        unchangedScreenCount = 0;
      }
      lastScreenContent = screenContent;
      final safeRoutineScreen =
          _redactSensitiveText(screenContent, sensitiveValues);
      await _logExecutionDiagnostic(
        'ROUTINE_SCREEN_STEP_${step + 1}',
        safeRoutineScreen,
      );

      // Check success criteria evaluation after step 1 (skip mid-recipe until steps finish
      // and skip immediately after resuming from an ask_human pause)
      final recipeInProgress = activeRecipe != null &&
          expandedRecipeSteps.isNotEmpty &&
          recipeStepIndex < expandedRecipeSteps.length;
      if (step > 0 &&
          lastAction.isNotEmpty &&
          !recipeInProgress &&
          !justResumedFromHitl) {
        _report('Evaluating screen against success criteria...');
        final evalResult = await _evaluateSuccessCriteria(
          goal: effectiveGoal,
          criteria: effectiveCriteria,
          screenContent: screenContent,
          lastAction: lastAction,
          actionHistory: executedActionHistory,
        );
        totalTokens += evalResult.tokens;
        totalLlmDurationMs += evalResult.durationMs;
        if (_cancelled) {
          return 'Routine cancelled.';
        }

        if (evalResult.criteriaMet) {
          _report('Success criteria met! Routine complete.');
          onRoutineProgress?.call(RoutineProgressUpdate(
            step: step + 1,
            maxSteps: maxSteps,
            kind: 'evaluator',
            message: 'Success criteria verified by evaluator',
            reasoning: evalResult.reasoning,
            success: true,
            llmDurationMs: evalResult.durationMs,
          ));
          results.add('Success criteria verified by evaluator.');
          executionTrace.add({
            'step': step + 1,
            'action': 'evaluator_check',
            'intent': 'Evaluate screen against success criteria',
            'reasoning': evalResult.reasoning.isNotEmpty
                ? evalResult.reasoning
                : 'Evaluator verified success criteria met: "$effectiveCriteria"',
            'result': 'Success criteria satisfied',
            'status': 'success',
            if (_aiService.enableVerbosePromptTrace)
              'debug': {
                'execution_mode': 'autonomous_routine',
                'persona_id': persona.id,
                'persona_name': persona.name,
                'injected_sections': const ['evaluator'],
                'screen_dump': _capTraceText(screenContent, maxChars: 16000),
                'prompt': _capTraceText(evalResult.prompt, maxChars: 20000),
                'raw_response': _capTraceText(evalResult.rawResponse, maxChars: 8000),
                'tokens': evalResult.tokens,
                'llm_duration_ms': evalResult.durationMs,
              },
            'timestamp': DateTime.now().toIso8601String(),
          });
          await _notificationService.showTaskCompleteNotification(
            'Routine Complete',
            'Routine "${routine.name}" finished successfully.',
          );
          await logTerminalHistory('Success', step + 1);
          unawaited(_personaMemory.recordExecution(
            persona: persona,
            aiService: _aiService,
            source: 'routine',
            goalOrQuery: effectiveGoal,
            outcome: 'success',
            finalReply: 'Success criteria verified: $effectiveCriteria',
            observations: memoryObservations,
          ));
          return 'Done.';
        } else {
          onRoutineProgress?.call(RoutineProgressUpdate(
            step: step + 1,
            maxSteps: maxSteps,
            kind: 'evaluator',
            message: 'Evaluator check: success criteria not yet met',
            reasoning: evalResult.reasoning,
            llmDurationMs: evalResult.durationMs,
          ));
          if (_aiService.enableVerbosePromptTrace) {
            executionTrace.add({
              'info':
                  'Evaluator Step ${step + 1}: criteria not yet met (${evalResult.reasoning})',
              'debug': {
                'prompt': _capTraceText(evalResult.prompt, maxChars: 12000),
                'raw_response': _capTraceText(evalResult.rawResponse, maxChars: 4000),
                'tokens': evalResult.tokens,
                'llm_duration_ms': evalResult.durationMs,
              },
              'timestamp': DateTime.now().toIso8601String(),
            });
          }
        }
      }

      final historyBlock = executedActionHistory.isNotEmpty
          ? '\nEXECUTED ACTIONS SO FAR:\n${executedActionHistory.skip(executedActionHistory.length > 6 ? executedActionHistory.length - 6 : 0).join('\n')}\n'
          : '';
      final effectivePrevResult =
          pendingHitlPromptResult ??
          (step > 0 && results.isNotEmpty ? results.last : null);
      pendingHitlPromptResult = null;
      final prevResultStr = effectivePrevResult != null
          ? '\nPREVIOUS ACTION RESULT: $effectivePrevResult\n'
          : '';

      final failureHint = _buildLoopAndStuckWarning(
        consecutiveFailures: consecutiveFailures,
        unchangedScreenCount: unchangedScreenCount,
        actionFailureCounts: actionFailureCounts,
      );

      if (activeRecipe != null && expandedRecipeSteps.isNotEmpty) {
        final confirmed = await _confirmRecipeStepIfNeeded(
          expandedRecipeSteps: expandedRecipeSteps,
          recipeStepIndex: recipeStepIndex,
          confirmedRecipeSteps: confirmedRecipeSteps,
        );
        if (_cancelled || !confirmed) {
          results.add('Routine cancelled at confirmation checkpoint.');
          _report('Routine cancelled at confirmation checkpoint.');
          executionTrace.add({
            'info': 'Routine cancelled at confirmation checkpoint.',
            'timestamp': DateTime.now().toIso8601String(),
          });
          await logTerminalHistory('Cancelled', step);
          return 'Routine cancelled.';
        }
      }
      final recipeDirective = activeRecipe != null && expandedRecipeSteps.isNotEmpty
          ? _buildRecipeDirective(
              activeRecipe: activeRecipe,
              expandedRecipeSteps: expandedRecipeSteps,
              recipeStepIndex: recipeStepIndex,
            )
          : '';

      final memoryLookupPersona =
          persona.isDraft && persona.draftOfPersonaId != null
              ? persona.copyWith(id: persona.draftOfPersonaId)
              : persona;
      final memoryContext = await _personaMemory.buildPromptContext(
        memoryLookupPersona,
        queryText: effectiveGoal,
        screenContent: screenContent,
      );
      final memoryBlock = memoryContext.isNotEmpty ? '\n$memoryContext\n' : '';

      final prompt = '''
ROUTINE GOAL: $effectiveGoal
SUCCESS CRITERIA: $effectiveCriteria
$triggerContextBlock$personaModifier$memoryBlock$recipeDirective$ledgerContext$historyBlock
CURRENT SCREEN TEXT DUMP:
$screenContent$prevResultStr$failureHint
Step ${step + 1}/$maxSteps. Look at the text dump and coordinates. What is the single next action to make progress toward the success criteria?
''';

      final scrubbedPrompt = _redactSensitiveText(prompt, sensitiveValues);
      inFlightStepDebug = _aiService.enableVerbosePromptTrace
          ? _buildStepDebugPayload(
              executionMode: 'autonomous_routine',
              persona: persona,
              matchedSkill: activeRecipe,
              recipeStepIndex: recipeStepIndex,
              hasPersonaModifier: personaModifier.isNotEmpty,
              hasMemoryBlock: memoryBlock.isNotEmpty,
              recipeDirective: recipeDirective,
              hasTriggerBlock: triggerContextBlock.isNotEmpty,
              hasLedgerBlock: ledgerContext.isNotEmpty,
              hasHistoryBlock: historyBlock.isNotEmpty,
              hasHitlTools: isHitlEnabled,
              screenContent: safeRoutineScreen,
              prompt: scrubbedPrompt,
              rawResponse: '',
              tokens: 0,
            )
          : null;
      await _logExecutionDiagnostic('ROUTINE_PROMPT_STEP_${step + 1}', scrubbedPrompt);

      String response;
      int stepTokens = 0;
      int stepLlmDurationMs = 0;
      final llmStopwatch = Stopwatch()..start();
      activeLlmStopwatch = llmStopwatch;
      try {
        _cancelCompleter ??= Completer<void>();
        if (_cancelled) {
          llmStopwatch.stop();
          activeLlmStopwatch = null;
          return 'Routine cancelled.';
        }
        _report('Step ${step + 1}/$maxSteps: Asking AI...');
        onRoutineProgress?.call(RoutineProgressUpdate(
          step: step + 1,
          maxSteps: maxSteps,
          kind: 'phase',
          message: 'Asking AI for next action',
        ));
        final aiFuture = AiService.runWithCancellationCheck(
          () => _cancelled,
          () => _aiService.sendTaskMessage(
            _buildTaskSystemPrompt(),
            prompt,
            temperatureOverride: persona.temperatureOverride,
          ),
        );
        final result = await Future.any([
          aiFuture.then((r) => r),
          _cancelCompleter!.future.then((_) => null),
        ]);

        llmStopwatch.stop();
        final elapsedMs = llmStopwatch.elapsedMilliseconds;
        stepLlmDurationMs += elapsedMs;
        totalLlmDurationMs += elapsedMs;
        activeLlmStopwatch = null;
        inFlightStepDebug?['llm_duration_ms'] = stepLlmDurationMs;

        if (result == null || _cancelled) {
          return 'Routine cancelled.';
        }

        final aiResponse = result as AiResponse;
        response = aiResponse.content;
        stepTokens = aiResponse.totalTokens;
        totalTokens += stepTokens;
        await _logExecutionDiagnostic(
          'ROUTINE_RAW_RESPONSE_STEP_${step + 1}',
          '(${elapsedMs}ms)\n$response',
        );
      } catch (e) {
        llmStopwatch.stop();
        if (activeLlmStopwatch == llmStopwatch) {
          final elapsedMs = llmStopwatch.elapsedMilliseconds;
          stepLlmDurationMs += elapsedMs;
          totalLlmDurationMs += elapsedMs;
          inFlightStepDebug?['llm_duration_ms'] = stepLlmDurationMs;
          activeLlmStopwatch = null;
        }
        if (_cancelled) return 'Routine cancelled.';
        results.add('LLM Error: $e');
        onRoutineProgress?.call(RoutineProgressUpdate(
          step: step + 1,
          maxSteps: maxSteps,
          kind: 'blocked',
          message: 'LLM request error: $e',
          success: false,
          llmDurationMs: stepLlmDurationMs > 0 ? stepLlmDurationMs : null,
        ));
        executionTrace.add({
          'info': 'Step ${step + 1} LLM error: $e',
          if (inFlightStepDebug != null) 'debug': inFlightStepDebug,
          'timestamp': DateTime.now().toIso8601String(),
        });
        inFlightStepDebug = null;
        consecutiveFailures++;
        continue;
      }

      Map<String, dynamic>? actionJson;
      try {
        final jsonStr = _extractJson(response);
        actionJson = jsonDecode(jsonStr) as Map<String, dynamic>;
      } catch (firstError) {
        developer.log(
          '=== ROUTINE JSON PARSE FAILED, RETRYING ===\nError: $firstError\nRaw: $response',
          name: 'PrivateAgent',
        );
        _report('Retrying routine step ${step + 1}...');
        onRoutineProgress?.call(RoutineProgressUpdate(
          step: step + 1,
          maxSteps: maxSteps,
          kind: 'phase',
          message: 'Retrying AI step after parse error',
        ));
        if (!await _cancellableDelay(const Duration(seconds: 2))) {
          return 'Routine cancelled.';
        }
        final retryStopwatch = Stopwatch()..start();
        activeLlmStopwatch = retryStopwatch;
        try {
          final retryResponse = await _raceWithCancel(
            AiService.runWithCancellationCheck(
              () => _cancelled,
              () => _aiService.sendTaskMessage(
                _buildTaskSystemPrompt(),
                prompt,
                temperatureOverride: persona.temperatureOverride,
              ),
            ),
          );
          retryStopwatch.stop();
          final retryMs = retryStopwatch.elapsedMilliseconds;
          stepLlmDurationMs += retryMs;
          totalLlmDurationMs += retryMs;
          activeLlmStopwatch = null;
          inFlightStepDebug?['llm_duration_ms'] = stepLlmDurationMs;
          if (retryResponse == null || _cancelled) {
            return 'Routine cancelled.';
          }
          stepTokens += retryResponse.totalTokens;
          totalTokens += retryResponse.totalTokens;
          response = retryResponse.content;
          final jsonStr = _extractJson(response);
          actionJson = jsonDecode(jsonStr) as Map<String, dynamic>;
        } catch (e) {
          retryStopwatch.stop();
          if (activeLlmStopwatch == retryStopwatch) {
            final retryMs = retryStopwatch.elapsedMilliseconds;
            stepLlmDurationMs += retryMs;
            totalLlmDurationMs += retryMs;
            inFlightStepDebug?['llm_duration_ms'] = stepLlmDurationMs;
            activeLlmStopwatch = null;
          }
          if (_cancelled) return 'Routine cancelled.';
          results.add('Failed to parse AI action: $e');
          onRoutineProgress?.call(RoutineProgressUpdate(
            step: step + 1,
            maxSteps: maxSteps,
            kind: 'blocked',
            message: 'Failed to parse AI action after retry: $e',
            success: false,
            llmDurationMs: stepLlmDurationMs > 0 ? stepLlmDurationMs : null,
          ));
          executionTrace.add({
            'info': 'Step ${step + 1} JSON parse failed after retry: $e',
            if (_aiService.enableVerbosePromptTrace)
              'debug': {
                'prompt': _capTraceText(prompt, maxChars: 12000),
                'raw_response': _capTraceText(response, maxChars: 8000),
                'tokens': stepTokens,
                'llm_duration_ms': stepLlmDurationMs,
              },
            'timestamp': DateTime.now().toIso8601String(),
          });
          inFlightStepDebug = null;
          consecutiveFailures++;
          continue;
        }
      }

      final rawAction = actionJson['action'] as String? ?? '';
      final params = (actionJson['params'] as Map<String, dynamic>?) ?? {};
      final isComplete = actionJson['is_complete'] as bool? ?? false;
      final reasoning = actionJson['reasoning'] as String? ?? '';
      final finalResponse =
          (actionJson['final_response']?.toString() ??
                  params['final_response']?.toString() ??
                  params['summary']?.toString() ??
                  '')
              .trim();
      final isDuplicatePostRecipeSend = activeRecipe != null &&
          expandedRecipeSteps.isNotEmpty &&
          recipeStepIndex >= expandedRecipeSteps.length &&
          _isDuplicatePostRecipeTerminalClick(
            activeRecipe: activeRecipe,
            expandedSteps: expandedRecipeSteps,
            executedSteps: executedSteps,
            action: rawAction,
            params: params,
          );
      final action = isDuplicatePostRecipeSend ? 'done' : rawAction;

      final scrubbedRawResponse =
          _redactSensitiveText(response, sensitiveValues);
      final scrubbedPromptForDebug =
          _redactSensitiveText(prompt, sensitiveValues);
      final stepDebugPayload = _aiService.enableVerbosePromptTrace
          ? _buildStepDebugPayload(
              executionMode: 'autonomous_routine',
              persona: persona,
              matchedSkill: activeRecipe,
              recipeStepIndex: recipeStepIndex,
              hasPersonaModifier: personaModifier.isNotEmpty,
              hasMemoryBlock: memoryBlock.isNotEmpty,
              recipeDirective: recipeDirective,
              hasTriggerBlock: triggerContextBlock.isNotEmpty,
              hasLedgerBlock: ledgerContext.isNotEmpty,
              hasHistoryBlock: historyBlock.isNotEmpty,
              hasHitlTools: isHitlEnabled,
              screenContent: safeRoutineScreen,
              prompt: scrubbedPromptForDebug,
              rawResponse: scrubbedRawResponse,
              tokens: stepTokens,
              llmDurationMs: stepLlmDurationMs,
            )
          : null;

      inFlightStepDebug = stepDebugPayload;

      if (action == SkillActionTypes.notifyUser) {
        final notifyOutcome = await _handleNotifyUserAction(
          params: params,
          reasoning: reasoning,
          taskTitle: routine.name,
        );
        if (_cancelled) {
          return 'Routine cancelled.';
        }
        final safeParams = _redactParams(params, sensitiveValues);
        final safeResult = _redactSensitiveText(
          notifyOutcome.resultText,
          sensitiveValues,
        );
        final safeReasoning = _redactSensitiveText(reasoning, sensitiveValues);
        onRoutineProgress?.call(RoutineProgressUpdate(
          step: step + 1,
          maxSteps: maxSteps,
          kind: 'action',
          message: safeResult,
          action: action,
          params: safeParams,
          reasoning: safeReasoning,
          success: notifyOutcome.success,
          llmDurationMs: stepLlmDurationMs > 0 ? stepLlmDurationMs : null,
        ));
        results.add('Step ${step + 1}: $safeResult ($safeReasoning)');
        executedActionHistory.add(
          'Step ${step + 1}: ${_formatActionDescription(action, safeParams)} -> $safeResult',
        );
        executionTrace.add({
          'step': step + 1,
          'action': action,
          'params': safeParams,
          'reasoning': safeReasoning,
          'result': safeResult,
          'status': notifyOutcome.success ? 'success' : 'failed',
          if (stepDebugPayload != null) 'debug': stepDebugPayload,
          'timestamp': DateTime.now().toIso8601String(),
        });
        inFlightStepDebug = null;
        _recordObservation(
          memoryObservations,
          stepNumber: step + 1,
          action: action,
          params: safeParams,
          reasoning: safeReasoning,
          result: safeResult,
          success: notifyOutcome.success,
          screenContent: screenContent,
        );
        lastAction = action;
        if (notifyOutcome.success &&
            activeRecipe != null &&
            recipeStepIndex < expandedRecipeSteps.length &&
            _shouldAdvanceRecipeStep(
              currentStep: expandedRecipeSteps[recipeStepIndex].step,
              executedAction: action,
            )) {
          recipeStepIndex++;
        }
        if (isComplete) {
          final safeFinal = _redactSensitiveText(
            finalResponse.isNotEmpty
                ? finalResponse
                : notifyOutcome.message,
            sensitiveValues,
          );
          await logTerminalHistory('Success', step + 1);
          unawaited(_personaMemory.recordExecution(
            persona: persona,
            aiService: _aiService,
            source: 'routine',
            goalOrQuery: effectiveGoal,
            outcome: hadHitlTimeout ? 'hitl_timeout' : 'success',
            finalReply: safeFinal,
            observations: memoryObservations,
          ));
          return safeFinal;
        }
        continue;
      }

      if (action == SkillActionTypes.askHuman) {
        final askOutcome = await _handleAskHumanAction(
          params: params,
          reasoning: reasoning,
          taskTitle: routine.name,
          runStopwatch: activeRunStopwatch,
        );
        if (askOutcome.rawSecret != null && askOutcome.rawSecret!.isNotEmpty) {
          sensitiveValues.add(askOutcome.rawSecret!);
        }
        if (askOutcome.timedOut) {
          hadHitlTimeout = true;
        } else if (askOutcome.success) {
          hadHitlTimeout = false;
        }
        final safeParams = _redactParams(params, sensitiveValues);
        final safeResult = askOutcome.safeResultText;
        final safeReasoning = _redactSensitiveText(reasoning, sensitiveValues);
        onRoutineProgress?.call(RoutineProgressUpdate(
          step: step + 1,
          maxSteps: maxSteps,
          kind: 'action',
          message: safeResult,
          action: action,
          params: safeParams,
          reasoning: safeReasoning,
          success: askOutcome.success,
          llmDurationMs: stepLlmDurationMs > 0 ? stepLlmDurationMs : null,
        ));
        results.add('Step ${step + 1}: $safeResult ($safeReasoning)');
        executedActionHistory.add(
          'Step ${step + 1}: ${_formatActionDescription(action, safeParams)} -> $safeResult',
        );
        executionTrace.add({
          'step': step + 1,
          'action': action,
          'params': safeParams,
          'reasoning': safeReasoning,
          'result': safeResult,
          'status': askOutcome.cancelled
              ? 'cancelled'
              : (askOutcome.timedOut
                    ? 'timeout'
                    : (askOutcome.success ? 'success' : 'failed')),
          if (askOutcome.response.channel != null)
            'hitl_channel': askOutcome.response.channel,
          if (askOutcome.response.waitDurationMs != null)
            'hitl_wait_ms': askOutcome.response.waitDurationMs,
          if (stepDebugPayload != null) 'debug': stepDebugPayload,
          'timestamp': DateTime.now().toIso8601String(),
        });
        inFlightStepDebug = null;
        _recordObservation(
          memoryObservations,
          stepNumber: step + 1,
          action: action,
          params: safeParams,
          reasoning: safeReasoning,
          result: safeResult,
          success: askOutcome.success,
          screenContent: screenContent,
        );
        if (askOutcome.cancelled || _cancelled) {
          await logTerminalHistory('Cancelled', step + 1);
          if (memoryObservations.isNotEmpty) {
            unawaited(_personaMemory.recordExecution(
              persona: persona,
              aiService: _aiService,
              source: 'routine',
              goalOrQuery: effectiveGoal,
              outcome: 'cancelled',
              finalReply: 'Routine cancelled during human input wait.',
              observations: memoryObservations,
            ));
          }
          return 'Routine cancelled.';
        }
        lastAction = action;
        skipNextStallAndEvaluator = true;
        pendingHitlPromptResult = askOutcome.modelResultText;
        if (askOutcome.success &&
            activeRecipe != null &&
            recipeStepIndex < expandedRecipeSteps.length &&
            _shouldAdvanceRecipeStep(
              currentStep: expandedRecipeSteps[recipeStepIndex].step,
              executedAction: action,
            )) {
          recipeStepIndex++;
        }
        continue;
      }

      if (AgentToolRegistry.supportsTool(action)) {
        final toolResult = await _executeNativeToolInLoop(
          action,
          params,
          taskTitle: routine.name,
          runStopwatch: activeRunStopwatch,
        );
        if (_cancelled) {
          return 'Routine cancelled.';
        }
        final safeParams = _redactParams(params, sensitiveValues);
        final safeResult =
            _redactSensitiveText(toolResult.message, sensitiveValues);
        final safeReasoning = _redactSensitiveText(reasoning, sensitiveValues);
        onRoutineProgress?.call(RoutineProgressUpdate(
          step: step + 1,
          maxSteps: maxSteps,
          kind: 'action',
          message: safeResult,
          action: action,
          params: safeParams,
          reasoning: safeReasoning,
          success: toolResult.success,
          llmDurationMs: stepLlmDurationMs > 0 ? stepLlmDurationMs : null,
        ));
        results.add('Step ${step + 1}: $safeResult ($safeReasoning)');
        executedActionHistory.add(
          'Step ${step + 1}: ${_formatActionDescription(action, safeParams)} -> $safeResult',
        );
        executionTrace.add({
          'step': step + 1,
          'action': action,
          'params': safeParams,
          'reasoning': safeReasoning,
          'result': safeResult,
          'status': toolResult.success ? 'success' : 'failed',
          if (stepDebugPayload != null) 'debug': stepDebugPayload,
          'timestamp': DateTime.now().toIso8601String(),
        });
        inFlightStepDebug = null;
        _recordObservation(
          memoryObservations,
          stepNumber: step + 1,
          action: action,
          params: safeParams,
          reasoning: safeReasoning,
          result: safeResult,
          success: toolResult.success,
          screenContent: safeRoutineScreen,
        );
        lastAction = action;
        skipNextScreenStall = true;
        if (toolResult.success) {
          consecutiveFailures = 0;
          lastFailedAction = '';
          actionFailureCounts[action] = 0;
          executedSteps.add(ActionStep(action: action, params: safeParams));
          if (activeRecipe != null &&
              recipeStepIndex < expandedRecipeSteps.length &&
              _shouldAdvanceRecipeStep(
                currentStep: expandedRecipeSteps[recipeStepIndex].step,
                executedAction: action,
              )) {
            recipeStepIndex++;
          }
          if (isComplete) {
            final safeFinal = _redactSensitiveText(
              finalResponse.isNotEmpty ? finalResponse : toolResult.message,
              sensitiveValues,
            );
            await logTerminalHistory('Success', step + 1);
            unawaited(_personaMemory.recordExecution(
              persona: persona,
              aiService: _aiService,
              source: 'routine',
              goalOrQuery: effectiveGoal,
              outcome: hadHitlTimeout ? 'hitl_timeout' : 'success',
              finalReply: safeFinal,
              observations: memoryObservations,
            ));
            return safeFinal;
          }
        } else {
          consecutiveFailures++;
          lastFailedAction = action;
          actionFailureCounts[action] = (actionFailureCounts[action] ?? 0) + 1;
        }
        continue;
      }

      if (action == 'done' || isComplete) {
        final rawDoneMessage =
            finalResponse.isNotEmpty ? finalResponse : 'Done.';
        final doneMessage = _redactSensitiveText(
          rawDoneMessage,
          sensitiveValues,
        );
        final safeDoneReasoning =
            _redactSensitiveText(reasoning, sensitiveValues);
        final safeDoneParams = _redactParams(params, sensitiveValues);
        _report('Routine signaled done.');
        onRoutineProgress?.call(RoutineProgressUpdate(
          step: step + 1,
          maxSteps: maxSteps,
          kind: 'action',
          message: doneMessage,
          action: 'done',
          reasoning: safeDoneReasoning,
          success: true,
          llmDurationMs: stepLlmDurationMs > 0 ? stepLlmDurationMs : null,
        ));
        results.add('Routine completed.');
        executionTrace.add({
          'step': step + 1,
          'action': 'done',
          'intent': safeDoneReasoning.isNotEmpty
              ? safeDoneReasoning
              : 'Routine completed',
          'reasoning': safeDoneReasoning,
          'result': finalResponse.isNotEmpty
              ? doneMessage
              : 'Routine finished successfully',
          'status': 'success',
          if (stepDebugPayload != null) 'debug': stepDebugPayload,
          'timestamp': DateTime.now().toIso8601String(),
        });
        inFlightStepDebug = null;
        _recordObservation(
          memoryObservations,
          stepNumber: step + 1,
          action: 'done',
          params: safeDoneParams,
          reasoning: safeDoneReasoning,
          result: 'Routine finished',
          success: true,
          screenContent: safeRoutineScreen,
        );
        await logTerminalHistory('Success', step + 1);
        unawaited(_personaMemory.recordExecution(
          persona: persona,
          aiService: _aiService,
          source: 'routine',
          goalOrQuery: effectiveGoal,
          outcome: hadHitlTimeout ? 'hitl_timeout' : 'success',
          finalReply: finalResponse.isNotEmpty
              ? doneMessage
              : (safeDoneReasoning.trim().isEmpty
                    ? 'Done.'
                    : safeDoneReasoning.trim()),
          observations: memoryObservations,
        ));
        return doneMessage;
      }

      final exactKey = '$action:${jsonEncode(params)}';
      sameActionCount = action == lastAction ? sameActionCount + 1 : 1;
      sameExactActionCount =
          exactKey == lastExactActionKey ? sameExactActionCount + 1 : 1;
      lastExactActionKey = exactKey;
      final repeatLimit = action == 'press_enter'
          ? 2
          : (action == 'scroll' || action == 'swipe' ? 3 : 1000);
      if (sameActionCount > repeatLimit || sameExactActionCount > 3) {
        final blockedResult =
            'Blocked repeated $action action. Use a different action on the visible screen.';
        results.add(blockedResult);
        _report(blockedResult);
        onRoutineProgress?.call(RoutineProgressUpdate(
          step: step + 1,
          maxSteps: maxSteps,
          kind: 'blocked',
          message: blockedResult,
          action: action,
          params: params,
          success: false,
          llmDurationMs: stepLlmDurationMs > 0 ? stepLlmDurationMs : null,
        ));
        executionTrace.add({
          'info': blockedResult,
          'timestamp': DateTime.now().toIso8601String(),
        });
        consecutiveFailures = 3;
        lastFailedAction = action;
        lastAction = action;
        inFlightStepDebug = null;
        continue;
      }
      lastAction = action;

      // Check Supervised approval gate if typing text / sending message
      if (action == 'type_text') {
        final textToType = params['text'] as String? ?? '';
        if (routine.executionMode == RoutineExecutionMode.supervised &&
            (onHumanInputRequired != null || onConfirmationRequired != null)) {
          _report('Supervised approval requested: "$textToType"');
          final promptText = 'Approve sending message: "$textToType"?';
          bool approved = false;
          if (onHumanInputRequired != null) {
            final askOutcome = await _handleAskHumanAction(
              params: {
                'question': promptText,
                'input_type': 'confirm',
                'include_screenshot': false,
              },
              reasoning: 'Supervised confirmation checkpoint',
              taskTitle: routine.name,
              runStopwatch: activeRunStopwatch,
            );
            if (_cancelled || askOutcome.cancelled) {
              return 'Routine cancelled.';
            }
            if (askOutcome.timedOut) {
              hadHitlTimeout = true;
            }
            skipNextStallAndEvaluator = true;
            approved = askOutcome.response.answered &&
                askOutcome.response.approved == true;
          } else {
            final legacyApproved = await _raceWithCancel(
              onConfirmationRequired!(promptText),
            );
            if (_cancelled) {
              return 'Routine cancelled.';
            }
            approved = legacyApproved == true;
          }
          if (!approved) {
            results.add('Action rejected by user during supervised checkpoint.');
            executionTrace.add({
              'step': step + 1,
              'action': 'supervised_checkpoint',
              'params': {'text': textToType},
              'reasoning': 'Action requires supervised user confirmation',
              'result': 'Rejected by user during supervised checkpoint',
              'status': 'rejected',
              if (stepDebugPayload != null) 'debug': stepDebugPayload,
              'timestamp': DateTime.now().toIso8601String(),
            });
            inFlightStepDebug = null;
            _report('Message skipped (rejected by user).');
            onRoutineProgress?.call(RoutineProgressUpdate(
              step: step + 1,
              maxSteps: maxSteps,
              kind: 'blocked',
              message: 'Supervised checkpoint rejected typing "$textToType"',
              action: action,
              params: params,
              success: false,
              llmDurationMs: stepLlmDurationMs > 0 ? stepLlmDurationMs : null,
            ));
            continue;
          }
        }
      }

      // Execute action
      final safeExecParams = _redactParams(params, sensitiveValues);
      final safeExecReasoning =
          _redactSensitiveText(reasoning, sensitiveValues);
      _report('Action (${step + 1}/$maxSteps): $action $safeExecParams');
      final success = await _executeActionCommand(action, params);
      final rawActionDesc = _formatActionDescription(action, params);
      final actionDesc =
          _redactSensitiveText(rawActionDesc, sensitiveValues);
      onRoutineProgress?.call(RoutineProgressUpdate(
        step: step + 1,
        maxSteps: maxSteps,
        kind: 'action',
        message: '$actionDesc -> ${success ? "succeeded" : "failed"}',
        action: action,
        params: safeExecParams,
        reasoning: safeExecReasoning,
        success: success,
        llmDurationMs: stepLlmDurationMs > 0 ? stepLlmDurationMs : null,
      ));
      await _logExecutionDiagnostic(
        'ROUTINE_RESULT_STEP_${step + 1}',
        '$actionDesc -> ${success ? "success" : "failed"}',
      );

      executionTrace.add({
        'step': step + 1,
        'action': action,
        'params': safeExecParams,
        'reasoning': safeExecReasoning,
        'result': success ? '$actionDesc succeeded' : '$actionDesc failed',
        'status': success ? 'success' : 'failed',
        if (stepDebugPayload != null) 'debug': stepDebugPayload,
        'timestamp': DateTime.now().toIso8601String(),
      });
      inFlightStepDebug = null;
      _recordObservation(
        memoryObservations,
        stepNumber: step + 1,
        action: action,
        params: safeExecParams,
        reasoning: safeExecReasoning,
        result: success ? '$actionDesc succeeded' : '$actionDesc failed',
        success: success,
        screenContent: safeRoutineScreen,
      );

      if (action == 'lock_screen' && success) {
        results.add('Screen locked as requested.');
        await logTerminalHistory('Success', step + 1);
        unawaited(_personaMemory.recordExecution(
          persona: persona,
          aiService: _aiService,
          source: 'routine',
          goalOrQuery: effectiveGoal,
          outcome: 'success',
          finalReply: 'Screen locked.',
          observations: memoryObservations,
        ));
        return 'Screen locked.';
      }

      if (success) {
        results.add('Step ${step + 1}: $actionDesc succeeded ($safeExecReasoning)');
        consecutiveFailures = 0;
        lastFailedAction = '';
        actionFailureCounts[action] = 0;
        executedSteps.add(ActionStep(action: action, params: safeExecParams));
        executedActionHistory.add(
          'Step ${step + 1}: $actionDesc -> succeeded',
        );

        final currentRecipeStep =
            activeRecipe != null && recipeStepIndex < expandedRecipeSteps.length
                ? expandedRecipeSteps[recipeStepIndex].step
                : null;

        if (activeRecipe != null &&
            recipeStepIndex < expandedRecipeSteps.length &&
            _shouldAdvanceRecipeStep(
              currentStep: expandedRecipeSteps[recipeStepIndex].step,
              executedAction: action,
            )) {
          recipeStepIndex++;
          if (recipeStepIndex >= expandedRecipeSteps.length) {
            _report('Routine skill recipe finished all planned steps.');
          }
        }

        // Record message in ledger only when replying in a messaging context (never search fields)
        if (action == 'type_text') {
          final sentText = params['text'] as String? ?? '';
          if (sentText.isNotEmpty &&
              _shouldRecordRoutineLedgerEntry(
                routine: routine,
                auditFields: auditFields,
                params: params,
                currentRecipeStep: currentRecipeStep,
              )) {
            final ledgerPkg = auditFields['package'] != 'unknown'
                ? auditFields['package']!
                : (currentPkg ?? 'unknown');
            final ledgerSender = auditFields['sender']!.isNotEmpty
                ? auditFields['sender']!
                : 'WhatsApp Contact';
            final ledgerSnippet = auditFields['snippet']!.isNotEmpty
                ? auditFields['snippet']!
                : effectiveGoal;
            unawaited(RoutineLedgerService().recordEntry(
              routineId: routine.id,
              targetAppPackage: ledgerPkg,
              senderIdentifier: ledgerSender,
              messageSnippet: ledgerSnippet,
              agentReply: _redactSensitiveText(sentText, sensitiveValues),
              status: 'sent',
            ));
          }
        }
      } else {
        results.add('Step ${step + 1}: $actionDesc failed ($safeExecReasoning)');
        executedActionHistory.add(
          'Step ${step + 1}: $actionDesc -> failed',
        );
        actionFailureCounts[action] = (actionFailureCounts[action] ?? 0) + 1;
        if (action == lastFailedAction) {
          consecutiveFailures++;
        } else {
          consecutiveFailures = 1;
          lastFailedAction = action;
        }

        if (consecutiveFailures >= 5) {
          final stuckMsg =
              'Failed: Routine stopped after $consecutiveFailures consecutive failures.';
          results.add(stuckMsg);
          executionTrace.add({
            'info': stuckMsg,
            'timestamp': DateTime.now().toIso8601String(),
          });
          _report(stuckMsg);
          await logTerminalHistory('Failed', step + 1);
          if (memoryObservations.isNotEmpty) {
            unawaited(_personaMemory.recordExecution(
              persona: persona,
              aiService: _aiService,
              source: 'routine',
              goalOrQuery: effectiveGoal,
              outcome: 'failed',
              finalReply: stuckMsg,
              observations: memoryObservations,
            ));
          }
          return stuckMsg;
        }

        final recovery = await _recoveryEngine.diagnose(action, screenContent);
        _report('Recovering: ${recovery.description}');
        onRoutineProgress?.call(RoutineProgressUpdate(
          step: step + 1,
          maxSteps: maxSteps,
          kind: 'recovery',
          message: 'Recovering: ${recovery.description}',
          action: recovery.action,
          params: recovery.params,
        ));
        await _executeActionCommand(recovery.action, recovery.params);
        results.add(
          'Step ${step + 1} ($actionDesc) failed; recovery (${recovery.action}): ${recovery.description}',
        );
      }
    }

    results.add(
        'Reached maximum step limit ($maxSteps) without fulfilling success criteria.');
    executionTrace.add({
      'info': 'Reached maximum step limit ($maxSteps) without fulfilling success criteria.',
      'timestamp': DateTime.now().toIso8601String(),
    });
    await logTerminalHistory('Timeout', maxSteps, routineOutcome: 'max_steps');
    if (memoryObservations.isNotEmpty) {
      unawaited(_personaMemory.recordExecution(
        persona: persona,
        aiService: _aiService,
        source: 'routine',
        goalOrQuery: effectiveGoal,
        outcome: 'failed',
        finalReply: 'Reached maximum step limit ($maxSteps).',
        observations: memoryObservations,
      ));
    }
    return 'Max steps reached.';
    } finally {
      if (!historyLogged) {
        executionTrace.add({
          'info': _cancelled
              ? 'Routine stopped by user${inStepLoop ? ' during step ${currentStepNumber + 1}' : ''}.'
              : 'Routine ended before reaching completion.',
          if (inFlightStepDebug != null) 'debug': inFlightStepDebug,
          'timestamp': DateTime.now().toIso8601String(),
        });
        await logTerminalHistory(
          _cancelled ? 'Cancelled' : 'Failed',
          currentStepNumber,
        );
        if (_cancelled && memoryObservations.isNotEmpty) {
          unawaited(_personaMemory.recordExecution(
            persona: persona,
            aiService: _aiService,
            source: 'routine',
            goalOrQuery: effectiveGoal,
            outcome: hadHitlTimeout ? 'hitl_timeout' : 'cancelled',
            finalReply: 'Routine stopped by user.',
            observations: memoryObservations,
          ));
        }
      }
    }
  }

  String _buildLoopAndStuckWarning({
    required int consecutiveFailures,
    required int unchangedScreenCount,
    Map<String, int> actionFailureCounts = const {},
  }) {
    final buf = StringBuffer();
    if (consecutiveFailures >= 3) {
      buf.write(
        '\n\nWARNING: You have failed $consecutiveFailures times in a row with the same approach. You MUST try a completely different action. If open_app failed, try press_home and look for the app icon on the home screen instead. If click_text failed, use click_at with coordinates. Do NOT repeat the same failed action.',
      );
    }
    final typeFailCount = actionFailureCounts[SkillActionTypes.typeText] ?? 0;
    if (typeFailCount >= 2) {
      buf.write(
        '\n\nNOTE: type_text has failed $typeFailCount time(s) in this run. Stay on the current screen (do NOT press Back out of a chat/form) and first click/focus the visible message input field using click_text or exact click_at coordinates before calling type_text.',
      );
    }
    String? worstAction;
    int worstFailures = 0;
    actionFailureCounts.forEach((act, count) {
      if (count > worstFailures) {
        worstFailures = count;
        worstAction = act;
      }
    });
    if (worstFailures >= 4 && worstAction != null) {
      buf.write(
        '\n\nWARNING: "$worstAction" has failed $worstFailures times total in this run. Try a different UI path${isHitlEnabled ? ', ask the user with ask_human,' : ''} or return action="done" explaining what is blocked instead of retrying indefinitely.',
      );
    }
    if (unchangedScreenCount >= 3) {
      buf.write(
        '\n\nWARNING: The screen content has not changed across the last $unchangedScreenCount steps. Your previous actions had no visible effect. Choose a different UI element/coordinates, scroll, press_back, or return action="done" if blocked.',
      );
    }
    return buf.toString();
  }

  bool _shouldAdvanceRecipeStep({
    required RecipeStep currentStep,
    required String executedAction,
  }) {
    final hint = currentStep.actionTypeHint;
    final normExec = AgentToolRegistry.normalizeToolName(executedAction);
    final normHint = hint != null ? AgentToolRegistry.normalizeToolName(hint) : null;
    if (executedAction == SkillActionTypes.askHuman ||
        executedAction == SkillActionTypes.notifyUser) {
      return hint == executedAction;
    }
    if (executedAction == 'wait') {
      return hint == SkillActionTypes.wait;
    }
    if (executedAction == 'scroll' ||
        executedAction == 'swipe' ||
        executedAction == 'press_back' ||
        executedAction == 'press_home') {
      return hint == null ||
          hint == executedAction ||
          hint == SkillActionTypes.custom;
    }
    if (executedAction == 'open_app') {
      return hint == null || hint == SkillActionTypes.openApp;
    }
    if (AgentToolRegistry.supportsTool(executedAction)) {
      return hint == null ||
          normHint == normExec ||
          hint == SkillActionTypes.custom;
    }
    return true;
  }

  int _adaptiveStepDelayMs(String lastAction) {
    if (AgentToolRegistry.supportsTool(lastAction)) {
      return (lastAction == 'take_photo' || lastAction == 'record_audio')
          ? 400
          : 250;
    }
    if (lastAction == 'open_app') {
      return 3000;
    } else if (lastAction == 'type_text') {
      return 2000;
    } else if (lastAction == 'click_text' || lastAction == 'click_at') {
      return 1500;
    } else if (lastAction == 'scroll') {
      return 1000;
    }
    return 1200;
  }

  bool _isUiScreenAction(String action) {
    const uiActions = {
      'click_text',
      'click_at',
      'type_text',
      'press_enter',
      'scroll',
      'swipe',
      'press_back',
      'press_home',
      'open_app',
      'lock_screen',
    };
    return uiActions.contains(action);
  }

  Future<AgentToolResult> _executeNativeToolInLoop(
    String action,
    Map<String, dynamic> params, {
    required String taskTitle,
    Stopwatch? runStopwatch,
  }) async {
    final res = await _toolRegistry.executeTool(
      action,
      params,
      originContext: _effectiveOriginContext,
      latestCapturePath: _latestCapturePath,
      confirmAction: (question) async {
        final askOutcome = await _handleAskHumanAction(
          params: {
            'question': question,
            'input_type': 'confirm',
            'include_screenshot': false,
          },
          reasoning: 'Safety confirmation required for $action',
          taskTitle: taskTitle,
          runStopwatch: runStopwatch,
        );
        return askOutcome.success &&
            !askOutcome.cancelled &&
            askOutcome.response.approved != false;
      },
      onDeliverMedia: onDeliverMedia,
    );
    if (res.isDynamic) {
      _usedDynamicTools = true;
    }
    if (res.attachment != null) {
      final att = res.attachment!;
      if (att.path.isNotEmpty) {
        _latestCapturePath = att.path;
      }
      _recordTaskAttachment(att);
    } else if (res.data['path'] != null &&
        res.data['path'].toString().trim().isNotEmpty) {
      _latestCapturePath = res.data['path'].toString().trim();
    }
    return res;
  }

  void _recordTaskAttachment(TaskAttachment att) {
    if (att.path.isNotEmpty) {
      final idx = lastTaskAttachments.indexWhere((a) => a.path == att.path);
      if (idx >= 0) {
        lastTaskAttachments[idx] = att;
        return;
      }
    }
    lastTaskAttachments.add(att);
  }

  Future<String?> _readScreenForTask(String goalQuery) {
    if (!_hasAccessibility) {
      return Future.value(
        'Accessibility Screen Control is currently disabled. UI tapping/screen reading is unavailable; use NATIVE DEVICE, FILE SYSTEM & HARDWARE TOOLS directly or report if UI control is strictly required.',
      );
    }
    return _raceWithCancel(
      _aiService.useScreenCompression
          ? _screenService.getCompressedScreenDescription(goalQuery)
          : _screenService.getScreenDescription(),
    );
  }

  Future<bool> _wakeAndDismissKeyguardIfNeeded({
    bool setShowWhenLockedOnSwipe = false,
    int postSwipeMs = 600,
  }) async {
    await _screenService.wakeScreen();
    await _screenService.dismissKeyguard();
    if (!await _cancellableDelay(const Duration(milliseconds: 400))) {
      return false;
    }
    if (await _screenService.isKeyguardLocked()) {
      if (setShowWhenLockedOnSwipe) {
        await _screenService.setShowWhenLocked(false);
        if (!await _cancellableDelay(const Duration(milliseconds: 400))) {
          return false;
        }
      }
      await _screenService.swipe(540, 1800, 540, 400);
      if (!await _cancellableDelay(Duration(milliseconds: postSwipeMs))) {
        return false;
      }
    }
    return !_cancelled;
  }

  Future<
      ({
        CustomSkill? activeRecipe,
        List<ResolvedRecipeStep> expandedSteps,
      })> _resolveScopedSkillForExecution({
    required String goal,
    required String routingInput,
    required AgentPersona persona,
    required String executionMode,
    required List<dynamic> executionTrace,
    required List<String> results,
    CustomSkill? sandboxSkill,
    Map<String, String>? sandboxParameters,
    void Function(int durationMs)? onLlmDurationMeasured,
  }) async {
    SkillMatchResult? matchedSkillResult;
    SkillRoutingDiagnostic? diagnostic;
    List<CustomSkill> scoped = const [];

    if (sandboxSkill != null) {
      scoped = [sandboxSkill];
      if (sandboxParameters != null && sandboxParameters.isNotEmpty) {
        matchedSkillResult = SkillMatchResult(
          skill: sandboxSkill,
          extractedParameters: Map<String, String>.from(sandboxParameters),
          confidence: 1.0,
          matchSource: 'direct_sandbox',
        );
      } else {
        try {
          final router = SkillRouterService(_aiService);
          matchedSkillResult = await _raceWithCancel(
            AiService.runWithCancellationCheck(
              () => _cancelled,
              () => router
                  .routeTaskWithSkills(
                    routingInput,
                    [sandboxSkill],
                    temperatureOverride: persona.temperatureOverride,
                    onDiagnostic: (d) => diagnostic = d,
                  )
                  .timeout(const Duration(seconds: 25), onTimeout: () => null),
            ),
          );
        } catch (_) {}
        if (_cancelled) {
          return (activeRecipe: null, expandedSteps: const <ResolvedRecipeStep>[]);
        }
        matchedSkillResult ??= SkillMatchResult(
          skill: sandboxSkill,
          extractedParameters: const {},
          confidence: 1.0,
          matchSource: 'direct_sandbox',
        );
      }
    } else {
      scoped = CustomSkillService().getSkillsByIds(
        persona.assignedSkillIds,
        includeDisabled: false,
        includeDrafts: false,
      );
      if (scoped.isNotEmpty) {
        try {
          final router = SkillRouterService(_aiService);
          matchedSkillResult = await _raceWithCancel(
            AiService.runWithCancellationCheck(
              () => _cancelled,
              () => router
                  .routeTaskWithSkills(
                    routingInput,
                    scoped,
                    temperatureOverride: persona.temperatureOverride,
                    onDiagnostic: (d) => diagnostic = d,
                  )
                  .timeout(const Duration(seconds: 25), onTimeout: () => null),
            ),
          );
        } catch (e) {
          developer.log('Skill routing check skipped: $e', name: 'PrivateAgent');
        }
        if (_cancelled) {
          return (activeRecipe: null, expandedSteps: const <ResolvedRecipeStep>[]);
        }
      } else {
        diagnostic = const SkillRoutingDiagnostic(
          offeredSkillIds: [],
          offeredSkillNames: [],
          rejectionReason: 'No enabled non-draft skills assigned to persona.',
        );
      }
    }

    final CustomSkill? activeRecipe = matchedSkillResult?.skill;
    final List<ResolvedRecipeStep> expandedRecipeSteps = activeRecipe != null
        ? CustomSkillService()
            .resolveExpandedSteps(
              activeRecipe,
              parameters: matchedSkillResult?.extractedParameters ?? const {},
            )
            .steps
        : const [];

    if (activeRecipe != null && expandedRecipeSteps.isNotEmpty) {
      results.add('Matched Custom Skill: ${activeRecipe.name}');
      executionTrace.add({
        'info':
            'Matched Custom Skill: ${activeRecipe.name} (${matchedSkillResult!.matchSource}, ${expandedRecipeSteps.length} steps)',
        'execution_mode': executionMode,
        'matched_skill_id': activeRecipe.id,
        'matched_skill_name': activeRecipe.name,
        'match_source': matchedSkillResult.matchSource,
        'skill_confidence': matchedSkillResult.confidence,
        if (matchedSkillResult.extractedParameters.isNotEmpty)
          'extracted_parameters': matchedSkillResult.extractedParameters,
        'recipe_step_count': expandedRecipeSteps.length,
        'scoped_skill_count': scoped.length,
        'persona_id': persona.id,
        'persona_name': persona.name,
        if (_aiService.enableVerbosePromptTrace && diagnostic != null)
          'debug': diagnostic!.toDebugMap(),
        'timestamp': DateTime.now().toIso8601String(),
      });
    } else {
      executionTrace.add({
        'info': scoped.isEmpty
            ? 'Active Persona: ${persona.name} (0 scoped skills assigned)'
            : 'Active Persona: ${persona.name} — no scoped skill matched (${scoped.length} checked)',
        'execution_mode': executionMode,
        'skill_match_status': scoped.isEmpty ? 'no_scoped_skills' : 'none',
        'scoped_skill_count': scoped.length,
        'scoped_skills': scoped.map((s) => s.name).toList(),
        'persona_id': persona.id,
        'persona_name': persona.name,
        if (_aiService.enableVerbosePromptTrace && diagnostic != null)
          'debug': diagnostic!.toDebugMap(),
        'timestamp': DateTime.now().toIso8601String(),
      });
    }

    if (diagnostic?.llmDurationMs != null) {
      onLlmDurationMeasured?.call(diagnostic!.llmDurationMs!);
    }

    return (activeRecipe: activeRecipe, expandedSteps: expandedRecipeSteps);
  }

  Future<bool> _confirmRecipeStepIfNeeded({
    required List<ResolvedRecipeStep> expandedRecipeSteps,
    required int recipeStepIndex,
    required Set<int> confirmedRecipeSteps,
  }) async {
    if (recipeStepIndex >= expandedRecipeSteps.length) return true;
    final resolvedStep = expandedRecipeSteps[recipeStepIndex];
    final currentRecipeStep = resolvedStep.step;
    if (!currentRecipeStep.requiresConfirmation ||
        (onHumanInputRequired == null && onConfirmationRequired == null) ||
        !confirmedRecipeSteps.add(recipeStepIndex)) {
      return true;
    }
    final instruction =
        resolvedStep.applyParameters(currentRecipeStep.instruction);
    final confirmPrompt = currentRecipeStep.confirmationMessage != null
        ? resolvedStep.applyParameters(currentRecipeStep.confirmationMessage!)
        : 'The agent is ready to execute: "$instruction". Proceed?';
    _report('Waiting for confirmation: $confirmPrompt');
    if (onHumanInputRequired != null) {
      final request = HumanInputRequest(
        question: confirmPrompt,
        inputType: HumanInputType.confirm,
        timeout: HitlSettingsService().timeoutDuration,
        originChannel: hitlChannelLabel?.toLowerCase().replaceAll('-', '_'),
      );
      final waiter = onSuspendForHumanInput;
      final response = await _raceWithCancel<HumanInputResponse>(
        waiter != null
            ? waiter(request, () => onHumanInputRequired!(request))
            : onHumanInputRequired!(request),
      );
      return response != null &&
          response.answered &&
          response.approved == true &&
          !_cancelled;
    }
    final confirmed = await _raceWithCancel(
      onConfirmationRequired!(confirmPrompt),
    );
    return confirmed == true && !_cancelled;
  }

  bool _shouldRecordRoutineLedgerEntry({
    required AutonomousRoutine routine,
    required Map<String, String> auditFields,
    required Map<String, dynamic> params,
    RecipeStep? currentRecipeStep,
  }) {
    final fieldHint = (params['field_hint'] as String? ?? '').toLowerCase();
    final stepText =
        '${currentRecipeStep?.instruction ?? ''} ${currentRecipeStep?.expectedElementHint ?? ''}'
            .toLowerCase();
    if (fieldHint.contains('search') || stepText.contains('search')) {
      return false;
    }
    if (auditFields['sender']!.isNotEmpty) {
      return true;
    }
    final corpus =
        '${routine.name} ${routine.description} ${routine.goalPrompt}'
            .toLowerCase();
    return corpus.contains('whatsapp') ||
        corpus.contains('unread') ||
        corpus.contains('reply') ||
        corpus.contains('respond') ||
        corpus.contains('message') ||
        corpus.contains('sms') ||
        corpus.contains('chat');
  }

  Map<String, dynamic> _buildStepDebugPayload({
    required String executionMode,
    required AgentPersona persona,
    required CustomSkill? matchedSkill,
    required int recipeStepIndex,
    required bool hasPersonaModifier,
    required bool hasMemoryBlock,
    required String recipeDirective,
    bool hasTriggerBlock = false,
    bool hasLedgerBlock = false,
    required bool hasHistoryBlock,
    bool hasHitlTools = false,
    required String screenContent,
    required String prompt,
    required String rawResponse,
    required int tokens,
    int? llmDurationMs,
  }) {
    final injectedSections = <String>[
      if (hasTriggerBlock) 'trigger_event',
      if (hasPersonaModifier) 'persona',
      if (hasMemoryBlock) 'persona_memory',
      if (recipeDirective.trim().isNotEmpty) 'skill_recipe',
      if (hasLedgerBlock) 'routine_ledger',
      if (hasHistoryBlock) 'action_history',
      if (hasHitlTools) 'hitl',
    ];
    return {
      'execution_mode': executionMode,
      'persona_id': persona.id,
      'persona_name': persona.name,
      if (matchedSkill != null) 'matched_skill_id': matchedSkill.id,
      if (matchedSkill != null) 'matched_skill_name': matchedSkill.name,
      if (matchedSkill != null) 'recipe_step_index': recipeStepIndex,
      'screen_compression': _aiService.useScreenCompression,
      'injected_sections': injectedSections,
      if (recipeDirective.trim().isNotEmpty)
        'recipe_directive': _capTraceText(recipeDirective.trim(), maxChars: 8000),
      'screen_dump': _capTraceText(screenContent, maxChars: 16000),
      'prompt': _capTraceText(prompt, maxChars: 20000),
      'raw_response': _capTraceText(rawResponse, maxChars: 8000),
      'tokens': tokens,
      if (llmDurationMs != null) 'llm_duration_ms': llmDurationMs,
    };
  }

  static String _capTraceText(String value, {int maxChars = 16000}) {
    if (value.length <= maxChars) return value;
    return '${value.substring(0, maxChars)}\n...[truncated ${value.length - maxChars} chars]';
  }

  Future<void> _logExecutionDiagnostic(String tag, String message) async {
    developer.log('=== $tag ===\n$message', name: 'PrivateAgent');
    if (_aiService.enableVerbosePromptTrace) {
      await ScreenAutomationService.logToNative(
        '[$tag] ${_capTraceText(message, maxChars: 2000)}',
      );
    }
  }

  Future<bool> _executeActionCommand(
    String action,
    Map<String, dynamic> params,
  ) async {
    switch (action) {
      case 'click_text':
        final text = params['text'] as String? ?? '';
        return await _screenService.clickByText(text);

      case 'click_at':
        final x = (params['x'] as num?)?.toDouble() ?? 0;
        final y = (params['y'] as num?)?.toDouble() ?? 0;
        return await _screenService.clickAt(x, y);

      case 'type_text':
        final text = params['text'] as String? ?? '';
        final hint = params['field_hint'] as String?;
        return await _screenService.typeText(text, fieldHint: hint);

      case 'press_enter':
        return await _submitKeyboardAction();

      case 'swipe':
        final startX = (params['startX'] as num?)?.toDouble() ?? 540;
        final startY = (params['startY'] as num?)?.toDouble() ?? 2000;
        final endX = (params['endX'] as num?)?.toDouble() ?? 540;
        final endY = (params['endY'] as num?)?.toDouble() ?? 500;
        return await _performSwipe(startX, startY, endX, endY);

      case 'scroll':
        final direction = params['direction'] as String? ?? 'down';
        return await _performScroll(direction);

      case 'press_back':
        return await _screenService.pressBack();

      case 'press_home':
        return await _screenService.pressHome();

      case 'open_app':
        final appName = params['app_name'] as String? ?? '';
        final res = await _appLauncher.openApp(appName);
        return res.startsWith('Opened');

      case 'lock_screen':
        await _screenService.setTaskKeepAwake(false, owner: 'routine_executor');
        await _screenService.setKeepScreenOn(false);
        await _screenService.stopExecutionMode(returnToListener: true);
        await Future.delayed(const Duration(milliseconds: 150));
        return await _screenService.lockScreen();

      case 'wait':
        await _cancellableDelay(const Duration(seconds: 1));
        return true;

      default:
        return false;
    }
  }

  String _formatActionDescription(String action, Map<String, dynamic> params) {
    switch (action) {
      case 'click_text':
        return 'Click "${params['text'] ?? ''}"';
      case 'click_at':
        return 'Click at (${params['x']}, ${params['y']})';
      case 'type_text':
        return 'Type "${params['text'] ?? ''}"';
      case 'press_enter':
        return 'Press Enter';
      case 'scroll':
        return 'Scroll ${params['direction'] ?? 'down'}';
      case 'swipe':
        return 'Swipe (${params['startX']}, ${params['startY']}) -> (${params['endX']}, ${params['endY']})';
      case 'open_app':
        return 'Open app "${params['app_name'] ?? ''}"';
      case 'lock_screen':
        return 'Lock Screen';
      case 'press_back':
        return 'Press Back';
      case 'press_home':
        return 'Press Home';
      case 'wait':
        return 'Wait';
      case 'done':
        return 'Done';
      case SkillActionTypes.notifyUser:
        return 'Notify "${params['message'] ?? ''}"';
      case SkillActionTypes.askHuman:
        return 'Ask human "${params['question'] ?? ''}"';
      default:
        return '$action $params';
    }
  }

  String _buildLedgerContextBlock(String routineId) {
    final entries = RoutineLedgerService().getRecentEntries(
      routineId: routineId,
      limit: 10,
    );
    if (entries.isEmpty) return '';
    final buffer = StringBuffer();
    buffer.writeln('\nRECENTLY REPLIED CONTACTS (DO NOT SEND DUPLICATES):');
    for (final entry in entries) {
      buffer.writeln(
          '- ${entry.senderIdentifier}: "${entry.messageSnippet}" -> Replied: "${entry.agentReply}" [${entry.status}]');
    }
    return buffer.toString();
  }

  Map<String, dynamic> _redactParams(
    Map<String, dynamic> params,
    List<String> secrets,
  ) {
    if (secrets.isEmpty || params.isEmpty) return params;
    final copy = Map<String, dynamic>.from(params);
    for (final key in copy.keys.toList()) {
      final val = copy[key];
      if (val is String) {
        copy[key] = _redactSensitiveText(val, secrets);
      }
    }
    return copy;
  }

  Future<_HitlNotifyOutcome> _handleNotifyUserAction({
    required Map<String, dynamic> params,
    required String reasoning,
    required String taskTitle,
  }) async {
    final msg = (params['message'] ?? params['text'] ?? reasoning)
        .toString()
        .trim();
    if (msg.isEmpty) {
      return const _HitlNotifyOutcome(
        success: false,
        message: '',
        resultText: 'notify_user requires a non-empty message.',
      );
    }
    final notifyHandler = onNotifyHuman;
    if (notifyHandler == null) {
      return _HitlNotifyOutcome(
        success: false,
        message: msg,
        resultText:
            'Human notification channel is not available for this run; continuing.',
      );
    }

    final includeScreenshot = params['include_screenshot'] == true;
    String? screenshotBase64;
    if (includeScreenshot && HitlSettingsService().allowScreenshots) {
      try {
        screenshotBase64 = await _screenService.takeScreenshot();
      } catch (_) {}
    }
    _report('Notifying user: $msg');
    final ok = await _raceWithCancel<bool>(
          notifyHandler(
            HumanNotificationRequest(
              message: msg,
              includeScreenshot: includeScreenshot,
              screenshotBase64: screenshotBase64,
              taskTitle: taskTitle,
            ),
          ),
        ) ??
        false;
    return _HitlNotifyOutcome(
      success: ok,
      message: msg,
      resultText: ok
          ? 'Notified user: "$msg"'
          : 'Failed to deliver notification to user; continuing.',
    );
  }

  Future<_HitlAskOutcome> _handleAskHumanAction({
    required Map<String, dynamic> params,
    required String reasoning,
    required String taskTitle,
    Stopwatch? runStopwatch,
  }) async {
    final question =
        (params['question'] ?? params['prompt'] ?? params['message'] ?? reasoning)
            .toString()
            .trim();
    final inputType = HumanInputType.fromName(params['input_type']);
    final rawOptions = params['options'];
    final options = rawOptions is List
        ? rawOptions
              .map((o) => o.toString().trim())
              .where((o) => o.isNotEmpty)
              .take(6)
              .toList()
        : const <String>[];
    final includeScreenshot = params['include_screenshot'] == true;
    final sensitive = params['sensitive'] == true;

    final inputHandler = onHumanInputRequired;
    if (inputHandler == null &&
        !(inputType == HumanInputType.confirm &&
            onConfirmationRequired != null)) {
      return _HitlAskOutcome(
        success: false,
        cancelled: false,
        timedOut: false,
        response: HumanInputResponse.cancelled(
          channel: hitlChannelLabel?.toLowerCase().replaceAll('-', '_'),
        ),
        modelResultText:
            'Human-in-the-loop channel is unavailable for this run; proceed autonomously without blocking.',
        safeResultText: 'HITL channel unavailable; skipped ask_human.',
      );
    }

    String? screenshotBase64;
    if (includeScreenshot && HitlSettingsService().allowScreenshots) {
      try {
        screenshotBase64 = await _screenService.takeScreenshot();
      } catch (_) {}
    }

    final request = HumanInputRequest(
      question: question.isEmpty ? 'Please confirm how to proceed.' : question,
      inputType: inputType,
      options: options,
      includeScreenshot: includeScreenshot,
      sensitive: sensitive,
      timeout: HitlSettingsService().timeoutDuration,
      screenshotBase64: screenshotBase64,
      taskTitle: taskTitle,
      originChannel: hitlChannelLabel?.toLowerCase().replaceAll('-', '_'),
    );

    _report(
      'Waiting for human input (${hitlChannelLabel ?? 'HITL'}): ${request.question}',
    );
    final wasStopwatchRunning = runStopwatch?.isRunning ?? false;
    if (wasStopwatchRunning) {
      runStopwatch!.stop();
    }

    late final HumanInputResponse response;
    try {
      if (inputHandler != null) {
        final waiter = onSuspendForHumanInput;
        response = await _raceWithCancel<HumanInputResponse>(
              waiter != null
                  ? waiter(request, () => inputHandler(request))
                  : inputHandler(request),
            ) ??
            HumanInputResponse.cancelled(channel: request.originChannel);
      } else {
        final legacyApproved = await _raceWithCancel<bool>(
          onConfirmationRequired!(request.question),
        );
        if (legacyApproved == null || _cancelled) {
          response = HumanInputResponse.cancelled(channel: request.originChannel);
        } else {
          response = HumanInputResponse.approvedChoice(
            approved: legacyApproved,
            channel: request.originChannel,
          );
        }
      }
    } finally {
      if (wasStopwatchRunning && !_cancelled) {
        runStopwatch!.start();
      }
    }

    final waitDesc = _formatWaitDurationForPrompt(response.waitDurationMs);
    final waitNote = waitDesc.isNotEmpty
        ? ' [Resumed after waiting $waitDesc]'
        : '';
    final modelResult =
        '${response.toPromptResult(redactSensitive: false)}$waitNote';
    final safeResult =
        '${response.toPromptResult(redactSensitive: sensitive)}$waitNote';
    final rawSecret = (sensitive &&
            response.answered &&
            (response.value?.trim().isNotEmpty ?? false))
        ? response.value!.trim()
        : null;

    return _HitlAskOutcome(
      success: response.answered &&
          (inputType != HumanInputType.confirm || response.approved != false),
      cancelled: response.cancelled || _cancelled,
      timedOut: response.timedOut,
      response: response,
      modelResultText: modelResult,
      safeResultText: safeResult,
      rawSecret: rawSecret,
    );
  }
}

class _HitlNotifyOutcome {
  final bool success;
  final String message;
  final String resultText;

  const _HitlNotifyOutcome({
    required this.success,
    required this.message,
    required this.resultText,
  });
}

class _HitlAskOutcome {
  final bool success;
  final bool cancelled;
  final bool timedOut;
  final HumanInputResponse response;
  final String modelResultText;
  final String safeResultText;
  final String? rawSecret;

  const _HitlAskOutcome({
    required this.success,
    required this.cancelled,
    required this.timedOut,
    required this.response,
    required this.modelResultText,
    required this.safeResultText,
    this.rawSecret,
  });
}
