import 'package:permission_handler/permission_handler.dart';
import '../models/agent_action.dart';
import '../models/agent_persona.dart';
import '../models/agent_tool.dart';
import '../models/chat_message.dart';
import '../models/hitl_request.dart';
import 'agent_tool_registry.dart';
import 'alarm_service.dart';
import 'ai_service.dart';
import 'app_launcher_service.dart';
import 'communication_service.dart';
import 'contacts_service.dart';
import 'screen_automation_service.dart';
import 'shizuku_service.dart';
import 'system_control_service.dart';
import 'task_executor.dart';
import 'task_queue_service.dart';

class ActionHandler {
  final AppLauncherService _appLauncher = AppLauncherService();
  final ContactsService _contacts = ContactsService();
  final CommunicationService _communication = CommunicationService();
  final AlarmService _alarm = AlarmService();
  final SystemControlService _systemControl = SystemControlService();
  final ShizukuService _shizuku = ShizukuService();
  final ScreenAutomationService _screenAutomation = ScreenAutomationService();
  late final AgentToolRegistry _toolRegistry = AgentToolRegistry(
    screenAutomation: _screenAutomation,
    appLauncher: _appLauncher,
    contacts: _contacts,
    communication: _communication,
    alarm: _alarm,
    systemControl: _systemControl,
    shizuku: _shizuku,
  );

  ShizukuService get shizuku => _shizuku;
  ScreenAutomationService get screenAutomation => _screenAutomation;
  AgentToolRegistry get toolRegistry => _toolRegistry;

  /// The currently running task executor, if any
  TaskExecutor? _currentExecutor;

  static TaskOriginContext _inferOriginContext(
    QueuedTaskSource source,
    String? hitlChannelLabel,
  ) {
    if (source == QueuedTaskSource.telegram ||
        (hitlChannelLabel?.toLowerCase().contains('telegram') ?? false)) {
      return TaskOriginContext.telegram();
    }
    if (source == QueuedTaskSource.overlay) {
      return TaskOriginContext.overlay();
    }
    if (source == QueuedTaskSource.routineManual) {
      return TaskOriginContext.routine(isManual: true);
    }
    if (source == QueuedTaskSource.routineScheduled ||
        source == QueuedTaskSource.externalTrigger) {
      return TaskOriginContext.routine(isManual: false);
    }
    return TaskOriginContext.homeChat();
  }

  /// Execute an action and return the result
  Future<AgentActionResult> execute(
    AgentAction action, {
    AiService? aiService,
    AgentPersona? persona,
    QueuedTaskSource taskSource = QueuedTaskSource.homeChat,
    TaskOriginContext? originContext,
    DeliverMediaCallback? onDeliverMedia,
    void Function(int position)? onQueued,
    void Function(String)? onProgress,
    Future<bool> Function(String)? onConfirmationRequired,
    Future<HumanInputResponse> Function(HumanInputRequest)?
        onHumanInputRequired,
    Future<bool> Function(HumanNotificationRequest)? onNotifyHuman,
    HitlSuspendWaiter? onSuspendForHumanInput,
    String? hitlChannelLabel,
  }) async {
    final resolvedOrigin =
        originContext ?? _inferOriginContext(taskSource, hitlChannelLabel);

    try {
      String result;
      bool actionSuccess = true;
      Map<String, dynamic>? metadata;

      switch (action.action) {
        case 'open_app':
          result = await _appLauncher.openApp(
            action.params['app_name'] as String? ?? '',
          );
          break;

        case 'launch_package':
          final packageName = action.params['package_name'] as String? ?? '';
          result = await _appLauncher.openPackage(packageName);
          break;

        case 'make_call':
          result = await _communication.makeCall(
            contactName: action.params['contact_name'] as String?,
            phoneNumber: action.params['phone_number'] as String?,
          );
          break;

        case 'send_sms':
          result = await _communication.sendSms(
            contactName: action.params['contact_name'] as String?,
            phoneNumber: action.params['phone_number'] as String?,
            message: action.params['message'] as String? ?? '',
          );
          break;

        case 'search_contact':
        case 'search_contacts':
          result = await _contacts.searchAndFormat(
            action.params['query'] as String? ?? '',
          );
          break;

        case 'set_alarm':
          result = await _alarm.setAlarm(
            hour: (action.params['hour'] as num?)?.toInt() ?? 0,
            minute: (action.params['minute'] as num?)?.toInt() ?? 0,
            label: action.params['label'] as String?,
          );
          break;

        case 'set_timer':
          result = await _alarm.setTimer(
            seconds: (action.params['seconds'] as num?)?.toInt() ?? 60,
            label: action.params['label'] as String?,
          );
          break;

        case 'set_volume':
          result = await _systemControl.setVolume(
            (action.params['level'] as num?)?.toInt() ?? 50,
          );
          break;

        case 'set_brightness':
          result = await _systemControl.setBrightness(
            (action.params['level'] as num?)?.toInt() ?? 50,
          );
          break;

        case 'run_adb_command':
          result = await _shizuku.runCommand(
            action.params['command'] as String? ?? '',
          );
          break;

        case 'send_email':
          result = await _communication.sendEmail(
            to: action.params['to'] as String? ?? '',
            subject: action.params['subject'] as String?,
            body: action.params['body'] as String?,
          );
          break;

        case 'open_url':
          result = await _appLauncher.openUrl(
            action.params['url'] as String? ?? '',
          );
          break;

        // ─── Screen Automation Actions ────────────────────────

        case 'read_screen':
          result = await _screenAutomation.getScreenDescription();
          break;

        case 'click_element':
          final text = action.params['text'] as String? ?? '';
          final success = await _screenAutomation.clickByText(text);
          result = success ? 'Clicked "$text"' : 'Could not find "$text" to click';
          break;

        case 'type_on_screen':
          final text = action.params['text'] as String? ?? '';
          final hint = action.params['field_hint'] as String?;
          final success = await _screenAutomation.typeText(text, fieldHint: hint);
          result = success ? 'Typed "$text"' : 'Could not type into field';
          break;

        case 'scroll_screen':
          final direction = action.params['direction'] as String? ?? 'down';
          final success = await _screenAutomation.scroll(direction);
          result = success ? 'Scrolled $direction' : 'Could not scroll';
          break;

        case 'press_back':
          final success = await _screenAutomation.pressBack();
          result = success ? 'Pressed back' : 'Could not press back';
          break;

        case 'lock_screen':
          await _screenAutomation.setTaskKeepAwake(false);
          await _screenAutomation.setKeepScreenOn(false);
          await _screenAutomation.stopExecutionMode(returnToListener: true);
          await Future.delayed(const Duration(milliseconds: 150));
          final locked = await _screenAutomation.lockScreen();
          result = locked ? 'Screen locked.' : 'Could not lock screen.';
          actionSuccess = locked;
          break;

        case 'take_screenshot':
          final base64Img = await _screenAutomation.takeScreenshot();
          if (base64Img != null && base64Img.isNotEmpty) {
            result = 'Screenshot captured successfully.';
            metadata = {
              'media_type': 'screenshot',
              'base64': base64Img,
            };
          } else {
            actionSuccess = false;
            result =
                'Could not capture screenshot. Ensure Accessibility Service is active on Android 11+.';
          }
          break;

        case 'send_media':
          final mediaType =
              (action.params['media_type'] as String? ?? 'any').toLowerCase();
          final query = action.params['query'] as String?;
          final explicitPath = action.params['path'] as String?;

          if (explicitPath != null && explicitPath.trim().isNotEmpty) {
            final cached =
                await _screenAutomation.copyMediaToCache(explicitPath.trim());
            if (cached != null && cached.isNotEmpty) {
              final extName = explicitPath.split('/').last;
              result = 'Prepared file "$extName" for sharing.';
              metadata = {
                'media_type': mediaType == 'any' ? 'document' : mediaType,
                'file_path': cached,
                'file_name': extName,
              };
            } else {
              actionSuccess = false;
              result = 'Could not read file at "$explicitPath" (or exceeds 50MB limit).';
            }
          } else {
            var matches = await _screenAutomation.queryDeviceMedia(
              mediaType: mediaType,
              query: query,
              limit: 5,
            );
            if (matches.isEmpty) {
              try {
                if (mediaType == 'photo' || mediaType == 'image' || mediaType == 'any') {
                  await Permission.photos.request();
                }
                if (mediaType == 'video' || mediaType == 'any') {
                  await Permission.videos.request();
                }
                await Permission.storage.request();
              } catch (_) {}
              matches = await _screenAutomation.queryDeviceMedia(
                mediaType: mediaType,
                query: query,
                limit: 5,
              );
            }
            if (matches.isEmpty) {
              actionSuccess = false;
              result = query != null && query.trim().isNotEmpty
                  ? 'No matching $mediaType found for "$query".'
                  : 'No $mediaType files found on device storage.';
            } else {
              final best = matches.first;
              final uri = best['uri']?.toString() ?? '';
              final name = best['name']?.toString() ?? 'media';
              final cached =
                  await _screenAutomation.copyMediaToCache(uri, fileName: name);
              if (cached == null || cached.isEmpty) {
                actionSuccess = false;
                result =
                    'Found "$name", but could not prepare it (check media permissions or 50MB Telegram size limit).';
              } else {
                result = 'Prepared ${best['mediaType']} "$name".';
                metadata = {
                  'media_type': best['mediaType']?.toString() ?? mediaType,
                  'file_path': cached,
                  'file_name': name,
                  'mime_type': best['mimeType']?.toString(),
                };
              }
            }
          }
          break;

        // ─── Multi-Step Task Execution ────────────────────────

        case 'execute_task':
          final goal = action.params['goal'] as String? ?? action.response;
          if (aiService == null) {
            actionSuccess = false;
            result = 'AI service not available for task execution.';
            break;
          }
          final queueTitle = persona != null ? '[${persona.name}] $goal' : goal;
          List<TaskAttachment> collectedAttachments = const [];
          result = await TaskQueueService().enqueue(
            title: queueTitle.length > 60
                ? '${queueTitle.substring(0, 57)}...'
                : queueTitle,
            source: taskSource,
            triggerType:
                taskSource == QueuedTaskSource.telegram ? 'telegram' : 'chat',
            onQueued: onQueued,
            onCancel: () => _currentExecutor?.cancel(),
            execute: () async {
              final executor = TaskExecutor(
                aiService: aiService,
                screenService: _screenAutomation,
                appLauncher: _appLauncher,
                shizukuService: _shizuku,
                onProgress: onProgress,
                onConfirmationRequired: onConfirmationRequired,
                onHumanInputRequired: onHumanInputRequired,
                onNotifyHuman: onNotifyHuman,
                onSuspendForHumanInput: onSuspendForHumanInput,
                hitlChannelLabel: hitlChannelLabel ?? resolvedOrigin.channelLabel,
                originContext: resolvedOrigin,
                onDeliverMedia: onDeliverMedia,
                toolRegistry: _toolRegistry,
              );
              _currentExecutor = executor;
              try {
                final out = await executor.executeTask(
                  goal,
                  overridePersona: persona,
                );
                collectedAttachments =
                    List<TaskAttachment>.from(executor.lastTaskAttachments);
                return out;
              } finally {
                if (identical(_currentExecutor, executor)) {
                  _currentExecutor = null;
                }
              }
            },
          );
          if (result.toLowerCase().contains('cancelled')) {
            actionSuccess = false;
          }
          if (collectedAttachments.isNotEmpty) {
            final last = collectedAttachments.last;
            metadata = {
              'attachments': collectedAttachments
                  .map((a) => a.toJson(includeBase64: true))
                  .toList(),
              'media_type': last.mediaType,
              'file_path': last.path,
              'file_name': last.fileName,
              if (last.caption != null) 'caption': last.caption,
              if (last.base64Data != null) 'base64': last.base64Data,
            };
          }
          break;

        default:
          if (AgentToolRegistry.supportsTool(action.action)) {
            final toolRes = await _toolRegistry.executeTool(
              action.action,
              action.params,
              originContext: resolvedOrigin,
              onDeliverMedia: onDeliverMedia,
              confirmAction: (question) async {
                if (onHumanInputRequired != null) {
                  final resp = await onHumanInputRequired(
                    HumanInputRequest(
                      question: question,
                      inputType: HumanInputType.confirm,
                      originChannel: resolvedOrigin.channel.name,
                    ),
                  );
                  return resp.answered && resp.approved != false;
                }
                if (onConfirmationRequired != null) {
                  return await onConfirmationRequired(question);
                }
                return false;
              },
            );
            actionSuccess = toolRes.success;
            result = toolRes.message;
            if (toolRes.attachment != null) {
              final att = toolRes.attachment!;
              metadata = {
                'attachments': [att.toJson(includeBase64: true)],
                'media_type': att.mediaType,
                'file_path': att.path,
                'file_name': att.fileName,
                if (att.caption != null) 'caption': att.caption,
                if (att.base64Data != null) 'base64': att.base64Data,
              };
            }
          } else {
            result = action.response;
          }
      }

      return AgentActionResult(
        actionType: action.action,
        success: actionSuccess,
        details: result,
        metadata: metadata,
      );
    } catch (e) {
      return AgentActionResult(
        actionType: action.action,
        success: false,
        details: 'Error: $e',
      );
    }
  }

  /// Cancel the currently running task (and optionally clear the queue)
  void cancelTask({bool clearQueue = false}) {
    _currentExecutor?.cancel();
    if (clearQueue) {
      TaskQueueService().cancelAll();
    } else {
      TaskQueueService().cancelCurrent();
    }
  }
}
