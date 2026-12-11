import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/agent_persona.dart';
import '../models/autonomous_routine.dart';
import '../models/custom_skill.dart';
import '../models/routine_trigger.dart';
import '../services/app_launcher_service.dart';
import '../services/custom_skill_service.dart';
import '../services/persona_service.dart';
import '../services/routine_scheduler_service.dart';
import '../services/routine_service.dart';
import '../services/screen_automation_service.dart';
import '../services/trigger_registry.dart';
import '../utils/json_helpers.dart';
import '../widgets/compact_hub_ui.dart';

class RoutineEditorScreen extends StatefulWidget {
  final AutonomousRoutine? routineToEdit;

  const RoutineEditorScreen({super.key, this.routineToEdit});

  @override
  State<RoutineEditorScreen> createState() => _RoutineEditorScreenState();
}

class _RoutineEditorScreenState extends State<RoutineEditorScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late TabController _tabController;
  final _formKey = GlobalKey<FormState>();

  final RoutineService _routineService = RoutineService();
  final PersonaService _personaService = PersonaService();
  final CustomSkillService _skillService = CustomSkillService();
  final RoutineSchedulerService _schedulerService = RoutineSchedulerService();
  final ScreenAutomationService _screenService = ScreenAutomationService();
  final TriggerRegistry _registry = TriggerRegistry();

  late TextEditingController _nameController;
  late TextEditingController _descController;
  late TextEditingController _goalController;
  late TextEditingController _criteriaController;
  late TextEditingController _jsonController;

  String _selectedPersonaId = 'general_assistant';
  String? _selectedUnlockSkillId;
  RoutineExecutionMode _executionMode = RoutineExecutionMode.autonomous;
  RoutineTelegramNotifyLevel _telegramNotifyLevel =
      RoutineTelegramNotifyLevel.basic;
  RoutineActiveUserPolicy _activeUserPolicy = RoutineActiveUserPolicy.postpone5m;
  List<RoutineTrigger> _triggers = [];
  int _maxSteps = 10;
  int _timeoutMinutes = 3;
  int _pauseOnFailures = 3;

  List<AgentPersona> _allPersonas = [];
  List<CustomSkill> _allSkills = [];
  String? _jsonError;

  final Map<TriggerPermissionType, bool> _permissionStatus = {};

  final List<Map<String, dynamic>> _quickTemplates = [
    {
      'name': 'WhatsApp Auto-Responder',
      'desc': 'Periodically check WhatsApp and auto-reply to unread messages.',
      'goal':
          'Open WhatsApp. Look for chats with green unread badges. Open each unread chat, read the incoming message, and reply politely if appropriate. Return to chat list when done.',
      'criteria':
          'All unread chats checked and replied to or skipped, and WhatsApp returned to main chat list.',
      'personaId': 'general_assistant',
      'mode': RoutineExecutionMode.autonomous,
      'policy': RoutineActiveUserPolicy.postpone5m,
      'triggers': () => [
            RoutineTrigger(
              id: 'tmpl_wa_interval',
              type: BuiltinTriggerTypes.timeInterval,
              activeHourStart: 9,
              activeHourEnd: 21,
              cooldownSeconds: 0,
              queuePolicy: TriggerQueuePolicy.allowStack,
              config: const {'interval_minutes': 30},
            ),
          ],
    },
    {
      'name': 'WhatsApp Notification Auto-Responder',
      'desc': 'Reacts whenever WhatsApp posts a new message notification.',
      'goal':
          'A WhatsApp notification arrived from "{{trigger.title}}" saying "{{trigger.text}}". Open WhatsApp, check that chat, and reply politely if a response is needed.',
      'criteria':
          'Incoming message reviewed/replied and WhatsApp returned to chat list.',
      'personaId': 'general_assistant',
      'mode': RoutineExecutionMode.autonomous,
      'policy': RoutineActiveUserPolicy.skip,
      'triggers': () => [
            RoutineTrigger(
              id: 'tmpl_wa_notif',
              type: BuiltinTriggerTypes.newNotification,
              cooldownSeconds: 30,
              queuePolicy: TriggerQueuePolicy.skipIfQueuedOrRunning,
              config: const {
                'package_names': ['com.whatsapp'],
                'title_filter': '',
                'text_filter': '',
                'use_regex': false,
                'ignore_ongoing': true,
                'ignore_group_summary': true,
              },
            ),
          ],
    },
    {
      'name': 'Missed Call Follow-up',
      'desc': 'Sends a polite follow-up SMS when a phone call is missed.',
      'goal':
          'I missed an incoming call from {{trigger.contact_name}} ({{trigger.phone_number}}). Open Messages and send them a short polite text asking how I can help.',
      'criteria': 'Follow-up SMS sent or caller notified cleanly.',
      'personaId': 'general_assistant',
      'mode': RoutineExecutionMode.supervised,
      'policy': RoutineActiveUserPolicy.postpone5m,
      'triggers': () => [
            RoutineTrigger(
              id: 'tmpl_missed_call',
              type: BuiltinTriggerTypes.incomingCall,
              cooldownSeconds: 30,
              queuePolicy: TriggerQueuePolicy.skipIfQueuedOrRunning,
              config: const {
                'call_event': 'missed_call',
                'caller_filter': '',
                'use_regex': false,
              },
            ),
          ],
    },
    {
      'name': 'Incoming SMS Assistant',
      'desc': 'Evaluates incoming SMS messages and handles or replies.',
      'goal':
          'New SMS from {{trigger.sender}} ({{trigger.contact_name}}): "{{trigger.body}}". Read and handle appropriately in Messages.',
      'criteria': 'SMS evaluated and any required reply or action completed.',
      'personaId': 'general_assistant',
      'mode': RoutineExecutionMode.supervised,
      'policy': RoutineActiveUserPolicy.postpone5m,
      'triggers': () => [
            RoutineTrigger(
              id: 'tmpl_new_sms',
              type: BuiltinTriggerTypes.newSms,
              cooldownSeconds: 15,
              queuePolicy: TriggerQueuePolicy.allowStack,
              config: const {
                'sender_filter': '',
                'body_filter': '',
                'use_regex': false,
              },
            ),
          ],
    },
    {
      'name': 'Post-Boot Startup Routine',
      'desc': 'Runs a quick status or briefing check after phone reboot.',
      'goal':
          'Device finished booting ({{trigger.boot_action}}). Check for urgent notifications or pending messages and summarize status.',
      'criteria': 'Post-boot check finished and home screen restored.',
      'personaId': 'general_assistant',
      'mode': RoutineExecutionMode.autonomous,
      'policy': RoutineActiveUserPolicy.runImmediately,
      'triggers': () => [
            RoutineTrigger(
              id: 'tmpl_boot',
              type: BuiltinTriggerTypes.bootCompleted,
              cooldownSeconds: 60,
              queuePolicy: TriggerQueuePolicy.skipIfQueuedOrRunning,
              config: const {'delay_seconds': 30},
            ),
          ],
    },
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _tabController = TabController(length: 2, vsync: this);
    _tabController.addListener(_handleTabChange);

    final r = widget.routineToEdit;
    _nameController = TextEditingController(text: r?.name ?? '');
    _descController = TextEditingController(text: r?.description ?? '');
    _goalController = TextEditingController(text: r?.goalPrompt ?? '');
    _criteriaController = TextEditingController(text: r?.successCriteria ?? '');
    _jsonController = TextEditingController();

    if (r != null) {
      _selectedPersonaId = r.personaId;
      _selectedUnlockSkillId = r.unlockSkillId;
      _executionMode = r.executionMode;
      _telegramNotifyLevel = r.telegramNotifyLevel;
      _activeUserPolicy = r.activeUserPolicy;
      _triggers = r.effectiveTriggers.map((t) => t.copyWith()).toList();
      _maxSteps = r.guardrails.maxStepsPerRun.clamp(
        RoutineGuardrails.minStepsPerRun,
        RoutineGuardrails.maxStepsPerRunLimit,
      );
      _timeoutMinutes = (r.guardrails.maxDurationSeconds / 60).ceil().clamp(
            RoutineGuardrails.minDurationMinutes,
            RoutineGuardrails.maxDurationMinutesLimit,
          );
      _pauseOnFailures = r.guardrails.pauseOnConsecutiveFailures;
    } else {
      _triggers = [
        _registry.createDefaultTrigger(
          BuiltinTriggerTypes.timeInterval,
          id: 'trig_initial_${DateTime.now().millisecondsSinceEpoch}',
        ),
      ];
    }

    _loadDependencies();
    _refreshPermissionStatuses();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _refreshPermissionStatuses();
    }
  }

  Future<void> _loadDependencies() async {
    await _personaService.init();
    await _skillService.init();
    if (!mounted) return;
    setState(() {
      _allPersonas = _personaService.getAllPersonas();
      _allSkills = _skillService.getAllSkills(includeDisabled: true);
      if (!_allPersonas.any((p) => p.id == _selectedPersonaId) &&
          _allPersonas.isNotEmpty) {
        _selectedPersonaId = _allPersonas.first.id;
      }
    });
  }

  Future<void> _refreshPermissionStatuses() async {
    try {
      final statuses = await _screenService.checkTriggerPermissions(
        TriggerPermissionType.values,
      );
      if (!mounted) return;
      setState(() {
        _permissionStatus
          ..clear()
          ..addAll(statuses);
      });
    } catch (_) {}
  }

  Future<void> _requestTriggerPermission(TriggerPermissionType type) async {
    await _screenService.requestTriggerPermission(type);
    await _refreshPermissionStatuses();
  }

  void _handleTabChange() {
    if (_tabController.indexIsChanging) return;
    if (_tabController.index == 1) {
      _syncFormToJson();
    } else {
      _syncJsonToForm();
    }
  }

  void _syncFormToJson() {
    final routine = _buildRoutineFromForm();
    _jsonController.text = routine.toPrettyJson();
    setState(() => _jsonError = null);
  }

  void _syncJsonToForm() {
    try {
      final decoded = jsonDecode(_jsonController.text);
      if (decoded is Map<String, dynamic>) {
        final r = AutonomousRoutine.fromJson(decoded);
        setState(() {
          _nameController.text = r.name;
          _descController.text = r.description;
          _goalController.text = r.goalPrompt;
          _criteriaController.text = r.successCriteria;
          _selectedPersonaId = r.personaId;
          _selectedUnlockSkillId = r.unlockSkillId;
          _executionMode = r.executionMode;
          _telegramNotifyLevel = r.telegramNotifyLevel;
          _activeUserPolicy = r.activeUserPolicy;
          _triggers = r.effectiveTriggers.map((t) => t.copyWith()).toList();
          _maxSteps = r.guardrails.maxStepsPerRun.clamp(
            RoutineGuardrails.minStepsPerRun,
            RoutineGuardrails.maxStepsPerRunLimit,
          );
          _timeoutMinutes = (r.guardrails.maxDurationSeconds / 60).ceil().clamp(
                RoutineGuardrails.minDurationMinutes,
                RoutineGuardrails.maxDurationMinutesLimit,
              );
          _pauseOnFailures = r.guardrails.pauseOnConsecutiveFailures;
          _jsonError = null;
        });
      }
    } catch (e) {
      setState(() => _jsonError = e.toString());
    }
  }

  AutonomousRoutine _buildRoutineFromForm() {
    final existingId = widget.routineToEdit?.id;
    final id = existingId ??
        'routine_${DateTime.now().millisecondsSinceEpoch.toString()}';

    return AutonomousRoutine(
      id: id,
      name: _nameController.text.trim().isEmpty
          ? 'Autonomous Routine'
          : _nameController.text.trim(),
      description: _descController.text.trim(),
      personaId: _selectedPersonaId,
      unlockSkillId: _selectedUnlockSkillId,
      goalPrompt: _goalController.text.trim(),
      successCriteria: _criteriaController.text.trim(),
      executionMode: _executionMode,
      triggers: _triggers.map((t) => t.copyWith()).toList(),
      activeUserPolicy: _activeUserPolicy,
      guardrails: RoutineGuardrails(
        maxStepsPerRun: _maxSteps,
        maxDurationSeconds: _timeoutMinutes * 60,
        pauseOnConsecutiveFailures: _pauseOnFailures,
      ),
      telegramNotifyLevel: _telegramNotifyLevel,
      isEnabled: widget.routineToEdit?.isEnabled ?? true,
      lastRunTime: widget.routineToEdit?.lastRunTime,
      lastRunStatus: widget.routineToEdit?.lastRunStatus,
      consecutiveFailures: widget.routineToEdit?.consecutiveFailures ?? 0,
      lastFailureReason: widget.routineToEdit?.lastFailureReason,
    );
  }

  String? _validateTriggerRegexes() {
    for (final t in _triggers) {
      if (t.config['use_regex'] == true) {
        for (final key in [
          'title_filter',
          'text_filter',
          'caller_filter',
          'sender_filter',
          'body_filter',
        ]) {
          final raw = JsonHelpers.asOptionalText(t.config[key]);
          final err = TriggerRegistry.validateRegex(raw);
          if (err != null) {
            return '${_registry.summarizeTrigger(t)}: $err';
          }
        }
      }
    }
    return null;
  }

  Future<void> _save() async {
    if (_tabController.index == 1) {
      _syncJsonToForm();
      if (_jsonError != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Invalid JSON: $_jsonError')),
        );
        return;
      }
    }

    if (!_formKey.currentState!.validate()) {
      _tabController.animateTo(0);
      return;
    }

    final regexError = _validateTriggerRegexes();
    if (regexError != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(regexError)),
      );
      return;
    }

    final routine = _buildRoutineFromForm();
    await _routineService.saveRoutine(routine);
    await _schedulerService.scheduleRoutine(routine);

    if (routine.isEnabled && mounted) {
      final required = _registry.requiredPermissionsForRoutine(routine);
      final missing =
          required.where((p) => _permissionStatus[p] == false).toList();
      if (missing.isNotEmpty) {
        final firstMissing = missing.first;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Routine saved. Grant ${firstMissing.displayName} so its trigger can fire.',
            ),
            action: SnackBarAction(
              label: 'Grant',
              onPressed: () => _requestTriggerPermission(firstMissing),
            ),
            duration: const Duration(seconds: 5),
          ),
        );
      }
    }

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Saved routine "${routine.name}"')),
      );
      Navigator.pop(context, true);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _tabController.removeListener(_handleTabChange);
    _tabController.dispose();
    _nameController.dispose();
    _descController.dispose();
    _goalController.dispose();
    _criteriaController.dispose();
    _jsonController.dispose();
    super.dispose();
  }

  IconData _iconForTrigger(String iconKey) {
    switch (iconKey) {
      case 'notifications':
        return Icons.notifications_active_rounded;
      case 'power':
        return Icons.power_settings_new_rounded;
      case 'call':
        return Icons.call_received_rounded;
      case 'sms':
        return Icons.sms_rounded;
      case 'schedule':
        return Icons.schedule_rounded;
      case 'timer':
      default:
        return Icons.timer_outlined;
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = HubPalette.of(context);

    final editingRank = widget.routineToEdit == null
        ? null
        : _routineService.getPriorityRank(widget.routineToEdit!.id);

    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 50,
        centerTitle: false,
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                widget.routineToEdit == null ? 'New Routine' : 'Edit Routine',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 16.5,
                  color: palette.textPrimary,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (editingRank != null) ...[
              const SizedBox(width: 8),
              Container(
                key: const Key('routine_editor_rank_chip'),
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: palette.accentBg,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: palette.accentFg.withValues(alpha: 0.35),
                  ),
                ),
                child: Text(
                  'Seq #${editingRank + 1}',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: palette.accentFg,
                  ),
                ),
              ),
            ],
          ],
        ),
        actions: [
          IconButton(
            onPressed: _openTriggerSimulator,
            icon: Icon(Icons.science_outlined, color: palette.accentFg),
            tooltip: 'Test / Simulate Trigger',
          ),
          AppBarActionPill(
            icon: Icons.check_rounded,
            label: 'Save',
            tooltip: 'Save Routine',
            onPressed: _save,
          ),
          const SizedBox(width: 8),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(40),
          child: Container(
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(color: palette.borderSubtle, width: 1),
              ),
            ),
            child: TabBar(
              controller: _tabController,
              indicatorWeight: 2.5,
              labelColor: palette.accentFg,
              unselectedLabelColor: palette.textSecondary,
              labelStyle:
                  const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
              tabs: const [
                Tab(
                  height: 38,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.tune_rounded, size: 15),
                      SizedBox(width: 6),
                      Flexible(
                        child: Text('Visual', overflow: TextOverflow.ellipsis),
                      ),
                    ],
                  ),
                ),
                Tab(
                  height: 38,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.code_rounded, size: 15),
                      SizedBox(width: 6),
                      Flexible(
                        child: Text('JSON', overflow: TextOverflow.ellipsis),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: [
          _buildVisualForm(),
          _buildJsonEditor(),
        ],
      ),
    );
  }

  Widget _buildVisualForm() {
    final palette = HubPalette.of(context);

    final basicsCard = CompactSectionCard(
      title: 'Identity & Pre-flight',
      icon: Icons.repeat_rounded,
      collapsible: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextFormField(
            controller: _nameController,
            style: TextStyle(fontSize: 13.5, color: palette.textPrimary),
            decoration: palette.inputDecoration(
              labelText: 'Routine Name *',
              hintText: 'e.g. WhatsApp Auto-Responder',
            ),
            validator: (v) =>
                v == null || v.trim().isEmpty ? 'Name is required' : null,
          ),
          const SizedBox(height: 10),
          TextFormField(
            controller: _descController,
            style: TextStyle(fontSize: 13, color: palette.textPrimary),
            decoration: palette.inputDecoration(
              labelText: 'Short Description',
              hintText: 'What does this routine accomplish?',
            ),
          ),
          const SizedBox(height: 10),
          LayoutBuilder(
            builder: (context, constraints) {
              final personaField = DropdownButtonFormField<String>(
                isExpanded: true,
                value: _allPersonas.any((p) => p.id == _selectedPersonaId)
                    ? _selectedPersonaId
                    : (_allPersonas.isNotEmpty ? _allPersonas.first.id : null),
                decoration: palette.inputDecoration(
                  labelText: 'Linked Persona *',
                  helperText: 'Scopes instructions and skills',
                ),
                items: _allPersonas.map((p) {
                  return DropdownMenuItem(
                    value: p.id,
                    child: Text(
                      p.name,
                      overflow: TextOverflow.ellipsis,
                    ),
                  );
                }).toList(),
                onChanged: (val) {
                  if (val != null) setState(() => _selectedPersonaId = val);
                },
              );

              final unlockField = DropdownButtonFormField<String?>(
                isExpanded: true,
                value: _selectedUnlockSkillId != null &&
                        _allSkills.any((s) => s.id == _selectedUnlockSkillId)
                    ? _selectedUnlockSkillId
                    : null,
                decoration: palette.inputDecoration(
                  labelText: 'Unlock Skill (Optional)',
                  helperText: 'Replays if screen is locked',
                ),
                items: [
                  const DropdownMenuItem<String?>(
                    value: null,
                    child: Text(
                      'None (Must be unlocked)',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  ..._allSkills.map((s) {
                    return DropdownMenuItem<String?>(
                      value: s.id,
                      child: Text(
                        s.name,
                        overflow: TextOverflow.ellipsis,
                      ),
                    );
                  }),
                ],
                onChanged: (val) {
                  setState(() => _selectedUnlockSkillId = val);
                },
              );

              if (constraints.maxWidth >= 430) {
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: personaField),
                    const SizedBox(width: 10),
                    Expanded(child: unlockField),
                  ],
                );
              }
              return Column(
                children: [
                  personaField,
                  const SizedBox(height: 10),
                  unlockField,
                ],
              );
            },
          ),
        ],
      ),
    );

    final objectivesCard = CompactSectionCard(
      title: 'Objectives & Approval',
      icon: Icons.flag_outlined,
      collapsible: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextFormField(
            controller: _goalController,
            maxLines: 3,
            style: TextStyle(fontSize: 13, color: palette.textPrimary),
            decoration: palette.inputDecoration(
              labelText: 'Goal & Instructions *',
              hintText:
                  'Check WhatsApp for unread messages or handle {{trigger.sender}}...',
            ),
            validator: (v) => v == null || v.trim().isEmpty
                ? 'Goal prompt is required'
                : null,
          ),
          _buildPayloadVariableHints(),
          const SizedBox(height: 10),
          TextFormField(
            controller: _criteriaController,
            maxLines: 2,
            style: TextStyle(fontSize: 13, color: palette.textPrimary),
            decoration: palette.inputDecoration(
              labelText: 'Terminal Success Criteria *',
              helperText: 'Evaluated by LLM on screen dump to confirm completion',
              hintText:
                  'All unread messages checked and returned to chat list.',
            ),
            validator: (v) => v == null || v.trim().isEmpty
                ? 'Success criteria is required'
                : null,
          ),
          const SizedBox(height: 10),
          Text(
            'Execution Mode',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: palette.textSecondary,
            ),
          ),
          const SizedBox(height: 6),
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<RoutineExecutionMode>(
              segments: const [
                ButtonSegment(
                  value: RoutineExecutionMode.autonomous,
                  label: Text('Full Auto'),
                  icon: Icon(Icons.bolt_rounded, size: 16),
                ),
                ButtonSegment(
                  value: RoutineExecutionMode.supervised,
                  label: Text('Supervised'),
                  icon: Icon(Icons.verified_user_rounded, size: 16),
                ),
              ],
              selected: {_executionMode},
              onSelectionChanged: (val) {
                setState(() => _executionMode = val.first);
              },
            ),
          ),
          const SizedBox(height: 12),
          Text(
            'Telegram Execution Updates',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: palette.textSecondary,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: RoutineTelegramNotifyLevel.values.map((level) {
              final selected = _telegramNotifyLevel == level;
              return ChoiceChip(
                label: Text(level.shortLabel),
                selected: selected,
                showCheckmark: false,
                visualDensity: VisualDensity.compact,
                labelStyle: TextStyle(
                  fontSize: 12,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? palette.accentFg : palette.textPrimary,
                ),
                selectedColor: palette.accentBg,
                backgroundColor: palette.neutralChipBg,
                side: BorderSide(
                  color: selected ? palette.accentFg : palette.borderSubtle,
                ),
                onSelected: (_) {
                  setState(() => _telegramNotifyLevel = level);
                },
              );
            }).toList(),
          ),
          const SizedBox(height: 4),
          Text(
            _telegramNotifyLevel.description,
            style: TextStyle(
              fontSize: 11.5,
              color: palette.textSecondary,
            ),
          ),
        ],
      ),
    );

    final triggersCard = _buildTriggersBuilderCard();

    final guardrailsCard = CompactSectionCard(
      title: 'Policy & Guardrails',
      icon: Icons.shield_outlined,
      collapsible: true,
      initiallyExpanded: false,
      expandOnWideTablet: true,
      summary:
          '${_activeUserPolicy.label} · $_maxSteps steps · ${_timeoutMinutes}m',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'When user is actively touching the phone',
            style: TextStyle(fontSize: 12, color: palette.textSecondary),
          ),
          const SizedBox(height: 6),
          SizedBox(
            width: double.infinity,
            child: SegmentedButton<RoutineActiveUserPolicy>(
              segments: const [
                ButtonSegment(
                  value: RoutineActiveUserPolicy.postpone5m,
                  label: Text('Postpone 5m', style: TextStyle(fontSize: 11.5)),
                ),
                ButtonSegment(
                  value: RoutineActiveUserPolicy.skip,
                  label: Text('Skip', style: TextStyle(fontSize: 11.5)),
                ),
                ButtonSegment(
                  value: RoutineActiveUserPolicy.runImmediately,
                  label: Text('Run Now', style: TextStyle(fontSize: 11.5)),
                ),
              ],
              selected: {_activeUserPolicy},
              onSelectionChanged: (val) {
                setState(() => _activeUserPolicy = val.first);
              },
            ),
          ),
          const SizedBox(height: 10),
          LayoutBuilder(
            builder: (context, constraints) {
              final maxStepsField = CompactStepperField(
                label: 'Max Steps / Run',
                value: _maxSteps,
                min: RoutineGuardrails.minStepsPerRun,
                max: RoutineGuardrails.maxStepsPerRunLimit,
                step: 1,
                longStep: 5,
                onChanged: (v) => setState(() => _maxSteps = v),
              );
              final timeoutField = CompactStepperField(
                label: 'Run Timeout',
                value: _timeoutMinutes,
                min: RoutineGuardrails.minDurationMinutes,
                max: RoutineGuardrails.maxDurationMinutesLimit,
                step: 1,
                longStep: 5,
                suffix: 'm',
                onChanged: (v) => setState(() => _timeoutMinutes = v),
              );
              final rowOrCol = constraints.maxWidth >= 280
                  ? Row(
                      children: [
                        Expanded(child: maxStepsField),
                        const SizedBox(width: 8),
                        Expanded(child: timeoutField),
                      ],
                    )
                  : Column(
                      children: [
                        maxStepsField,
                        const SizedBox(height: 8),
                        timeoutField,
                      ],
                    );
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  rowOrCol,
                  const SizedBox(height: 6),
                  Text(
                    'Limits: 1–100 steps · 1–60 min. Tap a number to type, or hold +/- to jump by 5.',
                    style: TextStyle(
                      fontSize: 11,
                      color: palette.textSecondary,
                    ),
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );

    final leftItems = <Widget>[
      if (widget.routineToEdit == null) _buildQuickTemplatesBar(),
      basicsCard,
      objectivesCard,
    ];
    final rightItems = <Widget>[
      triggersCard,
      guardrailsCard,
    ];

    return Form(
      key: _formKey,
      child: ResponsiveTwoColumnEditor(
        leftChildren: leftItems,
        rightChildren: rightItems,
      ),
    );
  }

  Widget _buildQuickTemplatesBar() {
    final palette = HubPalette.of(context);
    return CompactCard(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      borderRadius: 12,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Starter Templates',
            style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 12,
              color: palette.textSecondary,
            ),
          ),
          const SizedBox(height: 6),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: _quickTemplates.map((tmpl) {
                return Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: MicroMetaPill(
                    icon: Icons.bolt_rounded,
                    label: tmpl['name'] as String,
                    fg: palette.accentFg,
                    bg: palette.accentBg,
                    onTap: () {
                      final buildTriggers = tmpl['triggers']
                          as List<RoutineTrigger> Function();
                      setState(() {
                        _nameController.text = tmpl['name'] as String;
                        _descController.text = tmpl['desc'] as String;
                        _goalController.text = tmpl['goal'] as String;
                        _criteriaController.text = tmpl['criteria'] as String;
                        _selectedPersonaId = tmpl['personaId'] as String;
                        _executionMode = tmpl['mode'] as RoutineExecutionMode;
                        _activeUserPolicy =
                            tmpl['policy'] as RoutineActiveUserPolicy;
                        _triggers = buildTriggers();
                      });
                    },
                  ),
                );
              }).toList(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPayloadVariableHints() {
    final palette = HubPalette.of(context);
    final fields = <TriggerPayloadField>[];
    final seen = <String>{};
    for (final t in _triggers) {
      final desc = _registry.getDescriptor(t.type);
      if (desc == null) continue;
      for (final f in desc.payloadFields) {
        if (seen.add(f.key)) {
          fields.add(f);
        }
      }
    }
    if (fields.isEmpty) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Wrap(
        spacing: 5,
        runSpacing: 5,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            'Insert trigger var:',
            style: TextStyle(fontSize: 11, color: palette.textSecondary),
          ),
          ...fields.map((f) {
            final token = '{{trigger.${f.key}}}';
            return Tooltip(
              message: '${f.description} (e.g. ${f.example})',
              child: MicroMetaPill(
                label: token,
                fg: palette.accentFg,
                bg: palette.accentBg,
                monospace: true,
                onTap: () {
                  final text = _goalController.text;
                  final suffix =
                      text.isEmpty || text.endsWith(' ') ? '' : ' ';
                  _goalController.text = '$text$suffix$token';
                  _goalController.selection = TextSelection.fromPosition(
                    TextPosition(offset: _goalController.text.length),
                  );
                },
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _buildTriggersBuilderCard() {
    final palette = HubPalette.of(context);
    return CompactSectionCard(
      title: 'Triggers (OR Match)',
      icon: Icons.bolt_rounded,
      collapsible: false,
      summary: 'Any enabled trigger starts this routine',
      trailing: FilledButton.tonalIcon(
        style: FilledButton.styleFrom(
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          minimumSize: const Size(0, 30),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        onPressed: _showAddTriggerSheet,
        icon: const Icon(Icons.add_rounded, size: 16),
        label: const Text('Add Trigger', style: TextStyle(fontSize: 12)),
      ),
      child: _triggers.isEmpty
          ? Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: palette.surfaceInset,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: palette.borderSubtle),
              ),
              child: Text(
                'No automatic triggers attached. Routine can still be run manually or via Telegram (/run).',
                style: TextStyle(fontSize: 12, color: palette.textSecondary),
              ),
            )
          : Column(
              children: List.generate(_triggers.length, (idx) {
                return Padding(
                  padding: EdgeInsets.only(
                      bottom: idx < _triggers.length - 1 ? 8 : 0),
                  child: _buildCompactTriggerRow(idx, _triggers[idx]),
                );
              }),
            ),
    );
  }

  Widget _buildCompactTriggerRow(int index, RoutineTrigger trigger) {
    final palette = HubPalette.of(context);
    final desc = _registry.getDescriptor(trigger.type);
    final summary = _registry.summarizeTrigger(trigger);
    final hasPermissions = desc != null &&
        (desc.requiredPermissions.isNotEmpty ||
            desc.optionalPermissions.isNotEmpty);

    return InkWell(
      key: ValueKey('trigger_card_${trigger.id}'),
      borderRadius: BorderRadius.circular(10),
      onTap: () => _openTriggerConfigSheet(index),
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 8, 6, 8),
        decoration: BoxDecoration(
          color: palette.surfaceInset,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: trigger.isEnabled
                ? palette.borderActive.withValues(alpha: 0.45)
                : palette.borderSubtle,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: trigger.isEnabled
                        ? palette.accentBg
                        : palette.neutralChipBg,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    _iconForTrigger(desc?.iconKey ?? 'timer'),
                    size: 16,
                    color: trigger.isEnabled
                        ? palette.accentFg
                        : palette.textSecondary,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        desc?.displayName ?? trigger.type,
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                          color: palette.textPrimary,
                        ),
                      ),
                      Text(
                        summary,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: palette.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(
                  Icons.tune_rounded,
                  size: 16,
                  color: palette.textSecondary,
                ),
                const SizedBox(width: 4),
                SizedBox(
                  height: 28,
                  child: Switch(
                    value: trigger.isEnabled,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onChanged: (val) {
                      setState(() {
                        _triggers[index] = trigger.copyWith(isEnabled: val);
                      });
                    },
                  ),
                ),
                IconButton(
                  icon: Icon(
                    Icons.delete_outline_rounded,
                    size: 17,
                    color: palette.dangerFg,
                  ),
                  padding: EdgeInsets.zero,
                  constraints:
                      const BoxConstraints(minWidth: 28, minHeight: 28),
                  tooltip: 'Remove Trigger',
                  onPressed: () {
                    setState(() {
                      _triggers.removeAt(index);
                    });
                  },
                ),
              ],
            ),
            if (hasPermissions) ...[
              const SizedBox(height: 6),
              _buildTriggerPermissionChips(desc),
            ],
          ],
        ),
      ),
    );
  }

  void _openTriggerConfigSheet(int index) {
    final palette = HubPalette.of(context);
    HubLayout.showAdaptiveSheet<void>(
      context,
      maxWidth: 540,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          if (index >= _triggers.length) {
            return const SizedBox.shrink();
          }
          final trigger = _triggers[index];
          final desc = _registry.getDescriptor(trigger.type);
          final summary = _registry.summarizeTrigger(trigger);

          void updateState(VoidCallback fn) {
            setSheetState(fn);
            setState(() {});
          }

          return Padding(
            padding: EdgeInsets.only(
              left: 16,
              right: 16,
              top: 14,
              bottom: MediaQuery.of(ctx).viewInsets.bottom + 16,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        _iconForTrigger(desc?.iconKey ?? 'timer'),
                        size: 20,
                        color: palette.accentFg,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              desc?.displayName ?? trigger.type,
                              style: TextStyle(
                                fontSize: 15.5,
                                fontWeight: FontWeight.w700,
                                color: palette.textPrimary,
                              ),
                            ),
                            Text(
                              summary,
                              style: TextStyle(
                                fontSize: 11.5,
                                color: palette.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Switch(
                        value: trigger.isEnabled,
                        onChanged: (val) => updateState(() {
                          _triggers[index] = trigger.copyWith(isEnabled: val);
                        }),
                      ),
                    ],
                  ),
                  if (desc != null &&
                      (desc.requiredPermissions.isNotEmpty ||
                          desc.optionalPermissions.isNotEmpty)) ...[
                    const SizedBox(height: 8),
                    _buildTriggerPermissionChips(
                      desc,
                      onAfterPermissionTap: () => setSheetState(() {}),
                    ),
                  ],
                  if (desc != null) ...[
                    Divider(height: 20, color: palette.borderSubtle),
                    ...desc.configFields.map((field) {
                      return _buildConfigFieldWidget(
                        index,
                        trigger,
                        field,
                        onMutated: () => setSheetState(() {}),
                      );
                    }),
                    const SizedBox(height: 6),
                    _buildTriggerGuardrailsRow(
                      index,
                      trigger,
                      desc,
                      onMutated: () => setSheetState(() {}),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Align(
                    alignment: Alignment.centerRight,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: palette.filledPrimaryBg,
                        foregroundColor: palette.filledPrimaryFg,
                      ),
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('Done'),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildTriggerPermissionChips(
    TriggerDescriptor desc, {
    VoidCallback? onAfterPermissionTap,
  }) {
    final palette = HubPalette.of(context);
    final allPerms = [
      ...desc.requiredPermissions.map((p) => (perm: p, required: true)),
      ...desc.optionalPermissions.map((p) => (perm: p, required: false)),
    ];
    return Wrap(
      spacing: 6,
      runSpacing: 4,
      children: allPerms.map((entry) {
        final granted = _permissionStatus[entry.perm] ?? false;
        final fg = granted
            ? palette.successFg
            : (entry.required ? palette.warningFg : palette.infoFg);
        final bg = granted
            ? palette.successBg
            : (entry.required ? palette.warningBg : palette.infoBg);

        return MicroMetaPill(
          icon: granted
              ? Icons.check_circle_rounded
              : Icons.warning_amber_rounded,
          label: granted
              ? '${entry.perm.displayName}: Ready'
              : '${entry.perm.displayName}: ${entry.required ? "Grant" : "Optional"}',
          fg: fg,
          bg: bg,
          onTap: () async {
            await _requestTriggerPermission(entry.perm);
            onAfterPermissionTap?.call();
          },
        );
      }).toList(),
    );
  }

  void _updateTriggerConfig(
    int index,
    RoutineTrigger trigger,
    String key,
    dynamic value, {
    VoidCallback? onMutated,
  }) {
    final nextConfig = Map<String, dynamic>.from(trigger.config);
    nextConfig[key] = value;
    setState(() {
      _triggers[index] = trigger.copyWith(config: nextConfig);
    });
    onMutated?.call();
  }

  Widget _buildConfigFieldWidget(
    int index,
    RoutineTrigger trigger,
    TriggerConfigField field, {
    VoidCallback? onMutated,
  }) {
    final palette = HubPalette.of(context);
    switch (field.fieldType) {
      case TriggerFieldType.intSlider:
        final minVal = (field.min ?? 0).toDouble();
        final maxVal = (field.max ?? 120).toDouble();
        final curVal = JsonHelpers.asInt(
          trigger.config[field.key],
          fallback: JsonHelpers.asInt(field.defaultValue, fallback: 30),
        ).toDouble().clamp(minVal, maxVal);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${field.label}: ${curVal.round()}',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: palette.textPrimary,
              ),
            ),
            Slider(
              value: curVal,
              min: minVal,
              max: maxVal,
              divisions: field.divisions,
              label: '${curVal.round()}',
              onChanged: (v) => _updateTriggerConfig(
                index,
                trigger,
                field.key,
                v.round(),
                onMutated: onMutated,
              ),
            ),
          ],
        );

      case TriggerFieldType.timeOfDay:
        final hour = JsonHelpers.asInt(trigger.config['daily_hour'], fallback: 9);
        final min =
            JsonHelpers.asInt(trigger.config['daily_minute'], fallback: 0);
        return ListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          leading: Icon(Icons.alarm_rounded, size: 19, color: palette.accentFg),
          title: Text(
            '${field.label}: ${hour.toString().padLeft(2, '0')}:${min.toString().padLeft(2, '0')}',
            style: TextStyle(fontSize: 13, color: palette.textPrimary),
          ),
          trailing: OutlinedButton(
            onPressed: () async {
              final picked = await showTimePicker(
                context: context,
                initialTime: TimeOfDay(hour: hour, minute: min),
              );
              if (picked != null) {
                final nextConfig = Map<String, dynamic>.from(trigger.config);
                nextConfig['daily_hour'] = picked.hour;
                nextConfig['daily_minute'] = picked.minute;
                setState(() {
                  _triggers[index] = trigger.copyWith(config: nextConfig);
                });
                onMutated?.call();
              }
            },
            child: const Text('Change'),
          ),
        );

      case TriggerFieldType.toggle:
        final val = JsonHelpers.asBool(
          trigger.config[field.key],
          fallback: JsonHelpers.asBool(field.defaultValue, fallback: false),
        );
        return SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: Text(
            field.label,
            style: TextStyle(fontSize: 12.5, color: palette.textPrimary),
          ),
          subtitle: field.helperText != null
              ? Text(
                  field.helperText!,
                  style: TextStyle(fontSize: 11, color: palette.textSecondary),
                )
              : null,
          value: val,
          onChanged: (v) => _updateTriggerConfig(
            index,
            trigger,
            field.key,
            v,
            onMutated: onMutated,
          ),
        );

      case TriggerFieldType.singleSelect:
        final current = JsonHelpers.asOptionalText(trigger.config[field.key]) ??
            (field.defaultValue?.toString() ??
                (field.options.isNotEmpty ? field.options.first.value : ''));
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: DropdownButtonFormField<String>(
            isExpanded: true,
            value: field.options.any((o) => o.value == current)
                ? current
                : (field.options.isNotEmpty ? field.options.first.value : null),
            decoration: palette.inputDecoration(
              labelText: field.label,
              helperText: field.helperText,
            ),
            items: field.options
                .map((o) => DropdownMenuItem(
                      value: o.value,
                      child: Text(o.label, overflow: TextOverflow.ellipsis),
                    ))
                .toList(),
            onChanged: (val) {
              if (val != null) {
                _updateTriggerConfig(
                  index,
                  trigger,
                  field.key,
                  val,
                  onMutated: onMutated,
                );
              }
            },
          ),
        );

      case TriggerFieldType.text:
      case TriggerFieldType.intInput:
        final current = JsonHelpers.asString(trigger.config[field.key]) ?? '';
        final useRegex =
            JsonHelpers.asBool(trigger.config['use_regex'], fallback: false);
        final regexErr =
            useRegex ? TriggerRegistry.validateRegex(current) : null;
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: TextFormField(
            key: ValueKey('field_${trigger.id}_${field.key}_$useRegex'),
            initialValue: current,
            style: TextStyle(fontSize: 13, color: palette.textPrimary),
            decoration: palette.inputDecoration(
              labelText: field.label,
              hintText: field.hintText,
              helperText: field.helperText,
              errorText: regexErr,
            ),
            onChanged: (val) => _updateTriggerConfig(
              index,
              trigger,
              field.key,
              val,
              onMutated: onMutated,
            ),
          ),
        );

      case TriggerFieldType.appPackageList:
        final pkgs = JsonHelpers.asStringList(trigger.config[field.key]);
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      field.label,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: palette.textPrimary,
                      ),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () => _pickInstalledAppsForTrigger(
                      index,
                      trigger,
                      field.key,
                      onMutated: onMutated,
                    ),
                    icon: const Icon(Icons.apps_rounded, size: 16),
                    label: const Text('Pick Apps'),
                  ),
                ],
              ),
              if (pkgs.isEmpty)
                Text(
                  'All apps allowed (tap Pick Apps to filter specific apps)',
                  style: TextStyle(fontSize: 11, color: palette.textSecondary),
                )
              else
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: pkgs.map((pkg) {
                    return InputChip(
                      label: Text(pkg, style: const TextStyle(fontSize: 11)),
                      onDeleted: () {
                        final updated = List<String>.from(pkgs)..remove(pkg);
                        _updateTriggerConfig(
                          index,
                          trigger,
                          field.key,
                          updated,
                          onMutated: onMutated,
                        );
                      },
                    );
                  }).toList(),
                ),
            ],
          ),
        );
    }
  }

  Widget _buildTriggerGuardrailsRow(
    int index,
    RoutineTrigger trigger,
    TriggerDescriptor desc, {
    VoidCallback? onMutated,
  }) {
    final palette = HubPalette.of(context);
    final hasWindow =
        trigger.activeHourStart != null && trigger.activeHourEnd != null;
    final startH = trigger.activeHourStart ?? 9;
    final endH = trigger.activeHourEnd ?? 21;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (!desc.isTimeBased) ...[
          Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<int>(
                  isExpanded: true,
                  value: [0, 15, 30, 60, 120, 300]
                          .contains(trigger.cooldownSeconds)
                      ? trigger.cooldownSeconds
                      : 30,
                  decoration: palette.inputDecoration(labelText: 'Cooldown'),
                  items: const [
                    DropdownMenuItem(
                        value: 0,
                        child: Text('No cooldown',
                            overflow: TextOverflow.ellipsis)),
                    DropdownMenuItem(
                        value: 15,
                        child: Text('15 seconds',
                            overflow: TextOverflow.ellipsis)),
                    DropdownMenuItem(
                        value: 30,
                        child: Text('30 seconds',
                            overflow: TextOverflow.ellipsis)),
                    DropdownMenuItem(
                        value: 60,
                        child:
                            Text('1 minute', overflow: TextOverflow.ellipsis)),
                    DropdownMenuItem(
                        value: 120,
                        child: Text('2 minutes',
                            overflow: TextOverflow.ellipsis)),
                    DropdownMenuItem(
                        value: 300,
                        child: Text('5 minutes',
                            overflow: TextOverflow.ellipsis)),
                  ],
                  onChanged: (val) {
                    if (val != null) {
                      setState(() {
                        _triggers[index] =
                            trigger.copyWith(cooldownSeconds: val);
                      });
                      onMutated?.call();
                    }
                  },
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: DropdownButtonFormField<TriggerQueuePolicy>(
                  isExpanded: true,
                  value: trigger.queuePolicy,
                  decoration:
                      palette.inputDecoration(labelText: 'Burst / Queue'),
                  items: TriggerQueuePolicy.values
                      .map((p) => DropdownMenuItem(
                            value: p,
                            child: Text(
                              p.label,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ))
                      .toList(),
                  onChanged: (val) {
                    if (val != null) {
                      setState(() {
                        _triggers[index] = trigger.copyWith(queuePolicy: val);
                      });
                      onMutated?.call();
                    }
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
        ],
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: Text(
            hasWindow
                ? 'Active Window: ${startH.toString().padLeft(2, '0')}:00 – ${endH.toString().padLeft(2, '0')}:00'
                : 'Restrict Active Hours Window',
            style: TextStyle(fontSize: 12.5, color: palette.textPrimary),
          ),
          value: hasWindow,
          onChanged: (enabled) {
            setState(() {
              if (enabled) {
                _triggers[index] = trigger.copyWith(
                  activeHourStart: 9,
                  activeHourEnd: 21,
                );
              } else {
                _triggers[index] = trigger.copyWith(clearActiveWindow: true);
              }
            });
            onMutated?.call();
          },
        ),
        if (hasWindow)
          RangeSlider(
            values: RangeValues(startH.toDouble(), endH.toDouble()),
            min: 0,
            max: 24,
            divisions: 24,
            labels: RangeLabels('${startH}h', '${endH}h'),
            onChanged: (vals) {
              setState(() {
                _triggers[index] = trigger.copyWith(
                  activeHourStart: vals.start.round(),
                  activeHourEnd: vals.end.round(),
                );
              });
              onMutated?.call();
            },
          ),
      ],
    );
  }

  Future<void> _pickInstalledAppsForTrigger(
    int index,
    RoutineTrigger trigger,
    String configKey, {
    VoidCallback? onMutated,
  }) async {
    final palette = HubPalette.of(context);
    final current = JsonHelpers.asStringList(trigger.config[configKey]).toSet();
    final apps = await AppLauncherService().getInstalledApps();
    if (!mounted) return;

    final customCtrl = TextEditingController();
    var search = '';
    final selected = Set<String>.from(current);

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final filtered = apps.where((app) {
            if (search.trim().isEmpty) return true;
            final q = search.toLowerCase();
            return app.name.toLowerCase().contains(q) ||
                app.packageName.toLowerCase().contains(q);
          }).toList();

          return AlertDialog(
            title: const Text('Select Target Apps'),
            content: SizedBox(
              width: 460,
              height: 380,
              child: Column(
                children: [
                  TextField(
                    decoration: palette.inputDecoration(
                      prefixIcon: const Icon(Icons.search_rounded, size: 18),
                      hintText: 'Search installed apps...',
                    ),
                    onChanged: (v) => setDialogState(() => search = v),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: customCtrl,
                          decoration: palette.inputDecoration(
                            hintText: 'Or enter package (e.g. com.whatsapp)',
                          ),
                        ),
                      ),
                      IconButton(
                        icon: Icon(Icons.add_circle_outline,
                            color: palette.accentFg),
                        onPressed: () {
                          final pkg = customCtrl.text.trim();
                          if (pkg.isNotEmpty) {
                            setDialogState(() {
                              selected.add(pkg);
                              customCtrl.clear();
                            });
                          }
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: filtered.isEmpty
                        ? Center(
                            child: Text(
                              'No installed apps found. You can add package IDs manually above.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                  fontSize: 12, color: palette.textSecondary),
                            ),
                          )
                        : ListView.builder(
                            itemCount: filtered.length,
                            itemBuilder: (_, i) {
                              final app = filtered[i];
                              final checked =
                                  selected.contains(app.packageName);
                              return CheckboxListTile(
                                dense: true,
                                value: checked,
                                title: Text(app.name,
                                    style: const TextStyle(fontSize: 13)),
                                subtitle: Text(app.packageName,
                                    style: const TextStyle(fontSize: 11)),
                                onChanged: (v) {
                                  setDialogState(() {
                                    if (v == true) {
                                      selected.add(app.packageName);
                                    } else {
                                      selected.remove(app.packageName);
                                    }
                                  });
                                },
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: palette.filledPrimaryBg,
                  foregroundColor: palette.filledPrimaryFg,
                ),
                onPressed: () => Navigator.pop(ctx, true),
                child: Text('Apply (${selected.length})'),
              ),
            ],
          );
        },
      ),
    );
    customCtrl.dispose();

    if (confirmed == true) {
      _updateTriggerConfig(
        index,
        trigger,
        configKey,
        selected.toList()..sort(),
        onMutated: onMutated,
      );
    }
  }

  void _showAddTriggerSheet() {
    final palette = HubPalette.of(context);
    final descriptors = _registry.getAllDescriptors();
    HubLayout.showAdaptiveSheet<void>(
      context,
      maxWidth: 480,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Add Routine Trigger',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: palette.textPrimary,
                ),
              ),
              const SizedBox(height: 8),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: descriptors.length,
                  itemBuilder: (_, i) {
                    final desc = descriptors[i];
                    return ListTile(
                      dense: true,
                      leading: Icon(
                        _iconForTrigger(desc.iconKey),
                        color: palette.accentFg,
                      ),
                      title: Text(
                        desc.displayName,
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          color: palette.textPrimary,
                        ),
                      ),
                      subtitle: Text(
                        desc.description,
                        style: TextStyle(
                          fontSize: 12,
                          color: palette.textSecondary,
                        ),
                      ),
                      onTap: () {
                        Navigator.pop(ctx);
                        setState(() {
                          _triggers
                              .add(_registry.createDefaultTrigger(desc.typeId));
                        });
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openTriggerSimulator() {
    final palette = HubPalette.of(context);
    final descriptors = _registry.getAllDescriptors();
    String selectedType = _triggers.isNotEmpty
        ? _triggers.first.type
        : BuiltinTriggerTypes.newNotification;
    bool simulateUserActive = false;
    TriggerSimulationResult? result;

    final Map<String, TextEditingController> fieldControllers = {};
    void resetControllersForType(String typeId) {
      for (final c in fieldControllers.values) {
        c.dispose();
      }
      fieldControllers.clear();
      final desc = _registry.getDescriptor(typeId);
      if (desc != null) {
        for (final pf in desc.payloadFields) {
          fieldControllers[pf.key] = TextEditingController(text: pf.example);
        }
      }
    }

    resetControllersForType(selectedType);

    HubLayout.showAdaptiveSheet<void>(
      context,
      maxWidth: 540,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.78,
            maxChildSize: 0.94,
            builder: (_, scrollController) {
              return Padding(
                padding: EdgeInsets.only(
                  left: 16,
                  right: 16,
                  top: 14,
                  bottom: MediaQuery.of(ctx).viewInsets.bottom + 16,
                ),
                child: ListView(
                  controller: scrollController,
                  children: [
                    Text(
                      'Trigger Simulator (Dry-Run)',
                      style: TextStyle(
                        fontSize: 16.5,
                        fontWeight: FontWeight.w700,
                        color: palette.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Test filter matching, active window, active-user policy, and {{trigger.*}} prompt rendering without waiting for a real event.',
                      style: TextStyle(
                        fontSize: 12,
                        color: palette.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      isExpanded: true,
                      value: selectedType,
                      decoration: palette.inputDecoration(
                        labelText: 'Simulated Event Type',
                      ),
                      items: descriptors
                          .map((d) => DropdownMenuItem(
                                value: d.typeId,
                                child: Text(
                                  '${d.displayName} (${d.typeId})',
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ))
                          .toList(),
                      onChanged: (val) {
                        if (val != null) {
                          setSheetState(() {
                            selectedType = val;
                            resetControllersForType(val);
                            result = null;
                          });
                        }
                      },
                    ),
                    const SizedBox(height: 10),
                    ...fieldControllers.entries.map((entry) {
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: TextField(
                          controller: entry.value,
                          style: TextStyle(
                              fontSize: 13, color: palette.textPrimary),
                          decoration:
                              palette.inputDecoration(labelText: entry.key),
                        ),
                      );
                    }),
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        'Simulate User Actively Touching Screen',
                        style: TextStyle(
                          fontSize: 13,
                          color: palette.textPrimary,
                        ),
                      ),
                      value: simulateUserActive,
                      onChanged: (v) =>
                          setSheetState(() => simulateUserActive = v),
                    ),
                    const SizedBox(height: 8),
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: palette.filledPrimaryBg,
                        foregroundColor: palette.filledPrimaryFg,
                      ),
                      onPressed: () {
                        final routine = _buildRoutineFromForm();
                        final payload = <String, dynamic>{
                          for (final e in fieldControllers.entries)
                            e.key: e.value.text,
                        };
                        final event = TriggerEvent(
                          triggerType: selectedType,
                          payload: payload,
                        );
                        setSheetState(() {
                          result = _registry.simulateEvaluation(
                            routine,
                            event,
                            isUserActive: simulateUserActive,
                          );
                        });
                      },
                      icon: const Icon(Icons.play_circle_outline_rounded),
                      label: const Text('Run Simulation'),
                    ),
                    if (result != null) ...[
                      const SizedBox(height: 14),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: result!.matched
                              ? palette.successBg
                              : palette.warningBg,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: result!.matched
                                ? palette.successFg
                                : palette.warningFg,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              result!.matched ? 'MATCHED' : 'DID NOT MATCH',
                              style: TextStyle(
                                fontWeight: FontWeight.w800,
                                color: result!.matched
                                    ? palette.successFg
                                    : palette.warningFg,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              result!.reason,
                              style: TextStyle(
                                fontSize: 12.5,
                                color: palette.textPrimary,
                              ),
                            ),
                            Divider(height: 16, color: palette.borderSubtle),
                            Text(
                              'Per-Trigger Trace:',
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 12,
                                color: palette.textPrimary,
                              ),
                            ),
                            ...result!.triggerEvaluations.map(
                              (line) => Text(
                                '• $line',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: palette.textPrimary,
                                ),
                              ),
                            ),
                            Divider(height: 16, color: palette.borderSubtle),
                            Text(
                              'Rendered Goal Prompt:',
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 12,
                                color: palette.textPrimary,
                              ),
                            ),
                            Text(
                              result!.renderedGoalPrompt,
                              style: TextStyle(
                                fontSize: 11.5,
                                color: palette.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              'Injected TRIGGER EVENT Block:',
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 12,
                                color: palette.textPrimary,
                              ),
                            ),
                            Text(
                              result!.triggerContextBlock,
                              style: TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 11,
                                color: palette.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              );
            },
          );
        },
      ),
    ).whenComplete(() {
      for (final c in fieldControllers.values) {
        c.dispose();
      }
    });
  }

  Widget _buildJsonEditor() {
    final palette = HubPalette.of(context);
    return Column(
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          decoration: BoxDecoration(
            color: palette.surfaceHeader,
            border: Border(bottom: BorderSide(color: palette.borderSubtle)),
          ),
          child: Row(
            children: [
              Icon(Icons.code_rounded, size: 17, color: palette.accentFg),
              const SizedBox(width: 8),
              Text(
                'Raw Routine JSON',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                  color: palette.textPrimary,
                ),
              ),
              const Spacer(),
              TextButton.icon(
                icon: const Icon(Icons.format_align_left_rounded, size: 15),
                label: const Text('Format', style: TextStyle(fontSize: 12)),
                onPressed: _syncFormToJson,
              ),
              IconButton(
                icon: Icon(Icons.copy_rounded,
                    size: 17, color: palette.textSecondary),
                tooltip: 'Copy JSON',
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: _jsonController.text));
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Copied JSON to clipboard')),
                  );
                },
              ),
            ],
          ),
        ),
        if (_jsonError != null)
          Container(
            padding: const EdgeInsets.all(10),
            color: palette.dangerBg,
            child: Row(
              children: [
                Icon(Icons.error_outline_rounded,
                    color: palette.dangerFg, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'JSON Error: $_jsonError',
                    style: TextStyle(
                      color: palette.dangerFg,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(
              controller: _jsonController,
              maxLines: null,
              expands: true,
              textAlignVertical: TextAlignVertical.top,
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 12.5,
                color: palette.textPrimary,
              ),
              decoration: palette.inputDecoration(
                hintText: '{\n  "name": "..."\n}',
              ),
              onChanged: (_) {
                try {
                  jsonDecode(_jsonController.text);
                  setState(() => _jsonError = null);
                } catch (e) {
                  setState(() => _jsonError = e.toString());
                }
              },
            ),
          ),
        ),
      ],
    );
  }
}
