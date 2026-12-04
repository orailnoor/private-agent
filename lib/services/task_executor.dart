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
import '../models/routine_trigger.dart';
import 'persona_service.dart';
import 'persona_memory_service.dart';
import 'routine_ledger_service.dart';
import 'custom_skill_service.dart';
import 'trigger_registry.dart';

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

  /// Callback to request user confirmation at sensitive checkpoints
  final Future<bool> Function(String prompt)? onConfirmationRequired;

  /// Set to true to cancel the running task
  bool _cancelled = false;
  Completer<void>? _cancelCompleter;

  TaskExecutor({
    required AiService aiService,
    required ScreenAutomationService screenService,
    required AppLauncherService appLauncher,
    required ShizukuService shizukuService,
    PersonaMemoryService? personaMemoryService,
    this.onProgress,
    this.onConfirmationRequired,
  }) : _aiService = aiService,
       _screenService = screenService,
       _appLauncher = appLauncher,
       _shizukuService = shizukuService,
       _personaMemory = personaMemoryService ?? PersonaMemoryService();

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

    await ScreenAutomationService.logToNative(
      "[TaskExecutor] Checking if accessibility service is running...",
    );
    final isRunning = await _screenService.isServiceRunning();
    await ScreenAutomationService.logToNative(
      "[TaskExecutor] Accessibility service isRunning = $isRunning",
    );
    if (!isRunning) {
      await ScreenAutomationService.logToNative(
        "[TaskExecutor] Accessibility service not running, returning early.",
      );
      return 'Accessibility service is not enabled. Go to Settings \u2192 Accessibility \u2192 PrivateAgent Screen Control and enable it.';
    }

    final results = <String>[];
    final executionTrace = <dynamic>[];
    final List<Map<String, dynamic>> memoryObservations = [];
    results.add('Starting task: $userGoal');
    executionTrace.add({
      'info': 'Starting task: $userGoal',
      'timestamp': DateTime.now().toIso8601String(),
    });
    _report('Starting task: $userGoal');

    // Wake and dismiss keyguard if device is currently locked or asleep
    final isInteractiveInitially = await _screenService.isScreenInteractive();
    final isLockedInitially = await _screenService.isKeyguardLocked();
    if (!isInteractiveInitially || isLockedInitially) {
      _report('Device is asleep/locked. Waking and requesting keyguard dismissal...');
      await _screenService.wakeScreen();
      await _screenService.dismissKeyguard();
      if (!await _cancellableDelay(const Duration(milliseconds: 400))) {
        return 'Task cancelled.';
      }
      if (await _screenService.isKeyguardLocked()) {
        await _screenService.setShowWhenLocked(false);
        if (!await _cancellableDelay(const Duration(milliseconds: 400))) {
          return 'Task cancelled.';
        }
        await _screenService.swipe(540, 1800, 540, 400);
        if (!await _cancellableDelay(const Duration(milliseconds: 600))) {
          return 'Task cancelled.';
        }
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
        await TaskHistoryLogger.logTask(
          userGoal,
          'Success',
          0,
          savedSkill.steps.length,
          executionTrace.isNotEmpty ? executionTrace : results,
        );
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
    SkillMatchResult? matchedSkillResult;
    if (sandboxSkill != null) {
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
            router
                .routeTaskWithSkills(
                  userGoal,
                  [sandboxSkill],
                  temperatureOverride: effectivePersona.temperatureOverride,
                )
                .timeout(const Duration(seconds: 25), onTimeout: () => null),
          );
        } catch (_) {}
        if (_cancelled) return 'Task cancelled.';
        matchedSkillResult ??= SkillMatchResult(
          skill: sandboxSkill,
          extractedParameters: const {},
          confidence: 1.0,
          matchSource: 'direct_sandbox',
        );
      }
    } else {
      try {
        final router = SkillRouterService(_aiService);
        final scoped = CustomSkillService().getSkillsByIds(
          effectivePersona.assignedSkillIds,
          includeDisabled: false,
          includeDrafts: false,
        );
        matchedSkillResult = await _raceWithCancel(
          router
              .routeTaskWithSkills(
                userGoal,
                scoped,
                temperatureOverride: effectivePersona.temperatureOverride,
              )
              .timeout(const Duration(seconds: 25), onTimeout: () => null),
        );
      } catch (e) {
        developer.log('Skill routing check skipped: $e', name: 'PrivateAgent');
      }
      if (_cancelled) return 'Task cancelled.';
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
    int recipeStepIndex = 0;
    final Set<int> confirmedRecipeSteps = {};
    final List<String> executedActionHistory = [];

    if (activeRecipe != null && expandedRecipeSteps.isNotEmpty) {
      results.add('Matched Custom Skill: ${activeRecipe.name}');
      executionTrace.add({
        'info': 'Matched Custom Skill: ${activeRecipe.name}',
        'matched_skill_id': activeRecipe.id,
        'matched_skill_name': activeRecipe.name,
        'persona_id': effectivePersona.id,
        'timestamp': DateTime.now().toIso8601String(),
      });
      _report(
        'Executing Skill Recipe: "${activeRecipe.name}" (${expandedRecipeSteps.length} steps)...',
      );
    } else {
      executionTrace.add({
        'info': 'Active Persona: ${effectivePersona.name}',
        'persona_id': effectivePersona.id,
        'timestamp': DateTime.now().toIso8601String(),
      });
    }

    // Smart pre-launch shortcuts: execute common sequences without LLM
    // Skipped when executing a Custom Skill recipe or sandbox run so recipe steps stay aligned.
    final shortcut = (activeRecipe == null && !isSandboxMode)
        ? _getNavigationShortcut(userGoal)
        : null;
    String lastAction = '';
    int sameActionCount = 0;
    int consecutiveFailures = 0;
    String lastFailedAction = '';
    int totalTokens = 0;
    final List<ActionStep> executedSteps = [];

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
        await TaskHistoryLogger.logTask(
          userGoal,
          'Cancelled',
          totalTokens,
          0,
          executionTrace.isNotEmpty ? executionTrace : results,
        );
        await _screenService.showToast('Task Cancelled');
        return 'Task cancelled.';
      }
    }

    // Ensure we are NOT still sitting inside PrivateAgent app before entering
    // the screen-reading loop (AgentAccessibilityService filters our own window).
    final currentPkgAfterShortcut = await _screenService.getCurrentPackage();
    if (currentPkgAfterShortcut == 'com.orailnoor.privateagent' ||
        currentPkgAfterShortcut == 'com.orailnoor.privateagent.beta') {
      _report('Moving to background...');
      await _screenService.pressHome();
      if (!await _cancellableDelay(const Duration(milliseconds: 1500))) {
        _report('Task cancelled.');
        await TaskHistoryLogger.logTask(
          userGoal,
          'Cancelled',
          totalTokens,
          0,
          executionTrace.isNotEmpty ? executionTrace : results,
        );
        await _screenService.showToast('Task Cancelled');
        return 'Task cancelled.';
      }
    }

    for (int step = 0; step < _aiService.maxSteps; step++) {
      // Check for cancellation
      if (_cancelled) {
        results.add('Task cancelled by user.');
        _report('Task cancelled.');
        await _notificationService.showTaskCompleteNotification(
          'Task Cancelled',
          'Task was stopped by the user.',
        );
        await TaskHistoryLogger.logTask(
          userGoal,
          'Cancelled',
          totalTokens,
          step,
          executionTrace.isNotEmpty ? executionTrace : results,
        );
        await _screenService.showToast('Task Cancelled');
        return 'Task cancelled.';
      }

      // Verify screen is still active & unlocked mid-execution
      final isInteractive = await _screenService.isScreenInteractive();
      final isLocked = await _screenService.isKeyguardLocked();
      if (!isInteractive || isLocked) {
        _report('Screen sleep/lock detected mid-execution. Restoring screen...');
        await _screenService.wakeScreen();
        await _screenService.dismissKeyguard();
        if (!await _cancellableDelay(const Duration(milliseconds: 400))) {
          return 'Task cancelled.';
        }
        if (await _screenService.isKeyguardLocked()) {
          await _screenService.swipe(540, 1800, 540, 400);
          if (!await _cancellableDelay(const Duration(milliseconds: 600))) {
            return 'Task cancelled.';
          }
        }
      }

      // Adaptive delay: give Android apps time to transition screens, load data, or open keyboards
      int delay = 1200; // Default 1.2s delay for most actions
      if (lastAction == 'open_app') {
        delay = 3000; // Apps need ~3 seconds to fully cold-start and render
      } else if (lastAction == 'type_text') {
        delay =
            2000; // Typing involves keyboards and often triggers heavy network requests (search)
      } else if (lastAction == 'click_text' || lastAction == 'click_at') {
        delay = 1500; // Clicking usually triggers a screen transition
      } else if (lastAction == 'scroll') {
        delay = 1000; // Scrolling is relatively fast
      }
      if (!await _cancellableDelay(Duration(milliseconds: delay))) {
        results.add('Task cancelled by user.');
        _report('Task cancelled.');
        await TaskHistoryLogger.logTask(
          userGoal,
          'Cancelled',
          totalTokens,
          step,
          executionTrace.isNotEmpty ? executionTrace : results,
        );
        await _screenService.showToast('Task Cancelled');
        return 'Task cancelled.';
      }

      // 1. Read the current screen text (cancellable)
      final screenContent = await _raceWithCancel(
        _aiService.useScreenCompression
            ? _screenService.getCompressedScreenDescription(userGoal)
            : _screenService.getScreenDescription(),
      );
      if (screenContent == null || _cancelled) {
        return 'Task cancelled.';
      }
      developer.log(
        '=== SCREEN DUMP (Step ${step + 1}) ===\n$screenContent',
        name: 'PrivateAgent',
      );

      // Determine executed history & previous result string
      final historyBlock = executedActionHistory.isNotEmpty
          ? '\nEXECUTED ACTIONS SO FAR:\n${executedActionHistory.skip(executedActionHistory.length > 6 ? executedActionHistory.length - 6 : 0).join('\n')}\n'
          : '';
      final prevResultStr = step > 0 && results.isNotEmpty
          ? '\nPREVIOUS ACTION RESULT: ${results.last}\n'
          : '';

      // Build failure hint if agent is stuck in a loop
      String failureHint = '';
      if (consecutiveFailures >= 3) {
        failureHint =
            '\n\nWARNING: You have failed $consecutiveFailures times in a row with the same approach. You MUST try a completely different action. If open_app failed, try press_home and look for the app icon on the home screen instead. If click_text failed, use click_at with coordinates. Do NOT repeat the same failed action.';
      }

      // Check recipe step and confirmation checkpoint
      String recipeDirective = '';
      if (activeRecipe != null && expandedRecipeSteps.isNotEmpty) {
        if (recipeStepIndex < expandedRecipeSteps.length) {
          final resolvedStep = expandedRecipeSteps[recipeStepIndex];
          final currentRecipeStep = resolvedStep.step;
          final instruction =
              resolvedStep.applyParameters(currentRecipeStep.instruction);

          // Prompt confirmation checkpoint at most once per step and race against cancel
          if (currentRecipeStep.requiresConfirmation &&
              onConfirmationRequired != null &&
              confirmedRecipeSteps.add(recipeStepIndex)) {
            final confirmPrompt = currentRecipeStep.confirmationMessage != null
                ? resolvedStep.applyParameters(currentRecipeStep.confirmationMessage!)
                : 'The agent is ready to execute: "$instruction". Proceed?';
            _report('Waiting for confirmation: $confirmPrompt');
            final confirmed = await _raceWithCancel(
              onConfirmationRequired!(confirmPrompt),
            );
            if (confirmed != true || _cancelled) {
              results.add('Task cancelled by user at confirmation checkpoint.');
              _report('Task cancelled by user.');
              await _screenService.showToast('Task Cancelled');
              return 'Task cancelled at confirmation checkpoint.';
            }
          }
        }

        recipeDirective = _buildRecipeDirective(
          activeRecipe: activeRecipe,
          expandedRecipeSteps: expandedRecipeSteps,
          recipeStepIndex: recipeStepIndex,
        );
      }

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

      developer.log('=== AI PROMPT ===\n$prompt', name: 'PrivateAgent');

      // 3. Get AI response — races against cancel signal so Stop works immediately
      String response;
      try {
        _cancelCompleter ??= Completer<void>();
        if (_cancelled) {
          results.add('Task cancelled by user.');
          _report('Task cancelled.');
          await _screenService.showToast('Task Cancelled');
          return 'Task cancelled.';
        }
        final aiFuture = _aiService.sendTaskMessage(
          _taskSystemPrompt,
          prompt,
          temperatureOverride: effectivePersona.temperatureOverride,
        );

        // Race: whichever finishes first wins
        final result = await Future.any([
          aiFuture.then((r) => r),
          _cancelCompleter!.future.then((_) => null),
        ]);

        if (result == null || _cancelled) {
          results.add('Task cancelled by user.');
          _report('Task cancelled.');
          await _notificationService.showTaskCompleteNotification(
            'Task Cancelled',
            'Task was stopped by the user.',
          );
          await TaskHistoryLogger.logTask(
            userGoal,
            'Cancelled',
            totalTokens,
            step,
            executionTrace.isNotEmpty ? executionTrace : results,
          );
          await _screenService.showToast('Task Cancelled');
          return 'Task cancelled.';
        }

        final aiResponse = result as AiResponse;
        response = aiResponse.content;
        totalTokens += aiResponse.totalTokens;

        developer.log(
          '=== RAW AI RESPONSE ===\n$response',
          name: 'PrivateAgent',
        );
      } catch (e) {
        if (_cancelled) {
          results.add('Task cancelled by user.');
          _report('Task cancelled.');
          await _notificationService.showTaskCompleteNotification(
            'Task Cancelled',
            'Task was stopped by the user.',
          );
          await TaskHistoryLogger.logTask(
            userGoal,
            'Cancelled',
            totalTokens,
            step,
            executionTrace.isNotEmpty ? executionTrace : results,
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
        await TaskHistoryLogger.logTask(
          userGoal,
          'Failed',
          totalTokens,
          step,
          executionTrace.isNotEmpty ? executionTrace : results,
        );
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
        await TaskHistoryLogger.logTask(
          userGoal,
          'Cancelled',
          totalTokens,
          step,
          executionTrace.isNotEmpty ? executionTrace : results,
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
        try {
          final retryResponse = await _raceWithCancel(
            _aiService.sendTaskMessage(
              _taskSystemPrompt,
              prompt,
              temperatureOverride: effectivePersona.temperatureOverride,
            ),
          );
          if (retryResponse == null || _cancelled) {
            return 'Task cancelled.';
          }
          totalTokens += retryResponse.totalTokens;
          developer.log(
            '=== RETRY AI RESPONSE ===\n${retryResponse.content}',
            name: 'PrivateAgent',
          );

          String jsonStr = _extractJson(retryResponse.content);
          actionJson = jsonDecode(jsonStr) as Map<String, dynamic>;
          parsedJsonStr = jsonStr;
        } catch (e) {
          if (_cancelled) return 'Task cancelled.';
          results.add('Step ${step + 1}: Error after retry: $e');

          String debugInfo = 'Error: $e';
          _report('AI Error: $debugInfo\n\nRaw output:\n${response}');

          await _notificationService.showTaskCompleteNotification(
            'Task Error',
            'AI formatting error.',
          );
          await TaskHistoryLogger.logTask(
            userGoal,
            'Failed',
            totalTokens,
            step,
            executionTrace.isNotEmpty ? executionTrace : results,
          );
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

      sameActionCount = action == lastAction ? sameActionCount + 1 : 1;
      final repeatLimit = action == 'press_enter'
          ? 2
          : (action == 'scroll' || action == 'swipe' ? 3 : 1000);
      if (sameActionCount > repeatLimit) {
        final blockedResult =
            'Blocked repeated $action action. Use a different action on the visible screen.';
        results.add(blockedResult);
        _report(blockedResult);
        consecutiveFailures = 3;
        lastFailedAction = action;
        lastAction = action;
        continue;
      }
      lastAction = action; // Track for adaptive delay

      // 5. Execute the action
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
              'timestamp': DateTime.now().toIso8601String(),
            });
            results.add('Step ${step + 1}: $actionResult ($reasoning)');
            await TaskHistoryLogger.logTask(
              userGoal,
              'Success',
              totalTokens,
              step + 1,
              executionTrace.isNotEmpty ? executionTrace : results,
            );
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
          final doneSummary = isDuplicatePostRecipeSend && activeRecipe != null
              ? 'Completed "${activeRecipe.name}".'
              : resolvedCompletionText;
          results.add('Task complete: $doneSummary');
          _report('Task complete: $doneSummary');
          await _notificationService.showTaskCompleteNotification(
            'Task Completed',
            doneSummary,
          );
          executionTrace.add({
            'step': step + 1,
            'action': 'done',
            'params': params,
            'reasoning': reasoning,
            'result': doneSummary,
            'status': 'success',
            'timestamp': DateTime.now().toIso8601String(),
          });
          await TaskHistoryLogger.logTask(
            userGoal,
            'Success',
            totalTokens,
            step + 1,
            executionTrace.isNotEmpty ? executionTrace : results,
          );
          _recordObservation(
            memoryObservations,
            stepNumber: step + 1,
            action: action,
            params: params,
            reasoning: reasoning,
            result: doneSummary,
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
              finalReply: doneSummary,
              observations: memoryObservations,
            ));
          }
          await _screenService.showToast('Task completed');
          return doneSummary;

        default:
          actionResult = 'Unknown action: $action';
      }

      developer.log(
        '=== NATIVE EXECUTION RESULT ===\n$actionResult',
        name: 'PrivateAgent',
      );

      // Track consecutive failures to detect stuck loops
      if (!success) {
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
          await TaskHistoryLogger.logTask(
            userGoal,
            'Failed',
            totalTokens,
            step,
            executionTrace.isNotEmpty ? executionTrace : results,
          );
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

        results.add('Recovery step: ${recovery.description}');
        continue;
      } else {
        consecutiveFailures = 0;
        lastFailedAction = '';
        executedSteps.add(ActionStep(action: action, params: params));
        executedActionHistory.add(
          'Step ${step + 1}: ${_formatActionDescription(action, params)} -> $actionResult',
        );

        if (activeRecipe != null && recipeStepIndex < expandedRecipeSteps.length) {
          recipeStepIndex++;
          if (recipeStepIndex >= expandedRecipeSteps.length) {
            _report('Skill recipe finished all planned steps.');
          }
        }
      }

      results.add('Step ${step + 1}: $actionResult ($reasoning)');
      executionTrace.add({
        'step': step + 1,
        'action': action,
        'params': params,
        'reasoning': reasoning,
        'result': actionResult,
        'status': success ? 'success' : 'failed',
        'timestamp': DateTime.now().toIso8601String(),
      });
      _recordObservation(
        memoryObservations,
        stepNumber: step + 1,
        action: action,
        params: params,
        reasoning: reasoning,
        result: actionResult,
        success: success,
        screenContent: screenContent,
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
        await TaskHistoryLogger.logTask(
          userGoal,
          'Success',
          totalTokens,
          step + 1,
          executionTrace.isNotEmpty ? executionTrace : results,
        );

        // Save to skill memory (skip during isolated sandbox evaluation runs)
        if (!isSandboxMode) {
          await _skillMemory.saveSkill(userGoal, executedSteps);
          unawaited(_personaMemory.recordExecution(
            persona: effectivePersona,
            aiService: _aiService,
            source: 'task',
            goalOrQuery: userGoal,
            outcome: 'success',
            finalReply: resolvedCompletionText,
            observations: memoryObservations,
          ));
        }

        await _screenService.showToast('Task Complete!');
        // Wait 4 seconds so the user can see the result before jumping back
        await _cancellableDelay(const Duration(seconds: 4));
        return resolvedCompletionText;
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
    await TaskHistoryLogger.logTask(
      userGoal,
      'Failed',
      totalTokens,
      _aiService.maxSteps,
      executionTrace.isNotEmpty ? executionTrace : results,
    );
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

  /// Returns predefined navigation steps for common tasks
  List<ActionStep>? _getNavigationShortcut(String goal) {
    final lower = goal.toLowerCase();

    if (lower.contains('dark mode') || lower.contains('dark theme')) {
      return [
        ActionStep(action: 'open_app', params: {'app_name': 'Settings'}),
        ActionStep(action: 'click_text', params: {'text': 'Display'}),
      ];
    }
    if (lower.contains('wifi') || lower.contains('wi-fi')) {
      return [
        ActionStep(action: 'open_app', params: {'app_name': 'Settings'}),
        ActionStep(
          action: 'click_text',
          params: {'text': 'Network & internet'},
        ),
      ];
    }
    if (lower.contains('bluetooth')) {
      return [
        ActionStep(action: 'open_app', params: {'app_name': 'Settings'}),
        ActionStep(action: 'click_text', params: {'text': 'Connected devices'}),
      ];
    }

    final appPatterns = <String, List<String>>{
      'Settings': ['settings', 'brightness', 'display', 'notification'],
      'Play Store': [
        'play store',
        'playstore',
        'download',
        'install app',
        'google play',
      ],
      'YouTube': ['youtube'],
      'WhatsApp': ['whatsapp'],
      'Chrome': ['chrome', 'browse', 'search google'],
      'Camera': ['camera', 'take a photo', 'take photo', 'take a picture'],
      'Gallery': ['gallery', 'photos'],
      'Messages': ['message', 'sms', 'text to'],
      'Phone': ['call', 'dial'],
      'Gmail': ['gmail', 'email'],
      'Maps': ['maps', 'navigate to', 'directions'],
      'Clock': ['alarm', 'timer', 'stopwatch'],
      'Calculator': ['calculator', 'calculate', 'calc'],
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

    // Generic fallback for "open X"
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
  Future<bool> _evaluateSuccessCriteria({
    required String goal,
    required String criteria,
    required String screenContent,
    required String lastAction,
  }) async {
    const evalSystemPrompt = '''
You are an autonomous agent task evaluation auditor.
You are given a TASK GOAL, the SUCCESS CRITERIA, the LAST ACTION executed, and the CURRENT SCREEN DUMP.
Evaluate whether the success criteria has been completely fulfilled.

Respond with ONLY a JSON object:
{
  "criteria_met": true,
  "reasoning": "brief 1-sentence evaluation"
}
''';

    final prompt = '''
TASK GOAL: $goal
SUCCESS CRITERIA: $criteria
LAST ACTION TAKEN: $lastAction

CURRENT SCREEN:
$screenContent

Has the success criteria been completely met?
''';

    try {
      final res = await _raceWithCancel(
        _aiService.sendTaskMessage(evalSystemPrompt, prompt),
      );
      if (res == null || _cancelled) return false;
      final jsonStr = _extractJson(res.content);
      final decoded = jsonDecode(jsonStr);
      return decoded['criteria_met'] == true;
    } catch (e) {
      developer.log('Success criteria evaluation error: $e',
          name: 'PrivateAgent');
      return false;
    }
  }

  /// Executes an AutonomousRoutine with iterative screen evaluation, bounded guardrails,
  /// ledger deduplication, and optional supervised confirmation.
  Future<String> executeAutonomousRoutine(
    AutonomousRoutine routine, {
    bool wasLockedInitially = false,
    String? triggerType,
    Map<String, dynamic>? triggerPayload,
  }) async {
    _cancelled = false;
    _cancelCompleter = Completer<void>();
    await _screenService.setTaskKeepAwake(true, owner: 'routine_executor');
    if (_cancelled) {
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
      return 'Routine cancelled.';
    }
    final List<String> results = [];
    final List<dynamic> executionTrace = [];
    final List<Map<String, dynamic>> memoryObservations = [];
    int totalTokens = 0;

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

    _report('Starting autonomous routine: "${routine.name}"...');
    executionTrace.add({
      'info': 'Starting routine "${routine.name}" (Mode: ${routine.executionMode.name}, Max Steps: ${routine.guardrails.maxStepsPerRun}${triggerType != null ? ', Trigger: $triggerType' : ''})',
      if (triggerType != null) 'trigger_type': triggerType,
      if (auditFields['sender']!.isNotEmpty || auditFields['snippet']!.isNotEmpty)
        'trigger_summary': '${auditFields['sender']}: ${auditFields['snippet']}'.trim(),
      'timestamp': DateTime.now().toIso8601String(),
    });

    // 1. If screen was locked initially, attempt unlock routine
    if (wasLockedInitially) {
      _report('Screen was locked. Waking device and requesting keyguard dismissal...');
      await _screenService.wakeScreen();
      await _screenService.dismissKeyguard();
      if (!await _cancellableDelay(const Duration(milliseconds: 500))) {
        return 'Routine cancelled.';
      }
      if (await _screenService.isKeyguardLocked()) {
        // Temporarily uncover system lockscreen underneath MainActivity so swipe/PIN reaches OS lockscreen
        await _screenService.setShowWhenLocked(false);
        if (!await _cancellableDelay(const Duration(milliseconds: 400))) {
          return 'Routine cancelled.';
        }
        await _screenService.swipe(540, 1800, 540, 400);
        if (!await _cancellableDelay(const Duration(milliseconds: 1000))) {
          return 'Routine cancelled.';
        }
      }

      if (routine.unlockSkillId != null) {
        _report('Attempting unlock skill: ${routine.unlockSkillId}...');
        final unlockSkill =
            CustomSkillService().getSkillById(routine.unlockSkillId!);
        if (unlockSkill != null && unlockSkill.steps.isNotEmpty) {
          for (final step in unlockSkill.steps) {
            if (_cancelled) break;
            if (step.actionTypeHint == 'click_text' &&
                step.expectedElementHint != null) {
              await _screenService.clickByText(step.expectedElementHint!);
            } else if (step.actionTypeHint == 'swipe') {
              await _screenService.swipe(540, 1800, 540, 400);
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
        return msg;
      }
    }

    // 2. Resolve Persona system prompt modifier
    final allPersonas = PersonaService().getAllPersonas();
    final persona = allPersonas.firstWhere(
      (p) => p.id == routine.personaId,
      orElse: () => PersonaService().getActivePersona(),
    );
    final personaModifier = persona.systemPromptModifier.isNotEmpty
        ? '\nPERSONA INSTRUCTIONS (${persona.name}):\n${persona.systemPromptModifier}\n'
        : '';

    // 3. Resolve recent ledger context for anti-looping / deduplication
    final ledgerEntries = RoutineLedgerService().getRecentEntries(
      routineId: routine.id,
      limit: 10,
    );
    String ledgerContext = '';
    if (ledgerEntries.isNotEmpty) {
      final buffer = StringBuffer();
      buffer.writeln('\nRECENTLY REPLIED CONTACTS (DO NOT SEND DUPLICATES):');
      for (final entry in ledgerEntries) {
        buffer.writeln(
            '- ${entry.senderIdentifier}: "${entry.messageSnippet}" -> Replied: "${entry.agentReply}" [${entry.status}]');
      }
      ledgerContext = buffer.toString();
    }

    final maxSteps = routine.guardrails.maxStepsPerRun;
    String lastAction = '';
    int sameActionCount = 0;
    int consecutiveFailures = 0;

    // If currently inside PrivateAgent app, navigate to home first
    final currentPkg = await _screenService.getCurrentPackage();
    if (currentPkg == 'com.orailnoor.privateagent' ||
        currentPkg == 'com.orailnoor.privateagent.beta') {
      _report('Moving to background...');
      await _screenService.pressHome();
      if (!await _cancellableDelay(const Duration(milliseconds: 1500))) {
        return 'Routine cancelled.';
      }
    }

    for (int step = 0; step < maxSteps; step++) {
      if (_cancelled) {
        _report('Routine cancelled by user.');
        results.add('Routine cancelled by user.');
        executionTrace.add({
          'info': 'Routine cancelled by user.',
          'timestamp': DateTime.now().toIso8601String(),
        });
        await TaskHistoryLogger.logTask(
          effectiveGoal,
          'Cancelled',
          totalTokens,
          step,
          executionTrace,
        );
        return 'Routine cancelled.';
      }

      // Verify screen is still active & unlocked mid-routine
      final isInteractive = await _screenService.isScreenInteractive();
      final isLocked = await _screenService.isKeyguardLocked();
      if (!isInteractive || isLocked) {
        _report('Screen sleep/lock detected mid-routine. Restoring screen...');
        await _screenService.wakeScreen();
        await _screenService.dismissKeyguard();
        if (!await _cancellableDelay(const Duration(milliseconds: 400))) {
          return 'Routine cancelled.';
        }
        if (await _screenService.isKeyguardLocked()) {
          await _screenService.swipe(540, 1800, 540, 400);
          if (!await _cancellableDelay(const Duration(milliseconds: 600))) {
            return 'Routine cancelled.';
          }
        }
      }

      int delay = 1200;
      if (lastAction == 'open_app') {
        delay = 3000;
      } else if (lastAction == 'type_text') {
        delay = 2000;
      } else if (lastAction == 'click_text' || lastAction == 'click_at') {
        delay = 1500;
      } else if (lastAction == 'scroll') {
        delay = 1000;
      }
      if (!await _cancellableDelay(Duration(milliseconds: delay))) {
        _report('Routine cancelled by user.');
        results.add('Routine cancelled by user.');
        executionTrace.add({
          'info': 'Routine cancelled by user.',
          'timestamp': DateTime.now().toIso8601String(),
        });
        await TaskHistoryLogger.logTask(
          effectiveGoal,
          'Cancelled',
          totalTokens,
          step,
          executionTrace,
        );
        return 'Routine cancelled.';
      }

      // Read screen
      final screenContent = await _screenService.getScreenDescription();

      // Check success criteria evaluation after step 1
      if (step > 0 && lastAction.isNotEmpty) {
        _report('Evaluating screen against success criteria...');
        final criteriaMet = await _evaluateSuccessCriteria(
          goal: effectiveGoal,
          criteria: effectiveCriteria,
          screenContent: screenContent,
          lastAction: lastAction,
        );
        if (_cancelled) {
          return 'Routine cancelled.';
        }

        if (criteriaMet) {
          _report('Success criteria met! Routine complete.');
          results.add('Success criteria verified by evaluator.');
          executionTrace.add({
            'step': step + 1,
            'action': 'evaluator_check',
            'intent': 'Evaluate screen against success criteria',
            'reasoning': 'Evaluator verified success criteria met: "$effectiveCriteria"',
            'result': 'Success criteria satisfied',
            'status': 'success',
            'timestamp': DateTime.now().toIso8601String(),
          });
          await _notificationService.showTaskCompleteNotification(
            'Routine Complete',
            'Routine "${routine.name}" finished successfully.',
          );
          await TaskHistoryLogger.logTask(
            effectiveGoal,
            'Success',
            totalTokens,
            step + 1,
            executionTrace,
          );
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
        }
      }

      final prevResultStr = step > 0 && results.isNotEmpty
          ? '\nPREVIOUS ACTION RESULT: ${results.last}\n'
          : '';

      String failureHint = '';
      if (consecutiveFailures >= 3) {
        failureHint =
            '\n\nWARNING: You have failed $consecutiveFailures times in a row. Try a different approach.';
      }

      final memoryContext = await _personaMemory.buildPromptContext(
        persona,
        queryText: effectiveGoal,
        screenContent: screenContent,
      );
      final memoryBlock = memoryContext.isNotEmpty ? '\n$memoryContext\n' : '';

      final prompt = '''
ROUTINE GOAL: $effectiveGoal
SUCCESS CRITERIA: $effectiveCriteria
$triggerContextBlock$personaModifier$memoryBlock$ledgerContext
CURRENT SCREEN TEXT DUMP:
$screenContent$prevResultStr$failureHint
Step ${step + 1}/$maxSteps. Look at the text dump. What is the single next action to make progress toward the success criteria?
''';

      String response;
      try {
        _cancelCompleter ??= Completer<void>();
        if (_cancelled) {
          return 'Routine cancelled.';
        }
        final aiFuture = _aiService.sendTaskMessage(
          _taskSystemPrompt,
          prompt,
          temperatureOverride: persona.temperatureOverride,
        );
        final result = await Future.any([
          aiFuture.then((r) => r),
          _cancelCompleter!.future.then((_) => null),
        ]);

        if (result == null || _cancelled) {
          return 'Routine cancelled.';
        }

        final aiResponse = result as AiResponse;
        response = aiResponse.content;
        totalTokens += aiResponse.totalTokens;
      } catch (e) {
        if (_cancelled) return 'Routine cancelled.';
        results.add('LLM Error: $e');
        consecutiveFailures++;
        continue;
      }

      Map<String, dynamic>? actionJson;
      try {
        final jsonStr = _extractJson(response);
        actionJson = jsonDecode(jsonStr) as Map<String, dynamic>;
      } catch (e) {
        results.add('Failed to parse AI action: $e');
        consecutiveFailures++;
        continue;
      }

      final action = actionJson['action'] as String? ?? '';
      final params = (actionJson['params'] as Map<String, dynamic>?) ?? {};
      final isComplete = actionJson['is_complete'] as bool? ?? false;
      final reasoning = actionJson['reasoning'] as String? ?? '';

      if (action == 'done' || isComplete) {
        _report('Routine signaled done.');
        results.add('Routine completed.');
        executionTrace.add({
          'step': step + 1,
          'action': 'done',
          'intent': reasoning.isNotEmpty ? reasoning : 'Routine completed',
          'reasoning': reasoning,
          'result': 'Routine finished successfully',
          'status': 'success',
          'timestamp': DateTime.now().toIso8601String(),
        });
        _recordObservation(
          memoryObservations,
          stepNumber: step + 1,
          action: 'done',
          params: params,
          reasoning: reasoning,
          result: 'Routine finished',
          success: true,
          screenContent: screenContent,
        );
        await TaskHistoryLogger.logTask(
          effectiveGoal,
          'Success',
          totalTokens,
          step + 1,
          executionTrace,
        );
        unawaited(_personaMemory.recordExecution(
          persona: persona,
          aiService: _aiService,
          source: 'routine',
          goalOrQuery: effectiveGoal,
          outcome: 'success',
          finalReply: reasoning.trim().isEmpty ? 'Done.' : reasoning.trim(),
          observations: memoryObservations,
        ));
        return 'Done.';
      }

      // Check Supervised approval gate if typing text / sending message
      if (action == 'type_text') {
        final textToType = params['text'] as String? ?? '';
        if (routine.executionMode == RoutineExecutionMode.supervised &&
            onConfirmationRequired != null) {
          _report('Supervised approval requested: "$textToType"');
          final approved = await _raceWithCancel(
            onConfirmationRequired!(
              'Approve sending message: "$textToType"?',
            ),
          );
          if (_cancelled) {
            return 'Routine cancelled.';
          }
          if (approved != true) {
            results.add('Action rejected by user during supervised checkpoint.');
            executionTrace.add({
              'step': step + 1,
              'action': 'supervised_checkpoint',
              'params': {'text': textToType},
              'reasoning': 'Action requires supervised user confirmation',
              'result': 'Rejected by user during supervised checkpoint',
              'status': 'rejected',
              'timestamp': DateTime.now().toIso8601String(),
            });
            _report('Message skipped (rejected by user).');
            continue;
          }
        }
      }

      // Execute action
      _report('Action (${step + 1}/$maxSteps): $action $params');
      final success = await _executeActionCommand(action, params);
      final actionDesc = _formatActionDescription(action, params);

      executionTrace.add({
        'step': step + 1,
        'action': action,
        'params': params,
        'reasoning': reasoning,
        'result': success ? '$actionDesc succeeded' : '$actionDesc failed',
        'status': success ? 'success' : 'failed',
        'timestamp': DateTime.now().toIso8601String(),
      });
      _recordObservation(
        memoryObservations,
        stepNumber: step + 1,
        action: action,
        params: params,
        reasoning: reasoning,
        result: success ? '$actionDesc succeeded' : '$actionDesc failed',
        success: success,
        screenContent: screenContent,
      );

      if (action == 'lock_screen' && success) {
        results.add('Screen locked as requested.');
        await TaskHistoryLogger.logTask(
          effectiveGoal,
          'Success',
          totalTokens,
          step + 1,
          executionTrace,
        );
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
        results.add('$action: success');
        consecutiveFailures = 0;

        // Record message in ledger if typing text
        if (action == 'type_text') {
          final sentText = params['text'] as String? ?? '';
          if (sentText.isNotEmpty) {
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
              agentReply: sentText,
              status: 'sent',
            ));
          }
        }
      } else {
        results.add('$action: failed');
        consecutiveFailures++;
      }

      if (action == lastAction) {
        sameActionCount++;
        if (sameActionCount >= 3) {
          results.add('Loop detected: repeated $action 3 times.');
          executionTrace.add({
            'info': 'Loop detected: repeated $action 3 times. Pressed Back.',
            'timestamp': DateTime.now().toIso8601String(),
          });
          await _screenService.pressBack();
          sameActionCount = 0;
        }
      } else {
        sameActionCount = 1;
        lastAction = action;
      }
    }

    results.add(
        'Reached maximum step limit ($maxSteps) without fulfilling success criteria.');
    executionTrace.add({
      'info': 'Reached maximum step limit ($maxSteps) without fulfilling success criteria.',
      'timestamp': DateTime.now().toIso8601String(),
    });
    await TaskHistoryLogger.logTask(
      effectiveGoal,
      'Timeout',
      totalTokens,
      maxSteps,
      executionTrace,
    );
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
      default:
        return '$action $params';
    }
  }
}
