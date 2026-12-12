import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../models/custom_skill.dart';
import '../services/ai_service.dart';
import '../services/custom_skill_service.dart';
import '../services/persona_service.dart';
import '../services/teach_mode_service.dart';
import '../widgets/ai_composer_sheet.dart';
import '../widgets/compact_hub_ui.dart';

class SkillEditorScreen extends StatefulWidget {
  final CustomSkill? skillToEdit;
  final AiService? aiService;

  const SkillEditorScreen({
    super.key,
    this.skillToEdit,
    this.aiService,
  });

  @override
  State<SkillEditorScreen> createState() => _SkillEditorScreenState();
}

class _SkillEditorScreenState extends State<SkillEditorScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  final _formKey = GlobalKey<FormState>();
  final CustomSkillService _skillService = CustomSkillService();
  late final AiService _aiService;
  List<CustomSkill> _otherSkills = [];

  late TextEditingController _nameController;
  late TextEditingController _descController;
  late TextEditingController _categoryController;
  late TextEditingController _keywordsController;
  late TextEditingController _jsonController;

  String _selectedIcon = 'star';
  late List<SkillParameter> _parameters;
  late List<RecipeStep> _steps;
  bool _isEnabled = true;
  String? _jsonError;

  final List<String> _iconOptions = [
    'star',
    'chat',
    'play_circle_filled',
    'wifi',
    'alarm',
    'shopping_cart',
    'email',
    'navigation',
    'settings',
    'photo_camera',
    'account_balance',
    'work',
    'folder',
    'mic',
    'flashlight_on',
    'location_on',
    'notifications',
    'memory',
    'content_paste',
  ];

  final List<String> _categoryPresets = [
    'General',
    'Messaging',
    'Media',
    'Finance',
    'System',
    'Social',
    'Utility',
  ];

  final List<Map<String, String>> _popularApps = [
    {'name': 'WhatsApp', 'pkg': 'com.whatsapp'},
    {'name': 'YouTube', 'pkg': 'com.google.android.youtube'},
    {'name': 'Chrome', 'pkg': 'com.android.chrome'},
    {'name': 'Settings', 'pkg': 'com.android.settings'},
    {'name': 'Gmail', 'pkg': 'com.google.android.gm'},
    {'name': 'Maps', 'pkg': 'com.google.android.apps.maps'},
    {'name': 'Spotify', 'pkg': 'com.spotify.music'},
  ];

  @override
  void initState() {
    super.initState();
    _aiService = widget.aiService ?? AiService();
    _tabController = TabController(length: 2, vsync: this);
    _tabController.addListener(_handleTabChange);

    final s = widget.skillToEdit;
    _nameController = TextEditingController(text: s?.name ?? '');
    _descController = TextEditingController(text: s?.description ?? '');
    _categoryController = TextEditingController(text: s?.category ?? 'General');
    _keywordsController = TextEditingController(
      text: s?.triggerKeywords.join(', ') ?? '',
    );
    _selectedIcon = _iconOptions.contains(s?.icon) ? s!.icon : 'star';
    _parameters = s != null ? List.from(s.parameters) : [];
    _steps = s != null ? List.from(s.steps) : [];
    _isEnabled = s?.isEnabled ?? true;

    _jsonController = TextEditingController();
    _syncVisualToJson();
    _loadComposerDependencies();
  }

  Future<void> _loadComposerDependencies() async {
    if (!_aiService.isConfigured) {
      await _aiService.init();
    }
    await _skillService.init();
    if (!mounted) return;
    final selfId = widget.skillToEdit?.draftOfSkillId ?? widget.skillToEdit?.id;
    setState(() {
      _otherSkills = _skillService
          .getAllSkills(includeDisabled: true)
          .where((s) => s.id != selfId)
          .toList();
    });
  }

  Future<void> _openAiAssist() async {
    final current = _buildSkillFromForm();
    final hasMeaningfulDraft =
        current.steps.isNotEmpty || _nameController.text.trim().isNotEmpty;

    final outcome = await AiComposerSheet.show(
      context,
      entityType: AiComposerEntityType.skill,
      mode: hasMeaningfulDraft
          ? AiComposerMode.enhance
          : AiComposerMode.create,
      aiService: _aiService,
      targetSkill: hasMeaningfulDraft ? current : null,
      returnResultDirectly: true,
    );
    if (outcome?.skill == null || !mounted) return;
    final generated = outcome!.skill!;
    setState(() {
      _nameController.text = generated.name;
      _descController.text = generated.description;
      _categoryController.text = generated.category;
      _keywordsController.text = generated.triggerKeywords.join(', ');
      _selectedIcon =
          _iconOptions.contains(generated.icon) ? generated.icon : 'star';
      _parameters = List.from(generated.parameters);
      _steps = List.from(generated.steps);
      _isEnabled = generated.isEnabled;
      _syncVisualToJson();
    });
  }

  @override
  void dispose() {
    _tabController.removeListener(_handleTabChange);
    _tabController.dispose();
    _nameController.dispose();
    _descController.dispose();
    _categoryController.dispose();
    _keywordsController.dispose();
    _jsonController.dispose();
    super.dispose();
  }

  void _handleTabChange() {
    if (_tabController.indexIsChanging) return;
    if (_tabController.index == 1) {
      _syncVisualToJson();
    } else {
      _syncJsonToVisual();
    }
  }

  CustomSkill _buildSkillFromForm() {
    final keywords = _keywordsController.text
        .split(',')
        .map((k) => k.trim())
        .where((k) => k.isNotEmpty)
        .toList();

    return CustomSkill(
      id: widget.skillToEdit?.id ??
          'skill_${DateTime.now().millisecondsSinceEpoch}',
      name: _nameController.text.trim().isEmpty
          ? 'Untitled Skill'
          : _nameController.text.trim(),
      description: _descController.text.trim(),
      category: _categoryController.text.trim().isEmpty
          ? 'General'
          : _categoryController.text.trim(),
      icon: _selectedIcon,
      triggerKeywords: keywords,
      parameters: _parameters,
      steps: _steps,
      isEnabled: _isEnabled,
      isSystemTemplate: widget.skillToEdit?.isSystemTemplate ?? false,
      createdAt: widget.skillToEdit?.createdAt ?? DateTime.now(),
      updatedAt: DateTime.now(),
      draftOfSkillId: widget.skillToEdit?.draftOfSkillId,
      enhancementRationale: widget.skillToEdit?.enhancementRationale,
      previousVersionSnapshot: widget.skillToEdit?.previousVersionSnapshot,
    );
  }

  void _syncVisualToJson() {
    final skill = _buildSkillFromForm();
    const encoder = JsonEncoder.withIndent('  ');
    _jsonController.text = encoder.convert(skill.toJson());
    setState(() {
      _jsonError = null;
    });
  }

  bool _syncJsonToVisual() {
    final raw = _jsonController.text.trim();
    if (raw.isEmpty) return true;

    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final parsed = CustomSkill.fromJson(decoded);

      setState(() {
        _nameController.text = parsed.name;
        _descController.text = parsed.description;
        _categoryController.text = parsed.category;
        _keywordsController.text = parsed.triggerKeywords.join(', ');
        _selectedIcon =
            _iconOptions.contains(parsed.icon) ? parsed.icon : 'star';
        _parameters = List.from(parsed.parameters);
        _steps = List.from(parsed.steps);
        _isEnabled = parsed.isEnabled;
        _jsonError = null;
      });
      return true;
    } catch (e) {
      setState(() {
        _jsonError = 'Invalid JSON: $e';
      });
      return false;
    }
  }

  Future<void> _saveSkill() async {
    if (_tabController.index == 1) {
      final success = _syncJsonToVisual();
      if (!success) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content:
                Text(_jsonError ?? 'Please fix JSON errors before saving.'),
            backgroundColor: Colors.redAccent,
          ),
        );
        return;
      }
    } else {
      if (!_formKey.currentState!.validate()) return;
    }

    if (_steps.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please add at least one recipe step to this skill.'),
          backgroundColor: Colors.orangeAccent,
        ),
      );
      return;
    }

    final skill = _buildSkillFromForm();
    if (skill.isDraft) {
      await _skillService.saveDraft(skill);
    } else {
      await _skillService.saveSkill(skill);
      if (widget.skillToEdit == null && skill.isEnabled) {
        await PersonaService().assignSkillToDefaultAndMatchingPersonas(
          skill.id,
          category: skill.category,
        );
      }
    }

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Skill "${skill.name}" saved successfully!'),
          backgroundColor: Colors.indigoAccent,
        ),
      );
      Navigator.pop(context, true);
    }
  }

  IconData _getIconData(String iconKey) {
    switch (iconKey) {
      case 'chat':
        return Icons.chat_bubble_outline_rounded;
      case 'play_circle_filled':
        return Icons.play_circle_fill_rounded;
      case 'wifi':
        return Icons.wifi_rounded;
      case 'alarm':
        return Icons.alarm_rounded;
      case 'shopping_cart':
        return Icons.shopping_cart_rounded;
      case 'email':
        return Icons.email_rounded;
      case 'navigation':
        return Icons.navigation_rounded;
      case 'settings':
        return Icons.settings_rounded;
      case 'photo_camera':
        return Icons.camera_alt_rounded;
      case 'account_balance':
        return Icons.account_balance_rounded;
      case 'work':
        return Icons.work_rounded;
      case 'folder':
        return Icons.folder_rounded;
      case 'mic':
        return Icons.mic_rounded;
      case 'flashlight_on':
        return Icons.flashlight_on_rounded;
      case 'location_on':
        return Icons.location_on_rounded;
      case 'notifications':
        return Icons.notifications_rounded;
      case 'memory':
        return Icons.memory_rounded;
      case 'content_paste':
        return Icons.content_paste_rounded;
      default:
        return Icons.star_rounded;
    }
  }

  Color _getActionColor(String? actionType, HubPalette palette) {
    switch (SkillActionTypes.normalize(actionType)) {
      case SkillActionTypes.openApp:
        return palette.isDark
            ? const Color(0xFFD8B4FE)
            : const Color(0xFF7E22CE);
      case SkillActionTypes.clickText:
        return palette.infoFg;
      case SkillActionTypes.clickAt:
        return palette.tealFg;
      case SkillActionTypes.typeText:
        return palette.successFg;
      case SkillActionTypes.wait:
        return palette.warningFg;
      case SkillActionTypes.scroll:
      case SkillActionTypes.swipe:
        return palette.tealFg;
      case SkillActionTypes.pressEnter:
      case SkillActionTypes.pressBack:
      case SkillActionTypes.pressHome:
        return palette.isDark
            ? const Color(0xFFFDBA74)
            : const Color(0xFFC2410C);
      case SkillActionTypes.useSkill:
        return palette.warningFg;
      case SkillActionTypes.notifyUser:
        return palette.infoFg;
      case SkillActionTypes.askHuman:
        return palette.warningFg;
      default:
        return palette.accentFg;
    }
  }

  IconData _getActionIcon(String? actionType) {
    switch (SkillActionTypes.normalize(actionType)) {
      case SkillActionTypes.openApp:
        return Icons.rocket_launch_rounded;
      case SkillActionTypes.clickText:
        return Icons.touch_app_rounded;
      case SkillActionTypes.clickAt:
        return Icons.ads_click_rounded;
      case SkillActionTypes.typeText:
        return Icons.keyboard_rounded;
      case SkillActionTypes.wait:
        return Icons.timer_outlined;
      case SkillActionTypes.scroll:
      case SkillActionTypes.swipe:
        return Icons.swap_vert_rounded;
      case SkillActionTypes.pressEnter:
      case SkillActionTypes.pressBack:
      case SkillActionTypes.pressHome:
        return Icons.smart_button_rounded;
      case SkillActionTypes.useSkill:
        return Icons.account_tree_rounded;
      case SkillActionTypes.notifyUser:
        return Icons.notifications_active_rounded;
      case SkillActionTypes.askHuman:
        return Icons.support_agent_rounded;
      case SkillActionTypes.takePhoto:
        return Icons.camera_alt_rounded;
      case SkillActionTypes.recordAudio:
        return Icons.mic_rounded;
      case SkillActionTypes.toggleFlashlight:
        return Icons.flashlight_on_rounded;
      case SkillActionTypes.takeScreenshot:
        return Icons.screenshot_rounded;
      case SkillActionTypes.listFiles:
      case SkillActionTypes.readFile:
      case SkillActionTypes.writeFile:
      case SkillActionTypes.deleteFile:
        return Icons.folder_open_rounded;
      case SkillActionTypes.queryMedia:
      case SkillActionTypes.deliverMedia:
        return Icons.perm_media_rounded;
      case SkillActionTypes.getDeviceStatus:
        return Icons.memory_rounded;
      case SkillActionTypes.getLocation:
        return Icons.location_on_rounded;
      case SkillActionTypes.clipboardRead:
      case SkillActionTypes.clipboardWrite:
        return Icons.content_paste_rounded;
      case SkillActionTypes.readNotifications:
      case SkillActionTypes.readSms:
      case SkillActionTypes.readCallLog:
        return Icons.notifications_active_rounded;
      case SkillActionTypes.listInstalledApps:
        return Icons.apps_rounded;
      case SkillActionTypes.searchContact:
      case SkillActionTypes.createContact:
        return Icons.contacts_rounded;
      case SkillActionTypes.setVolume:
      case SkillActionTypes.setBrightness:
      case SkillActionTypes.setAlarm:
      case SkillActionTypes.setTimer:
      case SkillActionTypes.toggleWifi:
      case SkillActionTypes.toggleBluetooth:
      case SkillActionTypes.setRingerMode:
      case SkillActionTypes.setDnd:
        return Icons.tune_rounded;
      case SkillActionTypes.runAdbCommand:
        return Icons.terminal_rounded;
      default:
        return Icons.auto_awesome_rounded;
    }
  }

  Future<void> _showIconPickerDialog() async {
    final palette = HubPalette.of(context);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Choose Skill Icon', style: TextStyle(fontSize: 16)),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 320),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: _iconOptions.map((key) {
              final isSelected = _selectedIcon == key;
              return InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () {
                  setState(() => _selectedIcon = key);
                  Navigator.pop(ctx);
                },
                child: Container(
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    color: isSelected ? palette.accentBg : palette.surfaceInset,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: isSelected
                          ? palette.borderActive
                          : palette.borderSubtle,
                      width: isSelected ? 1.5 : 1,
                    ),
                  ),
                  child: Icon(
                    _getIconData(key),
                    size: 22,
                    color: isSelected
                        ? palette.accentFg
                        : palette.textSecondary,
                  ),
                ),
              );
            }).toList(),
          ),
        ),
      ),
    );
  }

  void _addParameterDialog([SkillParameter? paramToEdit, int? editIndex]) {
    final palette = HubPalette.of(context);
    final nameCtrl = TextEditingController(text: paramToEdit?.name ?? '');
    final descCtrl = TextEditingController(text: paramToEdit?.description ?? '');
    final defaultCtrl =
        TextEditingController(text: paramToEdit?.defaultValue ?? '');
    String type = paramToEdit?.type ?? 'string';
    bool isReq = paramToEdit?.isRequired ?? true;

    HubLayout.showAdaptiveSheet<void>(
      context,
      maxWidth: 500,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => Padding(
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
                Text(
                  paramToEdit == null
                      ? 'Add Variable Parameter'
                      : 'Edit Parameter',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: palette.textPrimary,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: nameCtrl,
                  style: TextStyle(fontSize: 13, color: palette.textPrimary),
                  decoration: palette.inputDecoration(
                    labelText: 'Variable Name *',
                    hintText: 'e.g. recipient, amount, query',
                    helperText: 'Referenced in steps as {variable_name}',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: descCtrl,
                  style: TextStyle(fontSize: 13, color: palette.textPrimary),
                  decoration: palette.inputDecoration(
                    labelText: 'Extraction Guidance / Description *',
                    hintText: 'e.g. Contact name or phone number to message',
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        value: type,
                        isExpanded: true,
                        decoration: palette.inputDecoration(labelText: 'Type'),
                        items: const [
                          DropdownMenuItem(
                              value: 'string', child: Text('Text (String)')),
                          DropdownMenuItem(
                              value: 'number', child: Text('Number')),
                          DropdownMenuItem(
                              value: 'boolean', child: Text('Boolean')),
                        ],
                        onChanged: (val) {
                          if (val != null) setSheetState(() => type = val);
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: defaultCtrl,
                        style:
                            TextStyle(fontSize: 13, color: palette.textPrimary),
                        decoration: palette.inputDecoration(
                          labelText: 'Default Value',
                          hintText: 'Optional',
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                SwitchListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    'Mandatory Parameter',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 13,
                      color: palette.textPrimary,
                    ),
                  ),
                  subtitle: Text(
                    'Must be provided in user request',
                    style:
                        TextStyle(fontSize: 11.5, color: palette.textSecondary),
                  ),
                  value: isReq,
                  onChanged: (val) => setSheetState(() => isReq = val),
                ),
                const SizedBox(height: 10),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('Cancel'),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: palette.filledPrimaryBg,
                        foregroundColor: palette.filledPrimaryFg,
                      ),
                      onPressed: () {
                        if (nameCtrl.text.trim().isEmpty) return;
                        final newParam = SkillParameter(
                          name: nameCtrl.text.trim().replaceAll(' ', '_'),
                          description: descCtrl.text.trim(),
                          type: type,
                          isRequired: isReq,
                          defaultValue: defaultCtrl.text.trim().isNotEmpty
                              ? defaultCtrl.text.trim()
                              : null,
                        );
                        setState(() {
                          if (editIndex != null) {
                            _parameters[editIndex] = newParam;
                          } else {
                            _parameters.add(newParam);
                          }
                        });
                        Navigator.pop(ctx);
                      },
                      child: const Text('Save Parameter'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    ).whenComplete(() {
      nameCtrl.dispose();
      descCtrl.dispose();
      defaultCtrl.dispose();
    });
  }

  void _openStepComposerDialog([RecipeStep? stepToEdit, int? editIndex]) {
    final palette = HubPalette.of(context);
    String actionType =
        SkillActionTypes.normalize(stepToEdit?.actionTypeHint) ??
            SkillActionTypes.clickText;
    final instructCtrl =
        TextEditingController(text: stepToEdit?.instruction ?? '');
    final pkgCtrl =
        TextEditingController(text: stepToEdit?.targetAppPackage ?? '');
    final targetHintCtrl =
        TextEditingController(text: stepToEdit?.expectedElementHint ?? '');
    final textInputCtrl = TextEditingController();
    final delayCtrl = TextEditingController(text: '2');
    String scrollDirection = 'Down';
    String? selectedSubSkillId = stepToEdit?.referencedSkillId;
    if (selectedSubSkillId == null ||
        !_otherSkills.any((s) => s.id == selectedSubSkillId)) {
      selectedSubSkillId =
          _otherSkills.isNotEmpty ? _otherSkills.first.id : null;
    }
    final Map<String, TextEditingController> mappingCtrls = {};
    if (stepToEdit != null && stepToEdit.parameterMappings.isNotEmpty) {
      stepToEdit.parameterMappings.forEach((k, v) {
        mappingCtrls[k] = TextEditingController(text: v);
      });
    }
    final confirmMsgCtrl =
        TextEditingController(text: stepToEdit?.confirmationMessage ?? '');
    bool reqConfirm = stepToEdit?.requiresConfirmation ?? false;

    if (stepToEdit != null &&
        actionType == SkillActionTypes.typeText &&
        stepToEdit.expectedElementHint != null) {
      textInputCtrl.text = stepToEdit.expectedElementHint!;
    }

    CustomSkill? currentSubSkill() {
      if (selectedSubSkillId == null) return null;
      for (final s in _otherSkills) {
        if (s.id == selectedSubSkillId) return s;
      }
      return null;
    }

    void syncMappingControllers() {
      final sub = currentSubSkill();
      if (sub == null) return;
      for (final p in sub.parameters) {
        mappingCtrls.putIfAbsent(
          p.name,
          () => TextEditingController(text: '{${p.name}}'),
        );
      }
    }

    if (actionType == SkillActionTypes.useSkill) {
      syncMappingControllers();
    }

    void updateGeneratedInstruction() {
      switch (actionType) {
        case SkillActionTypes.openApp:
          final pkg = pkgCtrl.text.trim();
          instructCtrl.text =
              pkg.isNotEmpty ? 'Open app $pkg' : 'Open target application';
          break;
        case SkillActionTypes.clickText:
          final hint = targetHintCtrl.text.trim();
          instructCtrl.text =
              hint.isNotEmpty ? 'Click "$hint"' : 'Click target element';
          break;
        case SkillActionTypes.clickAt:
          final hint = targetHintCtrl.text.trim();
          instructCtrl.text = hint.isNotEmpty
              ? 'Click at coordinates ($hint)'
              : 'Click at coordinates';
          break;
        case SkillActionTypes.typeText:
          final val = textInputCtrl.text.trim();
          final field = targetHintCtrl.text.trim();
          instructCtrl.text = field.isNotEmpty
              ? 'Type "$val" into $field'
              : 'Type "$val"';
          break;
        case SkillActionTypes.wait:
          final dur = delayCtrl.text.trim();
          instructCtrl.text = 'Wait $dur seconds for page to load';
          break;
        case SkillActionTypes.scroll:
          instructCtrl.text = 'Scroll $scrollDirection to find content';
          break;
        case SkillActionTypes.swipe:
          instructCtrl.text = 'Swipe across screen';
          break;
        case SkillActionTypes.pressEnter:
          instructCtrl.text = 'Press Enter to submit';
          break;
        case SkillActionTypes.pressBack:
          instructCtrl.text = 'Press Back button';
          break;
        case SkillActionTypes.pressHome:
          instructCtrl.text = 'Press Home button';
          break;
        case SkillActionTypes.useSkill:
          final sub = currentSubSkill();
          instructCtrl.text = sub != null
              ? 'Run existing skill "${sub.name}"'
              : 'Run referenced skill';
          break;
        case SkillActionTypes.custom:
          break;
      }
    }

    HubLayout.showAdaptiveSheet<void>(
      context,
      maxWidth: 540,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final selectedSub = currentSubSkill();
          final actionColor = _getActionColor(actionType, palette);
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
                      Icon(_getActionIcon(actionType),
                          color: actionColor, size: 20),
                      const SizedBox(width: 8),
                      Text(
                        stepToEdit == null
                            ? 'Compose Action Step'
                            : 'Edit Action Step',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: palette.textPrimary,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    value: actionType,
                    isExpanded: true,
                    decoration:
                        palette.inputDecoration(labelText: 'Action Type'),
                    items: SkillActionTypes.canonicalValues.map((val) {
                      final col = _getActionColor(val, palette);
                      return DropdownMenuItem(
                        value: val,
                        child: Row(
                          children: [
                            Icon(_getActionIcon(val), color: col, size: 17),
                            const SizedBox(width: 8),
                            Text(SkillActionTypes.label(val)),
                          ],
                        ),
                      );
                    }).toList(),
                    onChanged: (val) {
                      if (val != null) {
                        setSheetState(() {
                          actionType = val;
                          if (val == SkillActionTypes.useSkill) {
                            syncMappingControllers();
                          }
                          updateGeneratedInstruction();
                        });
                      }
                    },
                  ),
                  const SizedBox(height: 10),
                  if (actionType == SkillActionTypes.openApp) ...[
                    TextField(
                      controller: pkgCtrl,
                      onChanged: (_) =>
                          setSheetState(updateGeneratedInstruction),
                      style:
                          TextStyle(fontSize: 13, color: palette.textPrimary),
                      decoration: palette.inputDecoration(
                        labelText: 'App Package Name *',
                        hintText: 'e.g. com.whatsapp',
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 5,
                      runSpacing: 5,
                      children: _popularApps.map((app) {
                        return MicroMetaPill(
                          label: app['name']!,
                          fg: palette.accentFg,
                          bg: palette.accentBg,
                          onTap: () {
                            setSheetState(() {
                              pkgCtrl.text = app['pkg']!;
                              updateGeneratedInstruction();
                            });
                          },
                        );
                      }).toList(),
                    ),
                  ] else if (actionType == SkillActionTypes.clickText ||
                      actionType == SkillActionTypes.clickAt) ...[
                    TextField(
                      controller: targetHintCtrl,
                      onChanged: (_) =>
                          setSheetState(updateGeneratedInstruction),
                      style:
                          TextStyle(fontSize: 13, color: palette.textPrimary),
                      decoration: palette.inputDecoration(
                        labelText: actionType == SkillActionTypes.clickAt
                            ? 'Coordinates Hint (e.g. 540, 960)'
                            : 'Element Text / Button Label *',
                        hintText: actionType == SkillActionTypes.clickAt
                            ? '540, 960'
                            : 'e.g. Search, Send, Confirm, or {contact}',
                      ),
                    ),
                  ] else if (actionType == SkillActionTypes.typeText) ...[
                    TextField(
                      controller: textInputCtrl,
                      onChanged: (_) =>
                          setSheetState(updateGeneratedInstruction),
                      style:
                          TextStyle(fontSize: 13, color: palette.textPrimary),
                      decoration: palette.inputDecoration(
                        labelText: 'Text to Type *',
                        hintText: 'e.g. Hello {recipient}',
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: targetHintCtrl,
                      onChanged: (_) =>
                          setSheetState(updateGeneratedInstruction),
                      style:
                          TextStyle(fontSize: 13, color: palette.textPrimary),
                      decoration: palette.inputDecoration(
                        labelText: 'Target Input Field Hint (Optional)',
                        hintText: 'e.g. Search bar, Message box',
                      ),
                    ),
                  ] else if (actionType == SkillActionTypes.wait) ...[
                    TextField(
                      controller: delayCtrl,
                      keyboardType: TextInputType.number,
                      onChanged: (_) =>
                          setSheetState(updateGeneratedInstruction),
                      style:
                          TextStyle(fontSize: 13, color: palette.textPrimary),
                      decoration: palette.inputDecoration(
                        labelText: 'Duration in Seconds',
                        hintText: '2',
                      ),
                    ),
                  ] else if (actionType == SkillActionTypes.scroll) ...[
                    DropdownButtonFormField<String>(
                      value: scrollDirection,
                      decoration: palette.inputDecoration(
                        labelText: 'Scroll Direction',
                      ),
                      items: const [
                        DropdownMenuItem(value: 'Down', child: Text('Down')),
                        DropdownMenuItem(value: 'Up', child: Text('Up')),
                        DropdownMenuItem(value: 'Left', child: Text('Left')),
                        DropdownMenuItem(value: 'Right', child: Text('Right')),
                      ],
                      onChanged: (val) {
                        if (val != null) {
                          setSheetState(() {
                            scrollDirection = val;
                            updateGeneratedInstruction();
                          });
                        }
                      },
                    ),
                  ] else if (actionType == SkillActionTypes.useSkill) ...[
                    if (_otherSkills.isEmpty)
                      Text(
                        'No other skills available in library to reuse.',
                        style: TextStyle(
                            color: palette.textSecondary, fontSize: 12),
                      )
                    else ...[
                      DropdownButtonFormField<String>(
                        value: selectedSubSkillId,
                        isExpanded: true,
                        decoration: palette.inputDecoration(
                          labelText: 'Referenced Skill *',
                        ),
                        items: _otherSkills
                            .map((s) => DropdownMenuItem(
                                  value: s.id,
                                  child: Text(s.name,
                                      overflow: TextOverflow.ellipsis),
                                ))
                            .toList(),
                        onChanged: (val) {
                          setSheetState(() {
                            selectedSubSkillId = val;
                            syncMappingControllers();
                            updateGeneratedInstruction();
                          });
                        },
                      ),
                      if (selectedSub != null &&
                          selectedSub.parameters.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text(
                          'Parameter Mapping (child ← value or {parent_var}):',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: palette.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 6),
                        ...selectedSub.parameters.map((p) {
                          final ctrl = mappingCtrls.putIfAbsent(
                            p.name,
                            () => TextEditingController(text: '{${p.name}}'),
                          );
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: TextField(
                              controller: ctrl,
                              style: TextStyle(
                                  fontSize: 12.5, color: palette.textPrimary),
                              decoration: palette.inputDecoration(
                                labelText: p.name,
                                hintText: '{${p.name}} or literal',
                              ),
                            ),
                          );
                        }),
                      ],
                    ],
                  ],
                  if (_parameters.isNotEmpty &&
                      (actionType == SkillActionTypes.typeText ||
                          actionType == SkillActionTypes.clickText ||
                          actionType == SkillActionTypes.custom)) ...[
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 5,
                      runSpacing: 5,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          'Insert var:',
                          style: TextStyle(
                            fontSize: 11,
                            color: palette.textSecondary,
                          ),
                        ),
                        ..._parameters.map((p) {
                          return MicroMetaPill(
                            label: '{${p.name}}',
                            fg: palette.accentFg,
                            bg: palette.accentBg,
                            monospace: true,
                            onTap: () {
                              setSheetState(() {
                                if (actionType == SkillActionTypes.typeText) {
                                  textInputCtrl.text += '{${p.name}}';
                                } else if (actionType ==
                                    SkillActionTypes.clickText) {
                                  targetHintCtrl.text += '{${p.name}}';
                                } else {
                                  instructCtrl.text += ' {${p.name}}';
                                }
                                updateGeneratedInstruction();
                              });
                            },
                          );
                        }),
                      ],
                    ),
                  ],
                  const SizedBox(height: 10),
                  TextField(
                    controller: instructCtrl,
                    maxLines: 2,
                    style: TextStyle(fontSize: 13, color: palette.textPrimary),
                    decoration: palette.inputDecoration(
                      labelText: 'Standard Operating Procedure (Instruction)',
                      hintText: 'Step instruction executed by the agent',
                    ),
                  ),
                  const SizedBox(height: 10),
                  Material(
                    color: reqConfirm
                        ? palette.warningBg
                        : palette.surfaceInset,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                      side: BorderSide(
                        color: reqConfirm
                            ? palette.warningFg.withValues(alpha: 0.45)
                            : palette.borderSubtle,
                      ),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: SwitchListTile(
                      dense: true,
                      title: Text(
                        'Confirmation Checkpoint',
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 13,
                          color: palette.textPrimary,
                        ),
                      ),
                      subtitle: Text(
                        'Pause and ask user before executing',
                        style: TextStyle(
                            fontSize: 11, color: palette.textSecondary),
                      ),
                      secondary: Icon(
                        Icons.shield_rounded,
                        size: 18,
                        color: reqConfirm
                            ? palette.warningFg
                            : palette.textSecondary,
                      ),
                      value: reqConfirm,
                      contentPadding:
                          const EdgeInsets.symmetric(horizontal: 10),
                      onChanged: (val) =>
                          setSheetState(() => reqConfirm = val),
                    ),
                  ),
                  if (reqConfirm) ...[
                    const SizedBox(height: 8),
                    TextField(
                      controller: confirmMsgCtrl,
                      style:
                          TextStyle(fontSize: 13, color: palette.textPrimary),
                      decoration: palette.inputDecoration(
                        labelText: 'Confirmation Prompt Message',
                        hintText:
                            'e.g. Confirm sending message to {recipient}?',
                      ),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      TextButton(
                        onPressed: () => Navigator.pop(ctx),
                        child: const Text('Cancel'),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: palette.filledPrimaryBg,
                          foregroundColor: palette.filledPrimaryFg,
                        ),
                        onPressed: () {
                          if (instructCtrl.text.trim().isEmpty) return;
                          final mappings = <String, String>{};
                          if (actionType == SkillActionTypes.useSkill &&
                              selectedSub != null) {
                            for (final p in selectedSub.parameters) {
                              final val =
                                  mappingCtrls[p.name]?.text.trim() ?? '';
                              if (val.isNotEmpty) {
                                mappings[p.name] = val;
                              }
                            }
                          }

                          final newStep = RecipeStep(
                            stepNumber: editIndex != null
                                ? editIndex + 1
                                : _steps.length + 1,
                            instruction: instructCtrl.text.trim(),
                            targetAppPackage: pkgCtrl.text.trim().isNotEmpty
                                ? pkgCtrl.text.trim()
                                : null,
                            expectedElementHint:
                                targetHintCtrl.text.trim().isNotEmpty
                                    ? targetHintCtrl.text.trim()
                                    : null,
                            actionTypeHint: actionType,
                            requiresConfirmation: reqConfirm,
                            confirmationMessage:
                                confirmMsgCtrl.text.trim().isNotEmpty
                                    ? confirmMsgCtrl.text.trim()
                                    : null,
                            referencedSkillId:
                                actionType == SkillActionTypes.useSkill
                                    ? selectedSubSkillId
                                    : null,
                            parameterMappings: mappings,
                          );

                          setState(() {
                            if (editIndex != null) {
                              _steps[editIndex] = newStep;
                            } else {
                              _steps.add(newStep);
                            }
                            for (int i = 0; i < _steps.length; i++) {
                              _steps[i] =
                                  _steps[i].copyWith(stepNumber: i + 1);
                            }
                          });
                          Navigator.pop(ctx);
                        },
                        child: const Text('Save Step'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    ).whenComplete(() {
      instructCtrl.dispose();
      pkgCtrl.dispose();
      targetHintCtrl.dispose();
      textInputCtrl.dispose();
      delayCtrl.dispose();
      confirmMsgCtrl.dispose();
      for (final c in mappingCtrls.values) {
        c.dispose();
      }
    });
  }

  void _duplicateStep(int index) {
    setState(() {
      final source = _steps[index];
      final duplicated = source.copyWith(
        stepNumber: _steps.length + 1,
        instruction: '${source.instruction} (Copy)',
      );
      _steps.insert(index + 1, duplicated);
      for (int i = 0; i < _steps.length; i++) {
        _steps[i] = _steps[i].copyWith(stepNumber: i + 1);
      }
    });
  }

  void _moveStep(int fromIndex, int toIndex) {
    if (toIndex < 0 || toIndex >= _steps.length) return;
    setState(() {
      final step = _steps.removeAt(fromIndex);
      _steps.insert(toIndex, step);
      for (int i = 0; i < _steps.length; i++) {
        _steps[i] = _steps[i].copyWith(stepNumber: i + 1);
      }
    });
  }

  void _deleteStep(int idx) {
    setState(() {
      _steps.removeAt(idx);
      for (int i = 0; i < _steps.length; i++) {
        _steps[i] = _steps[i].copyWith(stepNumber: i + 1);
      }
    });
  }

  void _toggleTeachMode() {
    final teach = TeachModeService();
    if (teach.isRecording) {
      final recorded = teach.stopRecording();
      setState(() {
        for (final step in recorded) {
          _steps.add(step.copyWith(stepNumber: _steps.length + 1));
        }
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content:
              Text('Imported ${recorded.length} steps from your demonstration!'),
          backgroundColor: Colors.indigoAccent,
        ),
      );
    } else {
      teach.startRecording();
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
              'Teach Mode active! Tap/navigate on your screen, then return and tap "Stop".'),
          duration: Duration(seconds: 4),
          backgroundColor: Colors.deepOrangeAccent,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = HubPalette.of(context);

    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 50,
        centerTitle: false,
        title: Text(
          widget.skillToEdit == null ? 'Create Skill' : 'Edit Skill Recipe',
          style: TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: 16.5,
            color: palette.textPrimary,
          ),
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            icon: Icon(Icons.auto_awesome_rounded, color: palette.accentFg),
            tooltip: 'AI Assist',
            onPressed: _openAiAssist,
          ),
          AppBarActionPill(
            icon: Icons.check_rounded,
            label: 'Save',
            tooltip: 'Save Skill',
            onPressed: _saveSkill,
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
                      Icon(Icons.auto_fix_high_rounded, size: 15),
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
                      Icon(Icons.data_object_rounded, size: 15),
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
          _buildVisualComposerTab(),
          _buildJsonEditorTab(),
        ],
      ),
    );
  }

  Widget _buildVisualComposerTab() {
    final palette = HubPalette.of(context);
    final isTeaching = TeachModeService().isRecording;

    final definitionCard = CompactSectionCard(
      title: 'Skill Definition',
      icon: Icons.tune_rounded,
      collapsible: false,
      trailing: SizedBox(
        height: 28,
        child: Switch(
          value: _isEnabled,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          onChanged: (val) => setState(() => _isEnabled = val),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              InkWell(
                onTap: _showIconPickerDialog,
                borderRadius: BorderRadius.circular(12),
                child: Tooltip(
                  message: 'Choose Icon',
                  child: Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: palette.accentBg,
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(
                        color: palette.borderActive.withValues(alpha: 0.45),
                      ),
                    ),
                    child: Icon(
                      _getIconData(_selectedIcon),
                      color: palette.accentFg,
                      size: 21,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextFormField(
                  controller: _nameController,
                  style: TextStyle(fontSize: 13.5, color: palette.textPrimary),
                  decoration: palette.inputDecoration(
                    labelText: 'Skill Name *',
                    hintText: 'e.g. Send WhatsApp Message',
                  ),
                  validator: (val) => val == null || val.trim().isEmpty
                      ? 'Name is required'
                      : null,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          TextFormField(
            controller: _descController,
            maxLines: 2,
            style: TextStyle(fontSize: 13, color: palette.textPrimary),
            decoration: palette.inputDecoration(
              labelText: 'Goal & Capabilities Description *',
              hintText: 'What this skill accomplishes for intent matching',
            ),
            validator: (val) => val == null || val.trim().isEmpty
                ? 'Description is required'
                : null,
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextFormField(
                  controller: _categoryController,
                  style: TextStyle(fontSize: 13, color: palette.textPrimary),
                  decoration: palette.inputDecoration(
                    labelText: 'Category',
                    hintText: 'e.g. Messaging, Media, System',
                  ),
                ),
              ),
              const SizedBox(width: 8),
              PopupMenuButton<String>(
                tooltip: 'Category Presets',
                onSelected: (cat) =>
                    setState(() => _categoryController.text = cat),
                itemBuilder: (ctx) => _categoryPresets
                    .map(
                      (cat) => PopupMenuItem<String>(
                        value: cat,
                        child: Text(cat, style: const TextStyle(fontSize: 13)),
                      ),
                    )
                    .toList(),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                  decoration: BoxDecoration(
                    color: palette.accentBg,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: palette.borderActive.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Text(
                    'Presets ▾',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: palette.accentFg,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          TextFormField(
            controller: _keywordsController,
            style: TextStyle(fontSize: 13, color: palette.textPrimary),
            decoration: palette.inputDecoration(
              labelText: 'Trigger Phrases / Keywords (comma-separated)',
              hintText: 'e.g. send message, text whatsapp, chat',
            ),
          ),
        ],
      ),
    );

    final variablesCard = CompactSectionCard(
      title: 'Dynamic Variables',
      icon: Icons.data_array_rounded,
      collapsible: true,
      initiallyExpanded: _parameters.isNotEmpty,
      expandOnWideTablet: true,
      summary: _parameters.isEmpty
          ? 'None (fixed steps)'
          : '${_parameters.length} variable${_parameters.length == 1 ? '' : 's'}',
      trailing: TextButton.icon(
        style: TextButton.styleFrom(
          visualDensity: VisualDensity.compact,
          foregroundColor: palette.accentFg,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          minimumSize: const Size(0, 28),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        onPressed: () => _addParameterDialog(),
        icon: const Icon(Icons.add_rounded, size: 16),
        label: const Text('Add', style: TextStyle(fontSize: 12)),
      ),
      child: _parameters.isEmpty
          ? Text(
              'No variables defined. Tap "+ Add" to extract placeholders like {recipient}.',
              style: TextStyle(
                fontSize: 12,
                fontStyle: FontStyle.italic,
                color: palette.textSecondary,
              ),
            )
          : Column(
              children: _parameters.asMap().entries.map((entry) {
                final idx = entry.key;
                final param = entry.value;
                return Padding(
                  padding: EdgeInsets.only(
                      bottom: idx < _parameters.length - 1 ? 6 : 0),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => _addParameterDialog(param, idx),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 7),
                      decoration: BoxDecoration(
                        color: palette.surfaceInset,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: palette.borderSubtle),
                      ),
                      child: Row(
                        children: [
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 130),
                            child: MicroMetaPill(
                              label: '{${param.name}}',
                              fg: palette.accentFg,
                              bg: palette.accentBg,
                              monospace: true,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  param.description.isNotEmpty
                                      ? param.description
                                      : 'No description',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                    color: palette.textPrimary,
                                  ),
                                ),
                                Text(
                                  '${param.type} · ${param.isRequired ? "Required" : "Optional"}${param.defaultValue != null ? " · Default: ${param.defaultValue}" : ""}',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    color: palette.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            icon: Icon(Icons.delete_outline_rounded,
                                size: 17, color: palette.dangerFg),
                            tooltip: 'Delete Variable',
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(
                                minWidth: 28, minHeight: 28),
                            onPressed: () =>
                                setState(() => _parameters.removeAt(idx)),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
    );

    final actionSequenceCard = CompactSectionCard(
      title: 'Action Sequence',
      icon: Icons.format_list_numbered_rounded,
      collapsible: false,
      summary:
          '${_steps.length} step${_steps.length == 1 ? '' : 's'} executed deterministically',
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextButton.icon(
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              foregroundColor:
                  isTeaching ? palette.dangerFg : palette.warningFg,
              padding: const EdgeInsets.symmetric(horizontal: 6),
              minimumSize: const Size(0, 28),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: _toggleTeachMode,
            icon: Icon(
              isTeaching
                  ? Icons.stop_circle_rounded
                  : Icons.fiber_manual_record_rounded,
              size: 14,
            ),
            label: Text(
              isTeaching ? 'Stop' : 'Demo',
              style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
            ),
          ),
          const SizedBox(width: 4),
          FilledButton.tonalIcon(
            style: FilledButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 9),
              minimumSize: const Size(0, 28),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: () => _openStepComposerDialog(),
            icon: const Icon(Icons.add_rounded, size: 15),
            label: const Text('Step', style: TextStyle(fontSize: 11.5)),
          ),
        ],
      ),
      child: _steps.isEmpty
          ? Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 18),
              decoration: BoxDecoration(
                color: palette.surfaceInset,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: palette.borderSubtle),
              ),
              child: Column(
                children: [
                  Icon(Icons.touch_app_outlined,
                      size: 28, color: palette.textSecondary),
                  const SizedBox(height: 6),
                  Text(
                    'No action steps yet',
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 13,
                      color: palette.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Tap "+ Step" to add an action or "Demo" to record touches.',
                    textAlign: TextAlign.center,
                    style:
                        TextStyle(fontSize: 11.5, color: palette.textSecondary),
                  ),
                ],
              ),
            )
          : Column(
              children: _steps.asMap().entries.map((entry) {
                final idx = entry.key;
                final step = entry.value;
                final actionColor =
                    _getActionColor(step.actionTypeHint, palette);
                final actionIcon = _getActionIcon(step.actionTypeHint);

                return Padding(
                  padding:
                      EdgeInsets.only(bottom: idx < _steps.length - 1 ? 8 : 0),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(10),
                    onTap: () => _openStepComposerDialog(step, idx),
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(10, 8, 6, 8),
                      decoration: BoxDecoration(
                        color: palette.surfaceInset,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: step.requiresConfirmation
                              ? palette.warningFg.withValues(alpha: 0.65)
                              : palette.borderSubtle,
                          width: step.requiresConfirmation ? 1.3 : 1.0,
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                width: 20,
                                height: 20,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: actionColor.withValues(alpha: 0.2),
                                  shape: BoxShape.circle,
                                ),
                                child: Text(
                                  '${idx + 1}',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w800,
                                    color: actionColor,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              MicroMetaPill(
                                icon: actionIcon,
                                label:
                                    step.actionTypeHint?.toUpperCase() ?? 'ACTION',
                                fg: actionColor,
                                bg: actionColor.withValues(alpha: 0.14),
                              ),
                              if (step.targetAppPackage != null &&
                                  step.targetAppPackage!.trim().isNotEmpty) ...[
                                const SizedBox(width: 5),
                                Expanded(
                                  child: Align(
                                    alignment: Alignment.centerLeft,
                                    child: MicroMetaPill(
                                      label: step.targetAppPackage!,
                                      fg: palette.textSecondary,
                                      bg: palette.neutralChipBg,
                                      borderColor: palette.borderSubtle,
                                      monospace: true,
                                    ),
                                  ),
                                ),
                              ] else
                                const Spacer(),
                              if (step.requiresConfirmation)
                                Padding(
                                  padding: const EdgeInsets.only(left: 4),
                                  child: Icon(
                                    Icons.shield_rounded,
                                    size: 14,
                                    color: palette.warningFg,
                                  ),
                                ),
                              PopupMenuButton<String>(
                                icon: Icon(
                                  Icons.more_vert_rounded,
                                  size: 17,
                                  color: palette.textSecondary,
                                ),
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(
                                    minWidth: 28, minHeight: 28),
                                tooltip: 'Step Actions',
                                onSelected: (action) {
                                  switch (action) {
                                    case 'up':
                                      _moveStep(idx, idx - 1);
                                      break;
                                    case 'down':
                                      _moveStep(idx, idx + 1);
                                      break;
                                    case 'duplicate':
                                      _duplicateStep(idx);
                                      break;
                                    case 'edit':
                                      _openStepComposerDialog(step, idx);
                                      break;
                                    case 'delete':
                                      _deleteStep(idx);
                                      break;
                                  }
                                },
                                itemBuilder: (ctx) => [
                                  if (idx > 0)
                                    const PopupMenuItem(
                                      value: 'up',
                                      child: Row(children: [
                                        Icon(Icons.arrow_upward_rounded,
                                            size: 16),
                                        SizedBox(width: 8),
                                        Text('Move Up'),
                                      ]),
                                    ),
                                  if (idx < _steps.length - 1)
                                    const PopupMenuItem(
                                      value: 'down',
                                      child: Row(children: [
                                        Icon(Icons.arrow_downward_rounded,
                                            size: 16),
                                        SizedBox(width: 8),
                                        Text('Move Down'),
                                      ]),
                                    ),
                                  const PopupMenuItem(
                                    value: 'duplicate',
                                    child: Row(children: [
                                      Icon(Icons.copy_rounded, size: 16),
                                      SizedBox(width: 8),
                                      Text('Duplicate'),
                                    ]),
                                  ),
                                  const PopupMenuItem(
                                    value: 'edit',
                                    child: Row(children: [
                                      Icon(Icons.edit_outlined, size: 16),
                                      SizedBox(width: 8),
                                      Text('Edit Step'),
                                    ]),
                                  ),
                                  const PopupMenuDivider(),
                                  PopupMenuItem(
                                    value: 'delete',
                                    child: Row(children: [
                                      Icon(Icons.delete_outline_rounded,
                                          size: 16, color: palette.dangerFg),
                                      const SizedBox(width: 8),
                                      Text('Delete',
                                          style: TextStyle(
                                              color: palette.dangerFg)),
                                    ]),
                                  ),
                                ],
                              ),
                            ],
                          ),
                          const SizedBox(height: 5),
                          Text(
                            step.instruction,
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 13,
                              color: palette.textPrimary,
                            ),
                          ),
                          if (step.isComposableReference) ...[
                            const SizedBox(height: 3),
                            Text(
                              'Reuses: ${step.referencedSkillId}${step.parameterMappings.isNotEmpty ? " (${step.parameterMappings.entries.map((e) => '${e.key}=${e.value}').join(', ')})" : ""}',
                              style: TextStyle(
                                fontSize: 11,
                                color: palette.accentFg,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                          if (step.requiresConfirmation) ...[
                            const SizedBox(height: 3),
                            Text(
                              step.confirmationMessage != null &&
                                      step.confirmationMessage!.isNotEmpty
                                  ? 'Confirm: "${step.confirmationMessage}"'
                                  : 'Confirmation checkpoint enabled',
                              style: TextStyle(
                                fontSize: 11,
                                color: palette.warningFg,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
    );

    return Form(
      key: _formKey,
      child: ResponsiveTwoColumnEditor(
        leftChildren: [definitionCard, variablesCard],
        rightChildren: [actionSequenceCard],
      ),
    );
  }

  Widget _buildJsonEditorTab() {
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
                'Skill JSON Schema',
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
                onPressed: () {
                  try {
                    final obj = jsonDecode(_jsonController.text);
                    const encoder = JsonEncoder.withIndent('  ');
                    _jsonController.text = encoder.convert(obj);
                    setState(() => _jsonError = null);
                  } catch (e) {
                    setState(() => _jsonError = 'Format error: $e');
                  }
                },
              ),
              IconButton(
                icon: Icon(Icons.copy_rounded,
                    size: 17, color: palette.textSecondary),
                tooltip: 'Copy JSON',
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: _jsonController.text));
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                        content: Text('Skill JSON copied to clipboard!')),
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
                    _jsonError!,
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
                height: 1.4,
                color: palette.textPrimary,
              ),
              decoration: palette.inputDecoration(
                hintText: '{\n  "id": "...",\n  "name": "..."\n}',
              ),
            ),
          ),
        ),
      ],
    );
  }
}
