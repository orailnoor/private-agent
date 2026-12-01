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
  RoutineActiveUserPolicy _activeUserPolicy = RoutineActiveUserPolicy.postpone5m;
  List<RoutineTrigger> _triggers = [];
  int _maxSteps = 10;
  int _timeoutSeconds = 180;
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
      _activeUserPolicy = r.activeUserPolicy;
      _triggers = r.effectiveTriggers.map((t) => t.copyWith()).toList();
      _maxSteps = r.guardrails.maxStepsPerRun;
      _timeoutSeconds = r.guardrails.maxDurationSeconds;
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
          _activeUserPolicy = r.activeUserPolicy;
          _triggers = r.effectiveTriggers.map((t) => t.copyWith()).toList();
          _maxSteps = r.guardrails.maxStepsPerRun;
          _timeoutSeconds = r.guardrails.maxDurationSeconds;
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
        maxDurationSeconds: _timeoutSeconds,
        pauseOnConsecutiveFailures: _pauseOnFailures,
      ),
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
        for (final key in ['title_filter', 'text_filter', 'caller_filter', 'sender_filter', 'body_filter']) {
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
      final missing = required
          .where((p) => _permissionStatus[p] == false)
          .toList();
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
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.routineToEdit == null
            ? 'New Autonomous Routine'
            : 'Edit Routine'),
        bottom: TabBar(
          controller: _tabController,
          tabs: const [
            Tab(icon: Icon(Icons.tune_rounded), text: 'Visual Form'),
            Tab(icon: Icon(Icons.code_rounded), text: 'JSON Code'),
          ],
        ),
        actions: [
          IconButton(
            onPressed: _openTriggerSimulator,
            icon: const Icon(Icons.science_outlined),
            tooltip: 'Test / Simulate Trigger',
          ),
          IconButton(
            onPressed: _save,
            icon: const Icon(Icons.check_rounded),
            tooltip: 'Save Routine',
          ),
        ],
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
    return Form(
      key: _formKey,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (widget.routineToEdit == null) ...[
            const Text(
              'Quick Starter Templates',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
            ),
            const SizedBox(height: 8),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: _quickTemplates.map((tmpl) {
                  return Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ActionChip(
                      avatar: const Icon(Icons.bolt_rounded, size: 16),
                      label: Text(tmpl['name'] as String),
                      onPressed: () {
                        final buildTriggers =
                            tmpl['triggers'] as List<RoutineTrigger> Function();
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
            const SizedBox(height: 16),
          ],

          // Name & Description
          TextFormField(
            controller: _nameController,
            decoration: const InputDecoration(
              labelText: 'Routine Name *',
              hintText: 'e.g. WhatsApp Auto-Responder',
              prefixIcon: Icon(Icons.repeat_rounded),
              border: OutlineInputBorder(),
            ),
            validator: (v) =>
                v == null || v.trim().isEmpty ? 'Name is required' : null,
          ),
          const SizedBox(height: 12),

          TextFormField(
            controller: _descController,
            decoration: const InputDecoration(
              labelText: 'Short Description',
              hintText: 'What does this routine accomplish?',
              prefixIcon: Icon(Icons.description_outlined),
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 20),

          // Linked Persona & Unlock Skill
          Card(
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Agent Identity & Pre-flight',
                      style:
                          TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    isExpanded: true,
                    value: _allPersonas.any((p) => p.id == _selectedPersonaId)
                        ? _selectedPersonaId
                        : (_allPersonas.isNotEmpty
                            ? _allPersonas.first.id
                            : null),
                    decoration: const InputDecoration(
                      labelText: 'Linked Persona *',
                      helperText:
                          'Scopes instructions and allowed custom skills',
                      border: OutlineInputBorder(),
                    ),
                    items: _allPersonas.map((p) {
                      return DropdownMenuItem(
                        value: p.id,
                        child: Text(
                          '${p.name} (${p.id})',
                          overflow: TextOverflow.ellipsis,
                        ),
                      );
                    }).toList(),
                    onChanged: (val) {
                      if (val != null) setState(() => _selectedPersonaId = val);
                    },
                  ),
                  const SizedBox(height: 16),
                  DropdownButtonFormField<String?>(
                    isExpanded: true,
                    value: _selectedUnlockSkillId,
                    decoration: const InputDecoration(
                      labelText: 'Pre-execution Unlock Skill (Optional)',
                      helperText:
                          'Replays if phone screen is locked before running',
                      border: OutlineInputBorder(),
                    ),
                    items: [
                      const DropdownMenuItem<String?>(
                        value: null,
                        child: Text(
                          'None (Screen must be unlocked)',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      ..._allSkills.map((s) {
                        return DropdownMenuItem<String?>(
                          value: s.id,
                          child: Text(
                            'Skill: ${s.name}',
                            overflow: TextOverflow.ellipsis,
                          ),
                        );
                      }),
                    ],
                    onChanged: (val) {
                      setState(() => _selectedUnlockSkillId = val);
                    },
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),

          // Goal Prompt & Success Criteria
          Card(
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Task Objectives & Success Criteria',
                      style:
                          TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _goalController,
                    maxLines: 3,
                    decoration: const InputDecoration(
                      labelText: 'Goal & Instructions *',
                      hintText:
                          'Check WhatsApp for unread messages or handle {{trigger.sender}}...',
                      border: OutlineInputBorder(),
                    ),
                    validator: (v) => v == null || v.trim().isEmpty
                        ? 'Goal prompt is required'
                        : null,
                  ),
                  _buildPayloadVariableHints(),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _criteriaController,
                    maxLines: 2,
                    decoration: const InputDecoration(
                      labelText: 'Terminal Success Criteria *',
                      helperText:
                          'Evaluated by LLM on screen dump to determine completion',
                      hintText:
                          'All unread messages checked/replied and navigated back to chat list.',
                      border: OutlineInputBorder(),
                    ),
                    validator: (v) => v == null || v.trim().isEmpty
                        ? 'Success criteria is required'
                        : null,
                  ),
                  const SizedBox(height: 16),
                  const Text('Execution & Approval Mode:',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 8),
                  SegmentedButton<RoutineExecutionMode>(
                    segments: const [
                      ButtonSegment(
                        value: RoutineExecutionMode.autonomous,
                        label: Text('Full Auto'),
                        icon: Icon(Icons.bolt_rounded),
                      ),
                      ButtonSegment(
                        value: RoutineExecutionMode.supervised,
                        label: Text('Supervised'),
                        icon: Icon(Icons.verified_user_rounded),
                      ),
                    ],
                    selected: {_executionMode},
                    onSelectionChanged: (val) {
                      setState(() => _executionMode = val.first);
                    },
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),

          // Multi-Trigger Builder Card
          _buildTriggersBuilderCard(),
          const SizedBox(height: 20),

          // Active User Gating Policy & Guardrails
          Card(
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Active-User Policy & Guardrails',
                      style:
                          TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                  const SizedBox(height: 8),
                  const Text(
                    'When user is actively touching the phone:',
                    style: TextStyle(fontSize: 12.5, color: Colors.grey),
                  ),
                  const SizedBox(height: 8),
                  SegmentedButton<RoutineActiveUserPolicy>(
                    segments: const [
                      ButtonSegment(
                        value: RoutineActiveUserPolicy.postpone5m,
                        label: Text('Postpone 5m'),
                      ),
                      ButtonSegment(
                        value: RoutineActiveUserPolicy.skip,
                        label: Text('Skip'),
                      ),
                      ButtonSegment(
                        value: RoutineActiveUserPolicy.runImmediately,
                        label: Text('Run Now'),
                      ),
                    ],
                    selected: {_activeUserPolicy},
                    onSelectionChanged: (val) {
                      setState(() => _activeUserPolicy = val.first);
                    },
                  ),
                  const Divider(height: 24),
                  Text('Max Steps per Run: $_maxSteps steps'),
                  Slider(
                    value: _maxSteps.toDouble(),
                    min: 5,
                    max: 25,
                    divisions: 20,
                    label: '$_maxSteps steps',
                    onChanged: (v) => setState(() => _maxSteps = v.round()),
                  ),
                  const SizedBox(height: 8),
                  Text('Timeout: $_timeoutSeconds seconds'),
                  Slider(
                    value: _timeoutSeconds.toDouble(),
                    min: 60,
                    max: 300,
                    divisions: 8,
                    label: '${_timeoutSeconds}s',
                    onChanged: (v) =>
                        setState(() => _timeoutSeconds = v.round()),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: _openTriggerSimulator,
            icon: const Icon(Icons.science_outlined),
            label: const Text('Test / Simulate Trigger (Dry-Run)'),
          ),
          const SizedBox(height: 32),
        ],
      ),
    );
  }

  Widget _buildPayloadVariableHints() {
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
        spacing: 6,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          const Text(
            'Insert trigger var:',
            style: TextStyle(fontSize: 11, color: Colors.grey),
          ),
          ...fields.map((f) {
            final token = '{{trigger.${f.key}}}';
            return ActionChip(
              label: Text(token, style: const TextStyle(fontSize: 10.5)),
              visualDensity: VisualDensity.compact,
              tooltip: '${f.description} (e.g. ${f.example})',
              onPressed: () {
                final text = _goalController.text;
                final suffix = text.isEmpty || text.endsWith(' ') ? '' : ' ';
                _goalController.text = '$text$suffix$token';
                _goalController.selection = TextSelection.fromPosition(
                  TextPosition(offset: _goalController.text.length),
                );
              },
            );
          }),
        ],
      ),
    );
  }

  Widget _buildTriggersBuilderCard() {
    return Card(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Triggers (OR Match)',
                        style: TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 14),
                      ),
                      Text(
                        'Any enabled trigger below can start this routine',
                        style: TextStyle(fontSize: 11.5, color: Colors.grey),
                      ),
                    ],
                  ),
                ),
                FilledButton.tonalIcon(
                  onPressed: _showAddTriggerSheet,
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text('Add Trigger'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (_triggers.isEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Colors.grey.withOpacity(0.08),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Text(
                  'No automatic triggers attached. Routine can still be run manually or via Telegram (/run).',
                  style: TextStyle(fontSize: 12.5, color: Colors.grey),
                ),
              )
            else
              ...List.generate(_triggers.length, (idx) {
                return _buildSingleTriggerCard(idx, _triggers[idx]);
              }),
          ],
        ),
      ),
    );
  }

  Widget _buildSingleTriggerCard(int index, RoutineTrigger trigger) {
    final desc = _registry.getDescriptor(trigger.type);
    final summary = _registry.summarizeTrigger(trigger);

    return Container(
      key: ValueKey('trigger_card_${trigger.id}'),
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: trigger.isEnabled
              ? Theme.of(context).colorScheme.primary.withOpacity(0.35)
              : Colors.grey.withOpacity(0.3),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                _iconForTrigger(desc?.iconKey ?? 'timer'),
                size: 20,
                color: trigger.isEnabled
                    ? Theme.of(context).colorScheme.primary
                    : Colors.grey,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      desc?.displayName ?? trigger.type,
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 13.5,
                      ),
                    ),
                    Text(
                      summary,
                      style: const TextStyle(fontSize: 11.5, color: Colors.grey),
                    ),
                  ],
                ),
              ),
              Switch(
                value: trigger.isEnabled,
                onChanged: (val) {
                  setState(() {
                    _triggers[index] = trigger.copyWith(isEnabled: val);
                  });
                },
              ),
              IconButton(
                icon: const Icon(Icons.delete_outline_rounded,
                    size: 18, color: Colors.redAccent),
                tooltip: 'Remove Trigger',
                onPressed: () {
                  setState(() {
                    _triggers.removeAt(index);
                  });
                },
              ),
            ],
          ),
          if (desc != null &&
              (desc.requiredPermissions.isNotEmpty ||
                  desc.optionalPermissions.isNotEmpty)) ...[
            const SizedBox(height: 6),
            _buildTriggerPermissionChips(desc),
          ],
          if (trigger.isEnabled && desc != null) ...[
            const Divider(height: 16),
            ...desc.configFields.map((field) {
              return _buildConfigFieldWidget(index, trigger, field);
            }),
            const SizedBox(height: 8),
            _buildTriggerGuardrailsRow(index, trigger, desc),
          ],
        ],
      ),
    );
  }

  Widget _buildTriggerPermissionChips(TriggerDescriptor desc) {
    final allPerms = [
      ...desc.requiredPermissions.map((p) => (perm: p, required: true)),
      ...desc.optionalPermissions.map((p) => (perm: p, required: false)),
    ];
    return Wrap(
      spacing: 6,
      runSpacing: 4,
      children: allPerms.map((entry) {
        final granted = _permissionStatus[entry.perm] ?? false;
        return ActionChip(
          avatar: Icon(
            granted ? Icons.check_circle_rounded : Icons.warning_amber_rounded,
            size: 14,
            color: granted
                ? Colors.green
                : (entry.required ? Colors.orange : Colors.blueGrey),
          ),
          label: Text(
            granted
                ? '${entry.perm.displayName}: Ready'
                : '${entry.perm.displayName}: ${entry.required ? "Grant" : "Optional"}',
            style: const TextStyle(fontSize: 11),
          ),
          visualDensity: VisualDensity.compact,
          onPressed: () => _requestTriggerPermission(entry.perm),
        );
      }).toList(),
    );
  }

  void _updateTriggerConfig(
    int index,
    RoutineTrigger trigger,
    String key,
    dynamic value,
  ) {
    final nextConfig = Map<String, dynamic>.from(trigger.config);
    nextConfig[key] = value;
    setState(() {
      _triggers[index] = trigger.copyWith(config: nextConfig);
    });
  }

  Widget _buildConfigFieldWidget(
    int index,
    RoutineTrigger trigger,
    TriggerConfigField field,
  ) {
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
            Text('${field.label}: ${curVal.round()}',
                style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500)),
            Slider(
              value: curVal,
              min: minVal,
              max: maxVal,
              divisions: field.divisions,
              label: '${curVal.round()}',
              onChanged: (v) =>
                  _updateTriggerConfig(index, trigger, field.key, v.round()),
            ),
          ],
        );

      case TriggerFieldType.timeOfDay:
        final hour = JsonHelpers.asInt(trigger.config['daily_hour'], fallback: 9);
        final min = JsonHelpers.asInt(trigger.config['daily_minute'], fallback: 0);
        return ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.alarm_rounded, size: 20),
          title: Text(
            '${field.label}: ${hour.toString().padLeft(2, '0')}:${min.toString().padLeft(2, '0')}',
            style: const TextStyle(fontSize: 13),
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
          title: Text(field.label, style: const TextStyle(fontSize: 12.5)),
          subtitle: field.helperText != null
              ? Text(field.helperText!, style: const TextStyle(fontSize: 11))
              : null,
          value: val,
          onChanged: (v) =>
              _updateTriggerConfig(index, trigger, field.key, v),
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
            decoration: InputDecoration(
              labelText: field.label,
              helperText: field.helperText,
              isDense: true,
              border: const OutlineInputBorder(),
            ),
            items: field.options
                .map((o) => DropdownMenuItem(
                      value: o.value,
                      child: Text(o.label, overflow: TextOverflow.ellipsis),
                    ))
                .toList(),
            onChanged: (val) {
              if (val != null) {
                _updateTriggerConfig(index, trigger, field.key, val);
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
            decoration: InputDecoration(
              labelText: field.label,
              hintText: field.hintText,
              helperText: field.helperText,
              errorText: regexErr,
              isDense: true,
              border: const OutlineInputBorder(),
            ),
            onChanged: (val) =>
                _updateTriggerConfig(index, trigger, field.key, val),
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
                      style: const TextStyle(
                          fontSize: 12.5, fontWeight: FontWeight.w500),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () =>
                        _pickInstalledAppsForTrigger(index, trigger, field.key),
                    icon: const Icon(Icons.apps_rounded, size: 16),
                    label: const Text('Pick Apps'),
                  ),
                ],
              ),
              if (pkgs.isEmpty)
                const Text(
                  'All apps allowed (tap Pick Apps to filter specific apps)',
                  style: TextStyle(fontSize: 11, color: Colors.grey),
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
                        _updateTriggerConfig(index, trigger, field.key, updated);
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
    TriggerDescriptor desc,
  ) {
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
                  value: [0, 15, 30, 60, 120, 300].contains(trigger.cooldownSeconds)
                      ? trigger.cooldownSeconds
                      : 30,
                  decoration: const InputDecoration(
                    labelText: 'Cooldown',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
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
                        child: Text('1 minute',
                            overflow: TextOverflow.ellipsis)),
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
                        _triggers[index] = trigger.copyWith(cooldownSeconds: val);
                      });
                    }
                  },
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: DropdownButtonFormField<TriggerQueuePolicy>(
                  isExpanded: true,
                  value: trigger.queuePolicy,
                  decoration: const InputDecoration(
                    labelText: 'Burst / Queue',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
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
            style: const TextStyle(fontSize: 12.5),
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
            },
          ),
      ],
    );
  }

  Future<void> _pickInstalledAppsForTrigger(
    int index,
    RoutineTrigger trigger,
    String configKey,
  ) async {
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
              width: double.maxFinite,
              height: 380,
              child: Column(
                children: [
                  TextField(
                    decoration: const InputDecoration(
                      prefixIcon: Icon(Icons.search_rounded),
                      hintText: 'Search installed apps...',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (v) => setDialogState(() => search = v),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: customCtrl,
                          decoration: const InputDecoration(
                            hintText: 'Or enter package (e.g. com.whatsapp)',
                            isDense: true,
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.add_circle_outline),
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
                        ? const Center(
                            child: Text(
                              'No installed apps found. You can add package IDs manually above.',
                              textAlign: TextAlign.center,
                              style: TextStyle(fontSize: 12, color: Colors.grey),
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
      _updateTriggerConfig(index, trigger, configKey, selected.toList()..sort());
    }
  }

  void _showAddTriggerSheet() {
    final descriptors = _registry.getAllDescriptors();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Add Routine Trigger',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: descriptors.length,
                  itemBuilder: (_, i) {
                    final desc = descriptors[i];
                    return ListTile(
                      leading: Icon(_iconForTrigger(desc.iconKey)),
                      title: Text(desc.displayName),
                      subtitle: Text(
                        desc.description,
                        style: const TextStyle(fontSize: 12),
                      ),
                      onTap: () {
                        Navigator.pop(ctx);
                        setState(() {
                          _triggers.add(_registry.createDefaultTrigger(desc.typeId));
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

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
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
                  top: 16,
                  bottom: MediaQuery.of(ctx).viewInsets.bottom + 16,
                ),
                child: ListView(
                  controller: scrollController,
                  children: [
                    const Text(
                      'Trigger Simulator (Dry-Run)',
                      style:
                          TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 4),
                    const Text(
                      'Test filter matching, active window, active-user policy, and {{trigger.*}} prompt rendering without waiting for a real event.',
                      style: TextStyle(fontSize: 12, color: Colors.grey),
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      isExpanded: true,
                      value: selectedType,
                      decoration: const InputDecoration(
                        labelText: 'Simulated Event Type',
                        border: OutlineInputBorder(),
                        isDense: true,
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
                    const SizedBox(height: 12),
                    ...fieldControllers.entries.map((entry) {
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: TextField(
                          controller: entry.value,
                          decoration: InputDecoration(
                            labelText: entry.key,
                            isDense: true,
                            border: const OutlineInputBorder(),
                          ),
                        ),
                      );
                    }),
                    SwitchListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Simulate User Actively Touching Screen'),
                      value: simulateUserActive,
                      onChanged: (v) =>
                          setSheetState(() => simulateUserActive = v),
                    ),
                    const SizedBox(height: 8),
                    FilledButton.icon(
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
                      const SizedBox(height: 16),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: (result!.matched ? Colors.green : Colors.orange)
                              .withOpacity(0.12),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: result!.matched ? Colors.green : Colors.orange,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              result!.matched ? 'MATCHED' : 'DID NOT MATCH',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                color: result!.matched
                                    ? Colors.green
                                    : Colors.orange,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(result!.reason,
                                style: const TextStyle(fontSize: 12.5)),
                            const Divider(height: 16),
                            const Text('Per-Trigger Trace:',
                                style: TextStyle(
                                    fontWeight: FontWeight.bold, fontSize: 12)),
                            ...result!.triggerEvaluations.map((line) => Text(
                                  '• $line',
                                  style: const TextStyle(fontSize: 11.5),
                                )),
                            const Divider(height: 16),
                            const Text('Rendered Goal Prompt:',
                                style: TextStyle(
                                    fontWeight: FontWeight.bold, fontSize: 12)),
                            Text(result!.renderedGoalPrompt,
                                style: const TextStyle(fontSize: 11.5)),
                            const SizedBox(height: 8),
                            const Text('Injected TRIGGER EVENT Block:',
                                style: TextStyle(
                                    fontWeight: FontWeight.bold, fontSize: 12)),
                            Text(
                              result!.triggerContextBlock,
                              style: const TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 11,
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
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('Raw Routine JSON',
                  style: TextStyle(fontWeight: FontWeight.bold)),
              Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.copy_rounded, size: 20),
                    tooltip: 'Copy JSON',
                    onPressed: () {
                      Clipboard.setData(
                          ClipboardData(text: _jsonController.text));
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                            content: Text('Copied JSON to clipboard')),
                      );
                    },
                  ),
                  IconButton(
                    icon: const Icon(Icons.format_align_left_rounded, size: 20),
                    tooltip: 'Format JSON',
                    onPressed: _syncFormToJson,
                  ),
                ],
              ),
            ],
          ),
          if (_jsonError != null)
            Container(
              margin: const EdgeInsets.symmetric(vertical: 8),
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.red.withOpacity(0.1),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.redAccent),
              ),
              child: Text(
                'JSON Error: $_jsonError',
                style: const TextStyle(color: Colors.redAccent, fontSize: 12),
              ),
            ),
          Expanded(
            child: TextField(
              controller: _jsonController,
              maxLines: null,
              expands: true,
              style: const TextStyle(
                fontFamily: 'monospace',
                fontSize: 12.5,
              ),
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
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
        ],
      ),
    );
  }
}
