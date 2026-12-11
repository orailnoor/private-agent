import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../main.dart';
import '../services/ai_service.dart';
import '../services/shizuku_service.dart';
import '../services/screen_automation_service.dart';
import '../services/telegram_service.dart';
import '../models/agent_persona.dart';
import '../models/custom_skill.dart';
import '../services/persona_service.dart';
import '../services/custom_skill_service.dart';
import 'task_history_screen.dart';
import 'skills_personas_screen.dart';
import 'skill_editor_screen.dart';
import 'persona_editor_screen.dart';
import 'transfer_hub_screen.dart';
import 'about_screen.dart';
import 'package:flutter_overlay_window/flutter_overlay_window.dart';
import '../config/feature_flags.dart';
import '../config/flavor_config.dart';
import '../services/hitl_settings_service.dart';
import '../services/device_tools_service.dart';
import '../services/hardware_settings_service.dart';
import '../widgets/compact_hub_ui.dart';

class SettingsScreen extends StatefulWidget {
  final AiService aiService;
  final ShizukuService shizukuService;
  final ScreenAutomationService screenAutomationService;
  final TelegramService telegramService;

  const SettingsScreen({
    super.key,
    required this.aiService,
    required this.shizukuService,
    required this.screenAutomationService,
    required this.telegramService,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen>
    with WidgetsBindingObserver {
  late TextEditingController _apiKeyController;
  late TextEditingController _baseUrlController;
  late TextEditingController _modelController;
  late TextEditingController _telegramTokenController;
  late TextEditingController _telegramChatIdController;
  bool _obscureKey = true;
  bool _telegramEnabled = false;
  bool _telegramChatIdEdited = false;
  bool _isSendingTelegramTest = false;
  bool _autoProceedOnPersonaTimeout = false;
  bool _attachScreenshotOnTask = false;
  int _hitlTimeoutMinutes = HitlSettingsService.defaultTimeoutMinutes;
  bool _hitlAllowScreenshots = HitlSettingsService.defaultAllowScreenshots;
  double _maxSteps = 15;
  bool _disableMaxSteps = false;
  late TextEditingController _maxTokensController;
  double _temperature = 1.0;
  bool _useScreenCompression = true;
  bool _useSystemPrompt = true;
  bool _enableVerbosePromptTrace = false;
  bool _floatingIconEnabled = false;
  bool _isOverlayPermissionGranted = false;
  bool _backgroundServiceEnabled = true;
  bool _isIgnoringBatteryOptimizations = false;
  bool _canScheduleExactAlarms = true;
  bool _canDrawOverlays = false;
  bool _canUseFullScreenIntent = true;
  bool _isNotificationAccessGranted = false;
  bool _isNotificationPolicyGranted = false;
  bool _isReceiveSmsGranted = false;
  bool _isCallLogGranted = false;
  bool _isAccessibilityEnabled = false;
  bool _allowBgCamera = true;
  bool _allowBgMic = true;
  bool _allowBgLocation = true;
  List<Map<String, dynamic>> _safFolders = const [];
  final ScrollController _scrollController = ScrollController();

  final PersonaService _personaService = PersonaService();
  final CustomSkillService _customSkillService = CustomSkillService();
  List<AgentPersona> _allPersonas = [];
  List<CustomSkill> _allSkills = [];
  AgentPersona? _currentActivePersona;
  AppVersionInfo _appVersionInfo = AppVersionInfo.fallback();

  final Map<String, PermissionStatus> _permissions = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _apiKeyController = TextEditingController(text: widget.aiService.apiKey);
    _baseUrlController = TextEditingController(text: widget.aiService.baseUrl);
    _modelController = TextEditingController(text: widget.aiService.model);
    _telegramTokenController = TextEditingController(
      text: widget.telegramService.botToken,
    );
    _telegramChatIdController = TextEditingController(
      text: widget.telegramService.lastActiveChatId ?? '',
    );
    _telegramEnabled = widget.telegramService.isEnabled;
    _autoProceedOnPersonaTimeout =
        widget.telegramService.autoProceedOnPersonaTimeout;
    _attachScreenshotOnTask =
        widget.telegramService.attachScreenshotOnTaskComplete;
    _hitlTimeoutMinutes = HitlSettingsService().timeoutMinutes;
    _hitlAllowScreenshots = HitlSettingsService().allowScreenshots;
    HitlSettingsService().init().then((_) {
      if (mounted) {
        setState(() {
          _hitlTimeoutMinutes = HitlSettingsService().timeoutMinutes;
          _hitlAllowScreenshots = HitlSettingsService().allowScreenshots;
        });
      }
    });
    _maxSteps = widget.aiService.rawMaxSteps.toDouble();
    _disableMaxSteps = widget.aiService.disableMaxSteps;
    _temperature = widget.aiService.temperature;
    _maxTokensController = TextEditingController(
      text: widget.aiService.maxTokens.toString(),
    );
    _useScreenCompression = widget.aiService.useScreenCompression;
    _useSystemPrompt = widget.aiService.useSystemPrompt;
    _enableVerbosePromptTrace = widget.aiService.enableVerbosePromptTrace;

    // Auto-save listeners
    _apiKeyController.addListener(_autoSave);
    _baseUrlController.addListener(_autoSave);
    _modelController.addListener(_autoSave);
    _telegramTokenController.addListener(_autoSave);
    _maxTokensController.addListener(_autoSave);

    _checkPermissions();
    _loadBackgroundSettings();
    _loadDeviceToolsState();
    _syncTelegramChatIdFromPrefs();
    _loadAppVersionInfo();
    if (FeatureFlags.floatingOverlayEnabled) {
      _checkOverlayStatus();
    }
    _initPersonasAndSkills();
    _personaService.activePersonaNotifier.addListener(_onActivePersonaChanged);
  }

  Future<void> _loadAppVersionInfo() async {
    final info = await widget.screenAutomationService.getAppVersionInfo();
    if (!mounted) return;
    setState(() {
      _appVersionInfo = info;
    });
  }

  Future<void> _loadBackgroundSettings() async {
    final prefs = await SharedPreferences.getInstance();
    final bgEnabled = prefs.getBool('background_service_enabled') ?? true;
    final isIgnoring = await widget.screenAutomationService.isIgnoringBatteryOptimizations();
    final canAlarm = await widget.screenAutomationService.canScheduleExactAlarms();
    final canOverlays = await widget.screenAutomationService.checkOverlayPermission();
    final canFullScreen = await widget.screenAutomationService.canUseFullScreenIntent();
    if (mounted) {
      setState(() {
        _backgroundServiceEnabled = bgEnabled;
        _isIgnoringBatteryOptimizations = isIgnoring;
        _canScheduleExactAlarms = canAlarm;
        _canDrawOverlays = canOverlays;
        _canUseFullScreenIntent = canFullScreen;
      });
    }
  }

  Future<void> _checkBatteryOptimizationStatus() async {
    final isIgnoring = await widget.screenAutomationService.isIgnoringBatteryOptimizations();
    final canAlarm = await widget.screenAutomationService.canScheduleExactAlarms();
    final canOverlays = await widget.screenAutomationService.checkOverlayPermission();
    final canFullScreen = await widget.screenAutomationService.canUseFullScreenIntent();
    if (mounted) {
      setState(() {
        _isIgnoringBatteryOptimizations = isIgnoring;
        _canScheduleExactAlarms = canAlarm;
        _canDrawOverlays = canOverlays;
        _canUseFullScreenIntent = canFullScreen;
      });
    }
  }

  Future<void> _checkOverlayStatus() async {
    bool isActive = await FlutterOverlayWindow.isActive();
    bool isGranted = await FlutterOverlayWindow.isPermissionGranted();
    if (mounted) {
      setState(() {
        _floatingIconEnabled = isActive;
        _isOverlayPermissionGranted = isGranted;
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _personaService.activePersonaNotifier.removeListener(_onActivePersonaChanged);
    _apiKeyController.removeListener(_autoSave);
    _baseUrlController.removeListener(_autoSave);
    _modelController.removeListener(_autoSave);
    _telegramTokenController.removeListener(_autoSave);
    _maxTokensController.removeListener(_autoSave);
    _apiKeyController.dispose();
    _baseUrlController.dispose();
    _modelController.dispose();
    _telegramTokenController.dispose();
    _telegramChatIdController.dispose();
    _maxTokensController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _onActivePersonaChanged() {
    if (mounted) {
      setState(() {
        _currentActivePersona = _personaService.activePersonaNotifier.value;
      });
    }
  }

  Future<void> _initPersonasAndSkills() async {
    await _customSkillService.init();
    await _personaService.init();
    if (mounted) {
      setState(() {
        _allPersonas = _personaService.getAllPersonas();
        _allSkills = _customSkillService.getAllSkills(includeDisabled: true);
        _currentActivePersona = _personaService.getActivePersona();
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _checkPermissions();
      _checkBatteryOptimizationStatus();
      _syncTelegramChatIdFromPrefs();
      if (FeatureFlags.floatingOverlayEnabled) {
        _checkOverlayStatus();
      }
    }
  }

  Future<void> _syncTelegramChatIdFromPrefs() async {
    if (_telegramChatIdEdited || _telegramChatIdController.text.isNotEmpty) {
      return;
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      try {
        await prefs.reload();
      } catch (_) {}
      final savedChatId =
          (prefs.getString('telegram_last_chat_id') ?? '').trim();
      if (!mounted ||
          _telegramChatIdEdited ||
          _telegramChatIdController.text.isNotEmpty ||
          savedChatId.isEmpty) {
        return;
      }
      _telegramChatIdController.text = savedChatId;
    } catch (_) {}
  }

  Future<void> _loadDeviceToolsState() async {
    final hw = HardwareSettingsService();
    await hw.init();
    final folders = await DeviceToolsService().getSafFolders();
    final dndAccess =
        await DeviceToolsService().isNotificationPolicyAccessGranted();
    if (!mounted) return;
    setState(() {
      _allowBgCamera = hw.allowBackgroundCamera;
      _allowBgMic = hw.allowBackgroundMic;
      _allowBgLocation = hw.allowBackgroundLocation;
      _safFolders = folders;
      _isNotificationPolicyGranted = dndAccess;
    });
  }

  Future<void> _checkPermissions() async {
    final perms = {
      'Camera': Permission.camera,
      'Microphone': Permission.microphone,
      'Photos & Media': Permission.photos,
      'Videos': Permission.videos,
      'Audio Files': Permission.audio,
      'Location': Permission.location,
      'Contacts': Permission.contacts,
      'Phone': Permission.phone,
      'SMS': Permission.sms,
      'Notifications': Permission.notification,
    };

    for (final entry in perms.entries) {
      try {
        _permissions[entry.key] = await entry.value.status;
      } catch (_) {}
    }
    var overlayGranted = false;
    if (FeatureFlags.floatingOverlayEnabled) {
      try {
        overlayGranted = await FlutterOverlayWindow.isPermissionGranted();
      } catch (_) {}
    }
    final notifAccess =
        await widget.screenAutomationService.isNotificationAccessEnabled();
    final accessibilityEnabled =
        await widget.screenAutomationService.isServiceRunning();
    final nativePerms =
        await widget.screenAutomationService.checkNativePermissions(const [
      'android.permission.RECEIVE_SMS',
      'android.permission.READ_CALL_LOG',
      'android.permission.READ_SMS',
    ]);
    if (mounted) {
      setState(() {
        _isOverlayPermissionGranted = overlayGranted;
        _isNotificationAccessGranted = notifAccess;
        _isAccessibilityEnabled = accessibilityEnabled;
        _isReceiveSmsGranted =
            (nativePerms['android.permission.RECEIVE_SMS'] ?? false) ||
                (nativePerms['android.permission.READ_SMS'] ?? false);
        _isCallLogGranted =
            nativePerms['android.permission.READ_CALL_LOG'] ?? false;
      });
    }
    final dndPolicyAccess =
        await DeviceToolsService().isNotificationPolicyAccessGranted();
    if (mounted && dndPolicyAccess != _isNotificationPolicyGranted) {
      setState(() {
        _isNotificationPolicyGranted = dndPolicyAccess;
      });
    }
  }

  Future<void> _requestPermission(String name, Permission permission) async {
    final status = await permission.request();
    setState(() => _permissions[name] = status);
  }

  void _autoSave() {
    widget.aiService.saveSettings(
      apiKey: _apiKeyController.text.trim(),
      baseUrl: _baseUrlController.text.trim(),
      model: _modelController.text.trim(),
    );

    final chatIdText = _telegramChatIdController.text.trim();
    widget.telegramService.saveSettings(
      botToken: _telegramTokenController.text.trim(),
      isEnabled: _telegramEnabled,
      chatId: chatIdText.isEmpty ? null : chatIdText,
      clearChatId: _telegramChatIdEdited && chatIdText.isEmpty,
      autoProceedOnPersonaTimeout: _autoProceedOnPersonaTimeout,
      attachScreenshotOnTaskComplete: _attachScreenshotOnTask,
      hitlTimeoutMinutes: _hitlTimeoutMinutes,
      allowHitlScreenshots: _hitlAllowScreenshots,
    );

    widget.aiService.saveMaxSteps(_maxSteps.toInt());
    widget.aiService.saveDisableMaxSteps(_disableMaxSteps);
    widget.aiService.saveAdvancedSettings(
      temperature: _temperature,
      maxTokens: int.tryParse(_maxTokensController.text) ?? 1024,
      useScreenCompression: _useScreenCompression,
      useSystemPrompt: _useSystemPrompt,
      enableVerbosePromptTrace: _enableVerbosePromptTrace,
    );

    SharedPreferences.getInstance().then((prefs) {
      prefs.setBool('background_service_enabled', _backgroundServiceEnabled);
    });
  }

  Future<void> _fetchModels() async {
    final baseUrl = _baseUrlController.text.trim();
    final apiKey = _apiKeyController.text.trim();

    if (baseUrl.isEmpty || apiKey.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please enter Base URL and API Key first.'),
        ),
      );
      return;
    }

    // Show loading
    bool isLoadingDialogOpen = true;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => const PopScope(
        canPop: false,
        child: Center(child: CircularProgressIndicator()),
      ),
    ).whenComplete(() {
      isLoadingDialogOpen = false;
    });

    final List<String> models;
    try {
      models = await widget.aiService.fetchAvailableModels(baseUrl, apiKey);
    } finally {
      // Hide loading without ever popping SettingsScreen itself
      if (isLoadingDialogOpen && mounted) {
        Navigator.of(context, rootNavigator: true).pop();
      }
    }

    if (models.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('No models found or error fetching models.'),
          ),
        );
      }
      return;
    }

    if (mounted) {
      final isNvidia = AiService.isNvidiaBaseUrl(baseUrl);
      showDialog(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(
            isNvidia ? 'Select a Free NVIDIA Model' : 'Select a Model',
          ),
          content: SizedBox(
            width: double.maxFinite,
            height: 300,
            child: ListView.builder(
              itemCount: models.length,
              itemBuilder: (context, index) {
                return ListTile(
                  title: Text(models[index]),
                  onTap: () {
                    setState(() {
                      _modelController.text = models[index];
                    });
                    Navigator.pop(context);
                  },
                );
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
          ],
        ),
      );
    }
  }

  Widget _buildSettingsCard({
    required IconData icon,
    required String title,
    String? subtitle,
    required List<Widget> children,
    required bool isDark,
  }) {
    return Card(
      margin: const EdgeInsets.only(bottom: 20),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: Theme.of(context).primaryColor.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    icon,
                    color: Theme.of(context).primaryColor,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      if (subtitle != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          subtitle,
                          style: TextStyle(
                            fontSize: 12,
                            color: isDark
                                ? const Color(0xFF94A3B8)
                                : const Color(0xFF475569),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            ...children,
          ],
        ),
      ),
    );
  }

  InputDecoration _buildInputDecoration({
    required String labelText,
    required String hintText,
    Widget? prefixIcon,
    Widget? suffixIcon,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return InputDecoration(
      labelText: labelText,
      hintText: hintText,
      prefixIcon: prefixIcon,
      suffixIcon: suffixIcon,
      filled: true,
      fillColor: isDark ? const Color(0xFF0F172A) : const Color(0xFFF8FAFC),
      labelStyle: TextStyle(
        color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
        fontSize: 13,
        fontWeight: FontWeight.w600,
      ),
      hintStyle: TextStyle(
        color: isDark ? const Color(0xFF475569) : const Color(0xFF94A3B8),
        fontSize: 13,
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(
          color: isDark ? const Color(0xFF1E293B) : const Color(0xFFE2E8F0),
          width: 1.2,
        ),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(
          color: isDark ? const Color(0xFF1E293B) : const Color(0xFFE2E8F0),
          width: 1.2,
        ),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(
          color: Theme.of(context).colorScheme.primary,
          width: 1.8,
        ),
      ),
      floatingLabelBehavior: FloatingLabelBehavior.auto,
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'Settings',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
      ),
      body: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(overscroll: false),
        child: SingleChildScrollView(
          controller: _scrollController,
          primary: false,
          physics: const AlwaysScrollableScrollPhysics(
            parent: ClampingScrollPhysics(),
          ),
          padding: EdgeInsets.fromLTRB(
            16,
            16,
            16,
            40 + MediaQuery.paddingOf(context).bottom,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
          // 1. Appearance Card
          _buildSettingsCard(
            icon: Icons.palette_outlined,
            title: 'Appearance',
            subtitle: 'Choose your preferred color theme',
            isDark: isDark,
            children: [
              ValueListenableBuilder<ThemeMode>(
                valueListenable: themeNotifier,
                builder: (context, currentMode, _) {
                  return SizedBox(
                    width: double.infinity,
                    child: SegmentedButton<ThemeMode>(
                      style: SegmentedButton.styleFrom(
                        selectedBackgroundColor: Theme.of(
                          context,
                        ).colorScheme.primary,
                        selectedForegroundColor: Colors.white,
                        backgroundColor: isDark
                            ? const Color(0xFF1E293B)
                            : Colors.white,
                        foregroundColor: isDark ? Colors.white : Colors.black87,
                        side: BorderSide(
                          color: isDark
                              ? const Color(0xFF334155)
                              : const Color(0xFFE2E8F0),
                        ),
                      ),
                      segments: [
                        ButtonSegment(
                          value: ThemeMode.system,
                          label: const Text(
                            'System',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 12,
                            ),
                          ),
                          icon: const Icon(Icons.brightness_auto, size: 16),
                        ),
                        ButtonSegment(
                          value: ThemeMode.light,
                          label: const Text(
                            'Light',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 12,
                            ),
                          ),
                          icon: const Icon(Icons.light_mode, size: 16),
                        ),
                        ButtonSegment(
                          value: ThemeMode.dark,
                          label: const Text(
                            'Dark',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 12,
                            ),
                          ),
                          icon: const Icon(Icons.dark_mode, size: 16),
                        ),
                      ],
                      selected: {currentMode},
                      onSelectionChanged: (Set<ThemeMode> newSelection) async {
                        final mode = newSelection.first;
                        themeNotifier.value = mode;
                        final prefs = await SharedPreferences.getInstance();
                        await prefs.setString('themeMode', mode.name);
                      },
                    ),
                  );
                },
              ),
            ],
          ),

          // 2. AI Engine Config Card
          _buildSettingsCard(
            icon: Icons.psychology_outlined,
            title: 'AI Engine Configuration',
            subtitle: 'Supports any OpenAI-compatible API endpoint',
            isDark: isDark,
            children: [
              TextField(
                controller: _apiKeyController,
                decoration: _buildInputDecoration(
                  labelText: 'API Key',
                  hintText: 'sk-...',
                  prefixIcon: const Icon(Icons.key_rounded, size: 18),
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscureKey ? Icons.visibility_off : Icons.visibility,
                      size: 18,
                    ),
                    onPressed: () => setState(() => _obscureKey = !_obscureKey),
                  ),
                ),
                obscureText: _obscureKey,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _baseUrlController,
                decoration: _buildInputDecoration(
                  labelText: 'API Base URL',
                  hintText: 'https://api.deepseek.com',
                  prefixIcon: const Icon(Icons.dns_rounded, size: 18),
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  ActionChip(
                    label: const Text(
                      'Local Server',
                      style: TextStyle(fontSize: 11),
                    ),
                    tooltip: 'For local Llama.cpp or LM Studio',
                    onPressed: () =>
                        _baseUrlController.text = 'http://192.168.1.X:8080/v1',
                  ),
                  ActionChip(
                    label: const Text(
                      'Ollama Cloud',
                      style: TextStyle(fontSize: 11),
                    ),
                    onPressed: () {
                      _baseUrlController.text = 'https://ollama.com/v1';
                      _modelController.text = 'gemma3:4b';
                    },
                  ),
                  ActionChip(
                    label: const Text(
                      'DeepSeek',
                      style: TextStyle(fontSize: 11),
                    ),
                    onPressed: () =>
                        _baseUrlController.text = 'https://api.deepseek.com',
                  ),
                  ActionChip(
                    label: const Text('Groq', style: TextStyle(fontSize: 11)),
                    onPressed: () => _baseUrlController.text =
                        'https://api.groq.com/openai/v1',
                  ),
                  ActionChip(
                    avatar: const Icon(Icons.memory_rounded, size: 16),
                    label: const Text('NVIDIA', style: TextStyle(fontSize: 11)),
                    tooltip: 'NVIDIA NIM free endpoints',
                    onPressed: () {
                      _baseUrlController.text = AiService.nvidiaBaseUrl;
                      _modelController.text = AiService.nvidiaDefaultModel;
                    },
                  ),
                  ActionChip(
                    label: const Text('Custom', style: TextStyle(fontSize: 11)),
                    tooltip: 'Clear fields',
                    onPressed: () {
                      _baseUrlController.clear();
                      _apiKeyController.clear();
                      _modelController.clear();
                    },
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _modelController,
                      decoration: _buildInputDecoration(
                        labelText: 'Model',
                        hintText: 'deepseek-chat',
                        prefixIcon: const Icon(
                          Icons.smart_toy_rounded,
                          size: 18,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ElevatedButton.icon(
                    onPressed: _fetchModels,
                    icon: const Icon(
                      Icons.cloud_download,
                      size: 18,
                      color: Colors.white,
                    ),
                    label: const Text(
                      'Fetch',
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      ),
                    ),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Theme.of(context).colorScheme.primary,
                      elevation: 0,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 14,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),

          // 3. Parameters & Tuning Card
          _buildSettingsCard(
            icon: Icons.tune_outlined,
            title: 'Tuning & Boundaries',
            subtitle: 'Configure LLM agent parameters',
            isDark: isDark,
            children: [
              SwitchListTile(
                title: const Text('Disable Maximum Steps'),
                subtitle: const Text(
                  '⚠️ Can cause infinite loops.',
                  style: TextStyle(color: Colors.orange, fontSize: 12),
                ),
                value: _disableMaxSteps,
                onChanged: (bool value) {
                  setState(() {
                    _disableMaxSteps = value;
                  });
                  _autoSave();
                },
                contentPadding: EdgeInsets.zero,
              ),
              if (!_disableMaxSteps) ...[
                const SizedBox(height: 8),
                Text(
                  'Maximum Steps Per Task: ${_maxSteps.toInt()}',
                  style: const TextStyle(
                    fontWeight: FontWeight.w500,
                    fontSize: 13,
                  ),
                ),
                Slider(
                  value: _maxSteps,
                  min: 5,
                  max: 50,
                  divisions: 45,
                  label: _maxSteps.toInt().toString(),
                  onChanged: (value) {
                    setState(() {
                      _maxSteps = value;
                    });
                  },
                  onChangeEnd: (value) {
                    _autoSave();
                  },
                ),
              ],
              const SizedBox(height: 12),
              TextField(
                controller: _maxTokensController,
                keyboardType: TextInputType.number,
                decoration: _buildInputDecoration(
                  labelText: 'Context Limit (Max Tokens)',
                  hintText: '1024',
                  prefixIcon: const Icon(Icons.token_rounded, size: 18),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'Temperature: ${_temperature.toStringAsFixed(2)}',
                style: const TextStyle(
                  fontWeight: FontWeight.w500,
                  fontSize: 13,
                ),
              ),
              Slider(
                value: _temperature,
                min: 0.0,
                max: 2.0,
                divisions: 20,
                label: _temperature.toStringAsFixed(2),
                onChanged: (value) {
                  setState(() {
                    _temperature = value;
                  });
                },
                onChangeEnd: (value) {
                  _autoSave();
                },
              ),
            ],
          ),

          // 4. Behavior & Extensions Card
          _buildSettingsCard(
            icon: Icons.extension_outlined,
            title: 'Behavior & Extensions',
            subtitle: 'Additional feature flags and overlay options',
            isDark: isDark,
            children: [
              SwitchListTile(
                title: const Text('Use Screen Compression'),
                subtitle: const Text(
                  'Removes duplicate elements to save tokens',
                ),
                value: _useScreenCompression,
                onChanged: (bool value) {
                  setState(() {
                    _useScreenCompression = value;
                  });
                  _autoSave();
                },
                contentPadding: EdgeInsets.zero,
              ),
              SwitchListTile(
                title: const Text('Send System Prompt'),
                subtitle: const Text('Turn off for custom LoRA fine-tunes'),
                value: _useSystemPrompt,
                onChanged: (bool value) {
                  setState(() {
                    _useSystemPrompt = value;
                  });
                  _autoSave();
                },
                contentPadding: EdgeInsets.zero,
              ),
              SwitchListTile(
                title: const Text('Debug Prompt & Skill Trace'),
                subtitle: const Text(
                  'Record full prompts, skill directives, screen dumps, and raw AI outputs in Task History',
                ),
                value: _enableVerbosePromptTrace,
                onChanged: (bool value) {
                  setState(() {
                    _enableVerbosePromptTrace = value;
                  });
                  _autoSave();
                },
                contentPadding: EdgeInsets.zero,
              ),
              if (FeatureFlags.floatingOverlayEnabled)
                SwitchListTile(
                  title: const Text('Enable Floating Agent Icon'),
                  subtitle: const Text('Assign tasks without opening the app'),
                  value: _floatingIconEnabled,
                  onChanged: (val) async {
                    if (val) {
                      bool? isGranted =
                          await FlutterOverlayWindow.isPermissionGranted();
                      if (isGranted != true) {
                        bool? result =
                            await FlutterOverlayWindow.requestPermission();
                        if (result != true) {
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Permission to draw over other apps is required.',
                                ),
                              ),
                            );
                          }
                          return;
                        }
                      }
                      if (await FlutterOverlayWindow.isActive() == false) {
                        await FlutterOverlayWindow.showOverlay(
                          enableDrag: true,
                          overlayTitle: "PrivateAgent",
                          overlayContent: "Floating Assistant",
                          flag: OverlayFlag.focusPointer,
                          alignment: OverlayAlignment.centerRight,
                          visibility: NotificationVisibility.visibilitySecret,
                          positionGravity: PositionGravity.auto,
                          startPosition: const OverlayPosition(0, 200),
                          width: 56,
                          height: 56,
                        );
                      }
                    } else {
                      if (await FlutterOverlayWindow.isActive() == true) {
                        await FlutterOverlayWindow.closeOverlay();
                      }
                    }
                    setState(() => _floatingIconEnabled = val);
                    _autoSave();
                  },
                  contentPadding: EdgeInsets.zero,
                ),
            ],
          ),

          // 5. Telegram Remote Access Card
          _buildSettingsCard(
            icon: Icons.send_and_archive_outlined,
            title: 'Telegram Remote Access',
            subtitle: 'Control your agent remotely from anywhere',
            isDark: isDark,
            children: [
              TextField(
                controller: _telegramTokenController,
                decoration: _buildInputDecoration(
                  labelText: 'Telegram Bot Token',
                  hintText: '123456:ABC-DEF1234ghIkl-zyx57W2v1u123ew11',
                  prefixIcon: const Icon(Icons.send_rounded, size: 18),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _telegramChatIdController,
                keyboardType: TextInputType.number,
                onChanged: (_) {
                  _telegramChatIdEdited = true;
                  _autoSave();
                },
                decoration: _buildInputDecoration(
                  labelText: 'Telegram Chat ID (Auto-linked or Manual)',
                  hintText: 'Auto-filled when you message your bot',
                  prefixIcon: const Icon(Icons.tag_rounded, size: 18),
                ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: _isSendingTelegramTest
                      ? null
                      : () async {
                          setState(() => _isSendingTelegramTest = true);
                          final chatIdText =
                              _telegramChatIdController.text.trim();
                          final res =
                              await TelegramService.sendRoutineTestMessage(
                            botTokenOverride:
                                _telegramTokenController.text.trim(),
                            chatIdOverride:
                                chatIdText.isEmpty ? null : chatIdText,
                          );
                          if (!mounted) return;
                          setState(() => _isSendingTelegramTest = false);
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(res.statusMessage),
                              backgroundColor:
                                  res.ok ? Colors.green.shade700 : null,
                            ),
                          );
                        },
                  icon: _isSendingTelegramTest
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.notifications_active_outlined, size: 16),
                  label: const Text('Send Test Routine Notification'),
                ),
              ),
              SwitchListTile(
                title: const Text('Enable Telegram Bot'),
                subtitle: const Text('Allows remote control via Telegram chat'),
                value: _telegramEnabled,
                onChanged: (val) {
                  setState(() => _telegramEnabled = val);
                  _autoSave();
                },
                contentPadding: EdgeInsets.zero,
              ),
              SwitchListTile(
                title: const Text('Auto-Proceed After Persona Timeout'),
                subtitle: const Text(
                  'If initial Telegram persona confirmation times out (2 min), continue with the suggested persona instead of cancelling (separate from ask_human HITL timeout below)',
                ),
                value: _autoProceedOnPersonaTimeout,
                onChanged: (val) {
                  setState(() => _autoProceedOnPersonaTimeout = val);
                  _autoSave();
                },
                contentPadding: EdgeInsets.zero,
              ),
              const SizedBox(height: 8),
              CompactStepperField(
                label: 'HITL Response Timeout (ask_human)',
                value: _hitlTimeoutMinutes,
                min: HitlSettingsService.minTimeoutMinutes,
                max: HitlSettingsService.maxTimeoutMinutes,
                step: 5,
                longStep: 30,
                suffix: 'm',
                onChanged: (val) {
                  setState(() => _hitlTimeoutMinutes = val);
                  _autoSave();
                },
              ),
              const SizedBox(height: 4),
              SwitchListTile(
                title: const Text('Allow HITL Screenshots'),
                subtitle: const Text(
                  'Attach a redacted screen capture when ask_human or notify_user runs (disable for text-only privacy)',
                ),
                value: _hitlAllowScreenshots,
                onChanged: (val) {
                  setState(() => _hitlAllowScreenshots = val);
                  _autoSave();
                },
                contentPadding: EdgeInsets.zero,
              ),
              SwitchListTile(
                title: const Text('Attach Screenshot After Telegram Tasks'),
                subtitle: const Text(
                  'Send a final screenshot when a Telegram UI automation task completes',
                ),
                value: _attachScreenshotOnTask,
                onChanged: (val) {
                  setState(() => _attachScreenshotOnTask = val);
                  _autoSave();
                },
                contentPadding: EdgeInsets.zero,
              ),
            ],
          ),

          // 24/7 Background Service & Power Card
          _buildSettingsCard(
            icon: Icons.battery_charging_full_rounded,
            title: '24/7 Background Service & Power',
            subtitle: 'Keep agent active to respond to Telegram & scheduled routines when phone is locked',
            isDark: isDark,
            children: [
              SwitchListTile(
                title: const Text('24/7 Background Listener'),
                subtitle: const Text(
                  'Runs persistent low-power listener so routines trigger and Telegram commands respond instantly',
                ),
                value: _backgroundServiceEnabled,
                onChanged: (val) async {
                  setState(() => _backgroundServiceEnabled = val);
                  _autoSave();
                  if (val) {
                    await widget.screenAutomationService.startBackgroundService(
                      botToken: _telegramTokenController.text.trim(),
                      telegramEnabled: _telegramEnabled,
                    );
                  } else {
                    await widget.screenAutomationService.stopBackgroundService();
                  }
                },
                contentPadding: EdgeInsets.zero,
              ),
              const Divider(height: 16),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  _isIgnoringBatteryOptimizations
                      ? Icons.check_circle_rounded
                      : Icons.warning_amber_rounded,
                  color: _isIgnoringBatteryOptimizations
                      ? Colors.green
                      : Colors.orange,
                ),
                title: const Text('Battery Optimization Exemption'),
                subtitle: Text(
                  _isIgnoringBatteryOptimizations
                      ? 'Exempt from battery optimization (Doze mode will not sleep the agent)'
                      : 'Recommended: Exemption allows network & timer execution while locked',
                ),
                trailing: _isIgnoringBatteryOptimizations
                    ? const Chip(
                        label: Text(
                          'Exempt',
                          style: TextStyle(
                            color: Colors.green,
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                          ),
                        ),
                        backgroundColor: Color(0x224CAF50),
                      )
                    : ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                          textStyle: const TextStyle(fontSize: 12),
                        ),
                        onPressed: () async {
                          await widget.screenAutomationService.requestIgnoreBatteryOptimizations();
                          await Future.delayed(const Duration(seconds: 1));
                          _checkBatteryOptimizationStatus();
                        },
                        child: const Text('Exempt'),
                      ),
              ),
              const Divider(height: 16),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  _canScheduleExactAlarms
                      ? Icons.alarm_on_rounded
                      : Icons.alarm_off_rounded,
                  color: _canScheduleExactAlarms
                      ? Colors.green
                      : Colors.orange,
                ),
                title: const Text('Alarms & Reminders Permission'),
                subtitle: Text(
                  _canScheduleExactAlarms
                      ? 'Exact timing allowed: scheduled routines trigger on time even in deep sleep'
                      : 'Required for scheduled routines: grant permission to allow exact time wakeups',
                ),
                trailing: _canScheduleExactAlarms
                    ? const Chip(
                        label: Text(
                          'Granted',
                          style: TextStyle(
                            color: Colors.green,
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                          ),
                        ),
                        backgroundColor: Color(0x224CAF50),
                      )
                    : ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                          textStyle: const TextStyle(fontSize: 12),
                        ),
                        onPressed: () async {
                          await widget.screenAutomationService.requestExactAlarmPermission();
                          await Future.delayed(const Duration(seconds: 1));
                          _checkBatteryOptimizationStatus();
                        },
                        child: const Text('Grant'),
                      ),
              ),
              const Divider(height: 16),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  _canDrawOverlays
                      ? Icons.layers_rounded
                      : Icons.layers_clear_rounded,
                  color: _canDrawOverlays ? Colors.green : Colors.orange,
                ),
                title: const Text('Display Over Other Apps'),
                subtitle: Text(
                  _canDrawOverlays
                      ? 'Granted: agent can launch over background/lockscreen restrictions'
                      : 'Recommended on Vivo/Xiaomi/Android 10+: allows background wakeups',
                ),
                trailing: _canDrawOverlays
                    ? const Chip(
                        label: Text(
                          'Granted',
                          style: TextStyle(
                            color: Colors.green,
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                          ),
                        ),
                        backgroundColor: Color(0x224CAF50),
                      )
                    : ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                          textStyle: const TextStyle(fontSize: 12),
                        ),
                        onPressed: () async {
                          await widget.screenAutomationService.requestOverlayPermission();
                          await Future.delayed(const Duration(seconds: 1));
                          _checkBatteryOptimizationStatus();
                        },
                        child: const Text('Grant'),
                      ),
              ),
              const Divider(height: 16),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  _canUseFullScreenIntent
                      ? Icons.fullscreen_rounded
                      : Icons.fullscreen_exit_rounded,
                  color: _canUseFullScreenIntent ? Colors.green : Colors.orange,
                ),
                title: const Text('Full-Screen Lockscreen Wakeups'),
                subtitle: Text(
                  _canUseFullScreenIntent
                      ? 'Granted: routines & Telegram commands can wake over lockscreen'
                      : 'Required on Android 14+: allow Full Screen Notifications',
                ),
                trailing: _canUseFullScreenIntent
                    ? const Chip(
                        label: Text(
                          'Granted',
                          style: TextStyle(
                            color: Colors.green,
                            fontWeight: FontWeight.bold,
                            fontSize: 12,
                          ),
                        ),
                        backgroundColor: Color(0x224CAF50),
                      )
                    : ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                          textStyle: const TextStyle(fontSize: 12),
                        ),
                        onPressed: () async {
                          await widget.screenAutomationService.requestFullScreenIntentPermission();
                          await Future.delayed(const Duration(seconds: 1));
                          _checkBatteryOptimizationStatus();
                        },
                        child: const Text('Grant'),
                      ),
              ),
              const Divider(height: 16),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(
                  Icons.power_settings_new_rounded,
                  color: Colors.blueAccent,
                ),
                title: const Text('OEM Background & Autostart'),
                subtitle: const Text(
                  'On Vivo, Xiaomi, Oppo, or Samsung: open App Info to enable "Autostart" and set Battery to "Unrestricted" / "High background power".',
                ),
                trailing: OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    textStyle: const TextStyle(fontSize: 12),
                  ),
                  onPressed: () async {
                    await widget.screenAutomationService.openAppDetailsSettings();
                  },
                  child: const Text('Open Settings'),
                ),
              ),
            ],
          ),

          // 6. Accessibility Screen Control Card
          _buildSettingsCard(
            icon: Icons.visibility_outlined,
            title: 'Screen Control (Accessibility)',
            subtitle: 'Required to read screen and perform automated clicks',
            isDark: isDark,
            children: [_buildAccessibilityCard()],
          ),

          // 7. System Permissions Card
          _buildSettingsCard(
            icon: Icons.security_outlined,
            title: 'App Permissions',
            subtitle:
                'Camera, storage media, location, microphone, contacts & triggers',
            isDark: isDark,
            children: _buildPermissionTiles(),
          ),

          // Device Access & SAF Folders Card
          _buildSettingsCard(
            icon: Icons.folder_shared_outlined,
            title: 'Device Access & Storage (SAF)',
            subtitle:
                'Scoped Storage approved folders and background hardware access',
            isDark: isDark,
            children: _buildDeviceAccessAndSafTiles(),
          ),

          // Personas & Custom Skills Card
          _buildPersonasAndSkillsSettingsCard(isDark),

          // 8. Task History Card
          _buildSettingsCard(
            icon: Icons.history_outlined,
            title: 'Execution logs',
            subtitle: 'View history of tasks and token analytics',
            isDark: isDark,
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('View Task History'),
                subtitle: const Text(
                  'Access complete trace of execution steps',
                ),
                trailing: const Icon(Icons.arrow_forward_ios_rounded, size: 16),
                onTap: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (context) => const TaskHistoryScreen(),
                    ),
                  );
                },
              ),
            ],
          ),

          // 9. About & Updates Card
          _buildAboutSummaryCard(isDark),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _buildDeviceAccessAndSafTiles() {
    final hw = HardwareSettingsService();
    return [
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Allow Camera in Background Tasks'),
        subtitle: const Text(
          'Lets autonomous routines invoke take_photo (brief foreground wake fallback on Android 14+)',
          style: TextStyle(fontSize: 12),
        ),
        value: _allowBgCamera,
        onChanged: (val) async {
          setState(() => _allowBgCamera = val);
          await hw.setAllowBackgroundCamera(val);
        },
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Allow Microphone in Background Tasks'),
        subtitle: const Text(
          'Lets autonomous routines record audio clips via record_audio',
          style: TextStyle(fontSize: 12),
        ),
        value: _allowBgMic,
        onChanged: (val) async {
          setState(() => _allowBgMic = val);
          await hw.setAllowBackgroundMic(val);
        },
      ),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Allow Location in Background Tasks'),
        subtitle: const Text(
          'Lets autonomous routines read GPS coordinates via get_location',
          style: TextStyle(fontSize: 12),
        ),
        value: _allowBgLocation,
        onChanged: (val) async {
          setState(() => _allowBgLocation = val);
          await hw.setAllowBackgroundLocation(val);
        },
      ),
      const Divider(height: 20),
      Row(
        children: [
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Approved SAF Folders',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                ),
                SizedBox(height: 2),
                Text(
                  'Grant persistent read/write access to specific folders (e.g. Documents) without All-Files access.',
                  style: TextStyle(fontSize: 12),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          FilledButton.tonalIcon(
            onPressed: () async {
              final added = await DeviceToolsService().addSafFolder();
              if (added != null) {
                await _loadDeviceToolsState();
              }
            },
            icon: const Icon(Icons.create_new_folder_outlined, size: 18),
            label: const Text('Add Folder'),
          ),
        ],
      ),
      const SizedBox(height: 8),
      if (_safFolders.isEmpty)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 6),
          child: Text(
            'No SAF folders approved yet. App Workspace and MediaStore collections remain available.',
            style: TextStyle(fontSize: 12, color: Colors.grey),
          ),
        )
      else
        for (final folder in _safFolders)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.folder_outlined),
            title: Text(folder['name']?.toString() ?? 'Folder'),
            subtitle: Text(
              'saf://${folder['alias']} (${folder['canWrite'] == true ? 'Read/Write' : 'Read-only'})',
              style: const TextStyle(fontSize: 11.5),
            ),
            trailing: IconButton(
              icon: const Icon(Icons.delete_outline, color: Colors.redAccent),
              tooltip: 'Revoke folder access',
              onPressed: () async {
                final id = folder['id']?.toString() ?? '';
                await DeviceToolsService().removeSafFolder(id);
                await _loadDeviceToolsState();
              },
            ),
          ),
    ];
  }

  List<Widget> _buildPermissionTiles() {
    final permissionMap = {
      'Camera': Permission.camera,
      'Microphone': Permission.microphone,
      'Photos & Media': Permission.photos,
      'Videos': Permission.videos,
      'Audio Files': Permission.audio,
      'Location': Permission.location,
      'Contacts': Permission.contacts,
      'Phone': Permission.phone,
      'SMS': Permission.sms,
      'Notifications': Permission.notification,
    };

    final icons = {
      'Camera': Icons.camera_alt_outlined,
      'Microphone': Icons.mic,
      'Photos & Media': Icons.photo_library_outlined,
      'Videos': Icons.video_library_outlined,
      'Audio Files': Icons.library_music_outlined,
      'Location': Icons.location_on_outlined,
      'Contacts': Icons.contacts,
      'Phone': Icons.phone,
      'SMS': Icons.sms,
      'Notifications': Icons.notifications,
    };

    final list = permissionMap.entries.map<Widget>((entry) {
      final status = _permissions[entry.key];
      final isGranted = status?.isGranted ?? false;

      return ListTile(
        leading: Icon(icons[entry.key]),
        title: Text(entry.key),
        trailing: isGranted
            ? Icon(
                Icons.check_circle,
                color: Theme.of(context).colorScheme.primary,
              )
            : TextButton(
                onPressed: () => _requestPermission(entry.key, entry.value),
                child: const Text('Grant'),
              ),
        subtitle: Text(
          isGranted
              ? 'Granted'
              : (status?.isDenied ?? true
                    ? 'Not granted'
                    : 'Denied permanently'),
          style: TextStyle(
            color: isGranted
                ? Theme.of(context).colorScheme.primary
                : Colors.orange,
            fontSize: 12,
          ),
        ),
      );
    }).toList();

    if (FeatureFlags.floatingOverlayEnabled) {
      list.add(
        ListTile(
          leading: const Icon(Icons.layers),
          title: const Text('Display Over Other Apps (Floating Bubble)'),
          trailing: _isOverlayPermissionGranted
              ? Icon(
                  Icons.check_circle,
                  color: Theme.of(context).colorScheme.primary,
                )
              : TextButton(
                  onPressed: () async {
                    await FlutterOverlayWindow.requestPermission();
                    final granted =
                        await FlutterOverlayWindow.isPermissionGranted();
                    setState(() {
                      _isOverlayPermissionGranted = granted;
                    });
                  },
                  child: const Text('Grant'),
                ),
          subtitle: Text(
            _isOverlayPermissionGranted ? 'Granted' : 'Not granted',
            style: TextStyle(
              color: _isOverlayPermissionGranted
                  ? Theme.of(context).colorScheme.primary
                  : Colors.orange,
              fontSize: 12,
            ),
          ),
        ),
      );
    }

    list.addAll([
      const Divider(height: 16),
      ListTile(
        leading: const Icon(Icons.notifications_active_outlined),
        title: const Text('Notification Access (Optional)'),
        subtitle: Text(
          _isNotificationAccessGranted
              ? 'Granted: Notification triggers active'
              : 'Optional: needed only for New Notification routine triggers',
          style: TextStyle(
            color: _isNotificationAccessGranted
                ? Theme.of(context).colorScheme.primary
                : Colors.orange,
            fontSize: 12,
          ),
        ),
        trailing: _isNotificationAccessGranted
            ? Icon(
                Icons.check_circle,
                color: Theme.of(context).colorScheme.primary,
              )
            : TextButton(
                onPressed: () async {
                  await widget.screenAutomationService
                      .openNotificationAccessSettings();
                },
                child: const Text('Grant'),
              ),
      ),
      ListTile(
        leading: const Icon(Icons.mark_chat_unread_outlined),
        title: const Text('Receive SMS (Optional)'),
        subtitle: Text(
          _isReceiveSmsGranted
              ? 'Granted: New SMS triggers active'
              : 'Optional: needed only for New SMS routine triggers',
          style: TextStyle(
            color: _isReceiveSmsGranted
                ? Theme.of(context).colorScheme.primary
                : Colors.orange,
            fontSize: 12,
          ),
        ),
        trailing: _isReceiveSmsGranted
            ? Icon(
                Icons.check_circle,
                color: Theme.of(context).colorScheme.primary,
              )
            : TextButton(
                onPressed: () async {
                  await widget.screenAutomationService.requestNativePermissions(
                    const ['android.permission.RECEIVE_SMS'],
                  );
                  await _checkPermissions();
                },
                child: const Text('Grant'),
              ),
      ),
      ListTile(
        leading: const Icon(Icons.call_received_rounded),
        title: const Text('Call Log / Caller ID (Optional)'),
        subtitle: Text(
          _isCallLogGranted
              ? 'Granted: Incoming Call caller filter active'
              : 'Optional: needed to read caller number on Incoming Call triggers',
          style: TextStyle(
            color: _isCallLogGranted
                ? Theme.of(context).colorScheme.primary
                : Colors.orange,
            fontSize: 12,
          ),
        ),
        trailing: _isCallLogGranted
            ? Icon(
                Icons.check_circle,
                color: Theme.of(context).colorScheme.primary,
              )
            : TextButton(
                onPressed: () async {
                  await widget.screenAutomationService.requestNativePermissions(
                    const ['android.permission.READ_CALL_LOG'],
                  );
                  await _checkPermissions();
                },
                child: const Text('Grant'),
              ),
      ),
      ListTile(
        leading: const Icon(Icons.do_not_disturb_on_outlined),
        title: const Text('Do Not Disturb Policy Access (Optional)'),
        subtitle: Text(
          _isNotificationPolicyGranted
              ? 'Granted: set_dnd & Silent ringer controls active'
              : 'Optional: required to toggle Do Not Disturb or Silent mode',
          style: TextStyle(
            color: _isNotificationPolicyGranted
                ? Theme.of(context).colorScheme.primary
                : Colors.orange,
            fontSize: 12,
          ),
        ),
        trailing: _isNotificationPolicyGranted
            ? Icon(
                Icons.check_circle,
                color: Theme.of(context).colorScheme.primary,
              )
            : TextButton(
                onPressed: () async {
                  await DeviceToolsService().openNotificationPolicySettings();
                },
                child: const Text('Grant'),
              ),
      ),
    ]);

    return list;
  }

  Widget _buildShizukuCard() {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  widget.shizukuService.isAvailable
                      ? Icons.link
                      : Icons.link_off,
                  color: widget.shizukuService.isAvailable
                      ? Colors.green
                      : Colors.grey,
                ),
                const SizedBox(width: 8),
                Text(
                  widget.shizukuService.isAvailable
                      ? 'Shizuku is running'
                      : 'Shizuku not detected',
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: widget.shizukuService.isAvailable
                        ? Colors.green
                        : Colors.grey,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (!widget.shizukuService.isAvailable) ...[
              const Text(
                '1. Install Shizuku from Play Store\n'
                '2. Open Shizuku and start it via Wireless Debugging\n'
                '3. Come back here and tap "Check Again"',
                style: TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 12),
              OutlinedButton(
                onPressed: () async {
                  await widget.shizukuService.checkAvailability();
                  if (mounted) setState(() {});
                },
                child: const Text('Check Again'),
              ),
            ] else if (!widget.shizukuService.hasPermission) ...[
              OutlinedButton(
                onPressed: () async {
                  await widget.shizukuService.requestPermission();
                  if (mounted) setState(() {});
                },
                child: const Text('Grant Shizuku Permission'),
              ),
            ] else ...[
              Row(
                children: [
                  const Icon(Icons.check_circle, color: Colors.green, size: 16),
                  const SizedBox(width: 4),
                  Text(
                    'Permission granted — ADB commands available',
                    style: TextStyle(color: Colors.green[700], fontSize: 13),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildAccessibilityCard() {
    final isRunning = _isAccessibilityEnabled;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  isRunning ? Icons.visibility : Icons.visibility_off,
                  color: isRunning ? Colors.green : Colors.grey,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    isRunning
                        ? 'Screen Control is active'
                        : 'Screen Control is disabled',
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: isRunning ? Colors.green : Colors.grey,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (!isRunning) ...[
              const Text(
                'Tap below to open Accessibility Settings, then find "PrivateAgent Screen Control" and enable it.',
                style: TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: () async {
                  await widget.screenAutomationService
                      .openAccessibilitySettings();
                },
                icon: const Icon(Icons.settings),
                label: const Text('Open Accessibility Settings'),
              ),
            ] else ...[
              Text(
                'Can read screen, tap, scroll, and type in other apps',
                style: TextStyle(color: Colors.green[700], fontSize: 13),
              ),
            ],
          ],
        ),
      ),
    );
  }

  IconData _getPersonaIcon(String iconKey) {
    switch (iconKey) {
      case 'chat':
        return Icons.chat_bubble_outline_rounded;
      case 'settings_suggest':
        return Icons.settings_suggest_rounded;
      case 'play_circle_filled':
        return Icons.play_circle_fill_rounded;
      case 'account_balance':
        return Icons.account_balance_rounded;
      case 'shopping_cart':
        return Icons.shopping_cart_rounded;
      case 'work':
        return Icons.work_rounded;
      case 'star':
        return Icons.star_rounded;
      default:
        return Icons.smart_toy_rounded;
    }
  }

  Widget _buildPersonasAndSkillsSettingsCard(bool isDark) {
    final activePersona = _currentActivePersona;
    final theme = Theme.of(context);
    final cardBg = isDark
        ? theme.colorScheme.surfaceContainerHighest.withAlpha(80)
        : theme.colorScheme.surfaceContainerLowest;

    return _buildSettingsCard(
      icon: Icons.psychology_outlined,
      title: 'Personas & Custom Skills',
      subtitle:
          'Configure active agent persona, scoped skills, and visual recipes',
      isDark: isDark,
      children: [
        // 1. Active Persona Selector Dropdown
        if (_allPersonas.isNotEmpty) ...[
          DropdownButtonFormField<String>(
            isExpanded: true,
            value: _allPersonas.any((p) => p.id == activePersona?.id)
                ? activePersona?.id
                : _allPersonas.first.id,
            decoration: const InputDecoration(
              labelText: 'Active Persona',
              border: OutlineInputBorder(),
              contentPadding:
                  EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              prefixIcon: Icon(Icons.badge_outlined),
            ),
            items: _allPersonas.map((persona) {
              return DropdownMenuItem<String>(
                value: persona.id,
                child: Row(
                  children: [
                    Icon(_getPersonaIcon(persona.avatarIcon), size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        persona.name,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (persona.isDefault) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.primary.withAlpha(30),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          'DEFAULT',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                            color: theme.colorScheme.primary,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              );
            }).toList(),
            onChanged: (newId) async {
              if (newId != null) {
                await _personaService.setActivePersona(newId);
                _initPersonasAndSkills();
              }
            },
          ),
          const SizedBox(height: 12),
        ],

        // 2. Active Persona Details Preview Card
        if (activePersona != null) ...[
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: cardBg,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: theme.colorScheme.outlineVariant.withAlpha(120),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    CircleAvatar(
                      radius: 20,
                      backgroundColor: theme.colorScheme.primaryContainer,
                      child: Icon(
                        _getPersonaIcon(activePersona.avatarIcon),
                        color: theme.colorScheme.primary,
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  activePersona.name,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 15,
                                  ),
                                ),
                              ),
                              IconButton(
                                icon: const Icon(Icons.edit_outlined, size: 18),
                                tooltip: 'Edit Persona',
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(),
                                onPressed: () async {
                                  await Navigator.push(
                                    context,
                                    MaterialPageRoute(
                                      builder: (_) => PersonaEditorScreen(
                                        personaToEdit: activePersona,
                                        aiService: widget.aiService,
                                      ),
                                    ),
                                  );
                                  _initPersonasAndSkills();
                                },
                              ),
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            activePersona.description,
                            style: TextStyle(
                              fontSize: 12,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    Chip(
                      visualDensity: VisualDensity.compact,
                      avatar: const Icon(Icons.thermostat, size: 14),
                      label: Text(
                          activePersona.temperatureOverride != null
                              ? 'Temp: ${activePersona.temperatureOverride!.toStringAsFixed(1)}'
                              : 'Temp: Default'),
                      labelStyle: const TextStyle(fontSize: 11),
                      padding: EdgeInsets.zero,
                    ),
                    Chip(
                      visualDensity: VisualDensity.compact,
                      avatar: Icon(
                        activePersona.assignedSkillIds.isEmpty
                            ? Icons.all_inclusive
                            : Icons.tune,
                        size: 14,
                      ),
                      label: Text(
                        activePersona.assignedSkillIds.isEmpty
                            ? 'All skills permitted'
                            : '${activePersona.assignedSkillIds.length} skills scoped',
                      ),
                      labelStyle: const TextStyle(fontSize: 11),
                      padding: EdgeInsets.zero,
                    ),
                    Chip(
                      visualDensity: VisualDensity.compact,
                      avatar: const Icon(Icons.psychology_alt, size: 14),
                      label: Text(
                        activePersona.systemPromptModifier.isNotEmpty
                            ? 'Prompt: ${activePersona.systemPromptModifier.length} chars'
                            : 'Default Prompt',
                      ),
                      labelStyle: const TextStyle(fontSize: 11),
                      padding: EdgeInsets.zero,
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
        ],

        // 3. Stats Summary
        Row(
          children: [
            Expanded(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color:
                      theme.colorScheme.surfaceContainerHighest.withAlpha(50),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    Icon(Icons.face_retouching_natural,
                        size: 18, color: theme.colorScheme.primary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${_allPersonas.length} Personas',
                            style: const TextStyle(
                                fontWeight: FontWeight.bold, fontSize: 13),
                          ),
                          Text(
                            'Active: ${activePersona?.name ?? "None"}',
                            style: TextStyle(
                                fontSize: 11,
                                color: theme.colorScheme.onSurfaceVariant),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color:
                      theme.colorScheme.surfaceContainerHighest.withAlpha(50),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  children: [
                    Icon(Icons.bolt, size: 18, color: Colors.amber[700]),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${_allSkills.where((s) => s.isEnabled).length} / ${_allSkills.length} Skills',
                            style: const TextStyle(
                                fontWeight: FontWeight.bold, fontSize: 13),
                          ),
                          Text(
                            'Active Recipes',
                            style: TextStyle(
                                fontSize: 11,
                                color: theme.colorScheme.onSurfaceVariant),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),

        // 4. Quick Action Hub Buttons
        Row(
          children: [
            Expanded(
              child: FilledButton.tonalIcon(
                onPressed: () async {
                  await Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => SkillsPersonasScreen(
                        initialTabIndex: 0,
                        aiService: widget.aiService,
                      ),
                    ),
                  );
                  _initPersonasAndSkills();
                },
                icon: const Icon(Icons.people_outline, size: 18),
                label: const Text('Personas'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: FilledButton.tonalIcon(
                onPressed: () async {
                  await Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => SkillsPersonasScreen(
                        initialTabIndex: 1,
                        aiService: widget.aiService,
                      ),
                    ),
                  );
                  _initPersonasAndSkills();
                },
                icon: const Icon(Icons.list_alt_rounded, size: 18),
                label: const Text('Skills Library'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: FilledButton.icon(
                onPressed: () async {
                  final result = await Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) =>
                          SkillEditorScreen(aiService: widget.aiService),
                    ),
                  );
                  if (result == true) {
                    _initPersonasAndSkills();
                  }
                },
                icon: const Icon(Icons.add_task_rounded, size: 18),
                label: const Text('Compose Skill'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () async {
                  final result = await Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) =>
                          PersonaEditorScreen(aiService: widget.aiService),
                    ),
                  );
                  if (result == true) {
                    _initPersonasAndSkills();
                  }
                },
                icon: const Icon(Icons.person_add_outlined, size: 18),
                label: const Text('New Persona'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),

        // 5. Unified Bundle Transfer & Reset Actions
        ListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          leading: const Icon(Icons.import_export_rounded, size: 20),
          title: const Text('Import / Export Bundle'),
          subtitle: const Text('Backup, share, or selectively import skills, personas & routines'),
          trailing: PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert_rounded),
            tooltip: 'Bundle & Reset Actions',
            onSelected: (value) async {
              switch (value) {
                case 'export_bundle':
                  await Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const TransferHubScreen(initialTabIndex: 0),
                    ),
                  );
                  _initPersonasAndSkills();
                  break;
                case 'import_bundle':
                  await Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const TransferHubScreen(initialTabIndex: 1),
                    ),
                  );
                  _initPersonasAndSkills();
                  break;
                case 'reset_defaults':
                  _confirmResetDefaults();
                  break;
              }
            },
            itemBuilder: (ctx) => [
              const PopupMenuItem(
                value: 'export_bundle',
                child: Row(
                  children: [
                    Icon(Icons.upload_file_rounded, size: 18),
                    SizedBox(width: 8),
                    Text('Export Bundle...'),
                  ],
                ),
              ),
              const PopupMenuItem(
                value: 'import_bundle',
                child: Row(
                  children: [
                    Icon(Icons.download_for_offline_rounded, size: 18),
                    SizedBox(width: 8),
                    Text('Import Bundle...'),
                  ],
                ),
              ),
              const PopupMenuDivider(),
              const PopupMenuItem(
                value: 'reset_defaults',
                child: Row(
                  children: [
                    Icon(Icons.restore_rounded,
                        color: Colors.orange, size: 18),
                    SizedBox(width: 8),
                    Text('Reset to Defaults',
                        style: TextStyle(color: Colors.orange)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _confirmResetDefaults() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Reset All Templates?'),
        content: const Text(
          'This will restore all default skills and agent personas to their initial configurations.',
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.orange),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Reset to Defaults'),
          ),
        ],
      ),
    );

    if (confirm == true) {
      await _customSkillService.resetToDefaults();
      await _personaService.resetToDefaults();
      await _initPersonasAndSkills();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content:
                  Text('Skills & Personas reset to initial templates!')),
        );
      }
    }
  }

  Widget _buildAboutSummaryCard(bool isDark) {
    final palette = HubPalette.of(context);
    final isBeta = FlavorConfig.isBeta;

    return _buildSettingsCard(
      icon: Icons.info_outline_rounded,
      title: 'About ${FlavorConfig.appName}',
      subtitle: isBeta
          ? 'Beta Channel • ${_appVersionInfo.formattedVersion}'
          : 'Version ${_appVersionInfo.formattedVersion} • Docs, releases & credits',
      isDark: isDark,
      children: [
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: palette.surfaceInset,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: palette.borderSubtle),
          ),
          child: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Image.asset(
                  'assets/app-logo.png',
                  width: 44,
                  height: 44,
                  fit: BoxFit.cover,
                  errorBuilder: (context, error, stackTrace) => Container(
                    width: 44,
                    height: 44,
                    color: palette.accentBg,
                    child: Icon(
                      Icons.smart_toy_rounded,
                      color: palette.accentFg,
                      size: 24,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          FlavorConfig.appName,
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                            color: palette.textPrimary,
                          ),
                        ),
                        MicroMetaPill(
                          label: isBeta ? 'BETA' : 'STABLE',
                          fg: isBeta ? palette.warningFg : palette.successFg,
                          bg: isBeta ? palette.warningBg : palette.successBg,
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${_appVersionInfo.formattedVersion} • Maintained by @nozelrosario',
                      style: TextStyle(
                        fontSize: 12,
                        color: palette.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.auto_stories_outlined),
          title: const Text('About, Docs & Credits'),
          subtitle: const Text(
            'Documentation guides, release channels & contributor credits',
          ),
          trailing: const Icon(Icons.arrow_forward_ios_rounded, size: 16),
          onTap: () {
            Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => AboutScreen(
                  screenAutomationService: widget.screenAutomationService,
                  initialVersionInfo: _appVersionInfo,
                ),
              ),
            );
          },
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.system_update_rounded),
          title: const Text('Releases & Updates'),
          subtitle: const Text('Download latest Stable & Beta APKs on GitHub'),
          trailing: const Icon(Icons.open_in_new_rounded, size: 16),
          onTap: () {
            AboutProjectLinks.launchExternal(
              context,
              AboutProjectLinks.releasesUrl,
            );
          },
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.code_rounded),
          title: const Text('Source Repository'),
          subtitle: const Text('nozelrosario/private-ai-agent on GitHub'),
          trailing: const Icon(Icons.open_in_new_rounded, size: 16),
          onTap: () {
            AboutProjectLinks.launchExternal(
              context,
              AboutProjectLinks.repositoryUrl,
            );
          },
        ),
      ],
    );
  }
}
