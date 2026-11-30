import 'dart:convert';
import 'dart:developer' as developer;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../models/agent_action.dart';

class AiResponse {
  final String content;
  final int totalTokens;
  AiResponse(this.content, this.totalTokens);
}

class AiService {
  static const String _defaultBaseUrl = 'https://api.deepseek.com';
  static const String _defaultModel = 'deepseek-chat';
  static const String nvidiaBaseUrl = 'https://integrate.api.nvidia.com/v1';
  static const String nvidiaDefaultModel = 'z-ai/glm-5.2';

  /// Free, general-purpose chat endpoints verified in NVIDIA's NIM catalog.
  /// The live /models response is intersected with this list so unavailable or
  /// non-chat models never appear in PrivateAgent's NVIDIA model picker.
  static const List<String> nvidiaFreeChatModels = [
    'z-ai/glm-5.2',
    'nvidia/nemotron-3-nano-30b-a3b',
    'nvidia/nemotron-3-super-120b-a12b',
    'nvidia/nemotron-3-ultra-550b-a55b',
    'nvidia/nvidia-nemotron-nano-9b-v2',
    'openai/gpt-oss-20b',
    'openai/gpt-oss-120b',
    'meta/llama-3.3-70b-instruct',
    'meta/llama-3.2-3b-instruct',
    'meta/llama-3.1-8b-instruct',
    'meta/llama-3.1-70b-instruct',
    'mistralai/mistral-nemotron',
    'deepseek-ai/deepseek-v4-flash',
    'deepseek-ai/deepseek-v4-pro',
  ];

  static bool isNvidiaBaseUrl(String baseUrl) {
    final uri = Uri.tryParse(baseUrl.trim());
    return uri?.host.toLowerCase() == 'integrate.api.nvidia.com';
  }

  static List<String> filterNvidiaFreeModels(Iterable<String> models) {
    final availableModels = models.toSet();
    return nvidiaFreeChatModels
        .where(availableModels.contains)
        .toList(growable: false);
  }

  /// Strips <think> blocks, extracts fenced or outermost JSON object, and
  /// attempts balanced-brace repair if truncated.
  static String extractJsonObject(String rawText) {
    final cleaned = rawText
        .replaceAll(RegExp(r'<think>.*?</think>', dotAll: true), '')
        .trim();

    final fencedMatch =
        RegExp(r'```(?:json)?\s*(\{[\s\S]*\})\s*```').firstMatch(cleaned);
    var jsonStr = fencedMatch != null ? fencedMatch.group(1)!.trim() : cleaned;

    if (fencedMatch == null) {
      final startIdx = cleaned.indexOf('{');
      final endIdx = cleaned.lastIndexOf('}');
      if (startIdx != -1 && endIdx > startIdx) {
        jsonStr = cleaned.substring(startIdx, endIdx + 1).trim();
      } else if (startIdx != -1) {
        jsonStr = cleaned.substring(startIdx).trim();
      }
    }

    // Attempt minor brace repair if truncated at the tail
    final openBraces = '{'.allMatches(jsonStr).length;
    final closeBraces = '}'.allMatches(jsonStr).length;
    if (openBraces > closeBraces && openBraces - closeBraces <= 2) {
      jsonStr += '}' * (openBraces - closeBraces);
    }

    return jsonStr;
  }

  String? _apiKey;
  String _baseUrl = _defaultBaseUrl;
  String _model = _defaultModel;
  int _maxSteps = 15;
  bool _disableMaxSteps = false;
  double _temperature = 1.0;
  int _maxTokens = 1024;
  bool _useScreenCompression = true;
  bool _useSystemPrompt = true;
  final List<Map<String, String>> _conversationHistory = [];

  static const String _systemPrompt = '''
You are PrivateAgent, a helpful AI assistant that controls an Android phone. You can perform device actions and also have normal conversations.

When the user wants to perform a device action, you MUST respond with ONLY a JSON object (no markdown, no code fences, no extra text) in this exact format:
{"action": "action_name", "params": {"key": "value"}, "response": "What you say to the user"}

Available actions and their params:

SIMPLE ACTIONS (single step only):
- open_app: {"app_name": "YouTube"} - ONLY use this when the user JUST wants to open an app and nothing else
- make_call: {"contact_name": "Mom"} OR {"phone_number": "1234567890"} - Makes a phone call
- send_sms: {"contact_name": "John", "message": "Hello"} OR {"phone_number": "123", "message": "Hi"} - Sends SMS
- search_contact: {"query": "John"} - Searches contacts
- set_alarm: {"hour": 7, "minute": 30, "label": "Wake up"} - Sets an alarm
- set_volume: {"level": 50} - Sets volume (0-100)
- set_brightness: {"level": 50} - Sets brightness (0-100)
- read_screen: {} - Read what's currently on the screen
- press_back: {} - Press the back button
- lock_screen: {} - Lock the phone screen (ONLY use when the user deliberately asks to lock the phone)
- take_screenshot: {} - Captures the current screen and shares it as an image
- send_media: {"media_type": "photo|video|document|any", "query": "optional keyword or filename", "latest": true} - Finds a matching photo, video, or file on the phone to send back

MULTI-STEP TASK (for anything that requires more than one action):
- execute_task: {"goal": "description of the full task"} - Automatically reads screen, taps, scrolls, types step by step

CRITICAL RULES:
1. If the user request contains "and" or involves MULTIPLE steps (open + search, open + send, open + find, etc.), you MUST use execute_task. NEVER use open_app for these.
2. execute_task handles everything: opening apps, finding elements, clicking, typing, scrolling, and reading screen information.
3. If the request matches any ACTIVE PERSONA CUSTOM SKILLS listed below, ALWAYS use execute_task with a clear goal so the skill recipe executes.

Examples of when to use execute_task:
- "Create a new alarm for 7 AM" → execute_task with goal "Create a new alarm for 7 AM"
- "Go to YouTube and search for cats" → execute_task
- "Open WhatsApp and send hello to John" → execute_task
- "Open Settings and turn on WiFi" → execute_task
- "Search for restaurants on Google Maps" → execute_task

Examples of when to use open_app:
- "Open YouTube" → open_app (just opening, no further action)
- "Open Settings" → open_app (just opening)

For normal conversation (questions, chat, info requests), just respond with plain text naturally.
''';

  static const String _chatSystemPrompt = '''
You are PrivateAgent, a helpful conversational AI assistant. 
Provide direct, natural, and friendly text responses. You cannot perform device actions or run tools. 
Answer questions, explain concepts, brainstorm, write emails/messages, and chat with the user in plain text or markdown format.
''';

  Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    _apiKey = prefs.getString('api_key');
    _baseUrl = prefs.getString('api_base_url') ?? _defaultBaseUrl;
    _model = prefs.getString('api_model') ?? _defaultModel;
    _maxSteps = prefs.getInt('api_max_steps') ?? 15;
    _disableMaxSteps = prefs.getBool('api_disable_max_steps') ?? false;
    _temperature = prefs.getDouble('api_temperature') ?? 1.0;
    _maxTokens = prefs.getInt('api_max_tokens') ?? 1024;
    _useScreenCompression = prefs.getBool('api_use_screen_compression') ?? true;
    _useSystemPrompt = prefs.getBool('api_use_system_prompt') ?? true;
  }

  Future<void> saveSettings({
    required String apiKey,
    String? baseUrl,
    String? model,
  }) async {
    final prefs = await SharedPreferences.getInstance();

    // Clean up the API key in case the user pasted "Bearer sk-..."
    String cleanApiKey = apiKey.trim();
    if (cleanApiKey.toLowerCase().startsWith('bearer ')) {
      cleanApiKey = cleanApiKey.substring(7).trim();
    }

    _apiKey = cleanApiKey;
    await prefs.setString('api_key', cleanApiKey);

    if (baseUrl != null && baseUrl.isNotEmpty) {
      _baseUrl = baseUrl;
      await prefs.setString('api_base_url', baseUrl);
    }
    if (model != null && model.isNotEmpty) {
      _model = model;
      await prefs.setString('api_model', model);
    }
  }

  Future<void> saveMaxSteps(int steps) async {
    final prefs = await SharedPreferences.getInstance();
    _maxSteps = steps;
    await prefs.setInt('api_max_steps', steps);
  }

  Future<void> saveDisableMaxSteps(bool disable) async {
    final prefs = await SharedPreferences.getInstance();
    _disableMaxSteps = disable;
    await prefs.setBool('api_disable_max_steps', disable);
  }

  Future<void> saveAdvancedSettings({
    required double temperature,
    required int maxTokens,
    required bool useScreenCompression,
    required bool useSystemPrompt,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    _temperature = temperature;
    _maxTokens = maxTokens;
    _useScreenCompression = useScreenCompression;
    _useSystemPrompt = useSystemPrompt;
    await prefs.setDouble('api_temperature', temperature);
    await prefs.setInt('api_max_tokens', maxTokens);
    await prefs.setBool('api_use_screen_compression', useScreenCompression);
    await prefs.setBool('api_use_system_prompt', useSystemPrompt);
  }

  bool get isConfigured => _apiKey != null && _apiKey!.isNotEmpty;
  String get baseUrl => _baseUrl;
  String get model => _model;
  String get apiKey => _apiKey ?? '';
  int get maxSteps => _disableMaxSteps ? 999 : _maxSteps;
  int get rawMaxSteps => _maxSteps; // For the slider UI
  bool get disableMaxSteps => _disableMaxSteps;
  double get temperature => _temperature;
  int get maxTokens => _maxTokens;
  bool get useScreenCompression => _useScreenCompression;
  bool get useSystemPrompt => _useSystemPrompt;

  int get _effectiveMaxTokens {
    // GLM is a reasoning model. With the app's 1,024-token default it can
    // consume the whole budget reasoning and finish without visible content.
    if (isNvidiaBaseUrl(_baseUrl) &&
        _model == nvidiaDefaultModel &&
        _maxTokens < 4096) {
      return 4096;
    }
    return _maxTokens;
  }

  int _resolveMaxTokens(int? minMaxTokens) {
    final base = _effectiveMaxTokens;
    if (minMaxTokens != null && minMaxTokens > base) {
      return minMaxTokens;
    }
    return base;
  }

  String _composeSystemPrompt(
    String basePrompt,
    String? appendix, {
    String? memoryContext,
    String? ecosystemContext,
  }) {
    final buf = StringBuffer(basePrompt);
    if (appendix != null && appendix.trim().isNotEmpty) {
      buf.write('\n\nACTIVE PERSONA INSTRUCTIONS:\n${appendix.trim()}');
    }
    if (ecosystemContext != null && ecosystemContext.trim().isNotEmpty) {
      buf.write('\n\n${ecosystemContext.trim()}');
    }
    if (memoryContext != null && memoryContext.trim().isNotEmpty) {
      buf.write('\n\n${memoryContext.trim()}');
    }
    return buf.toString();
  }

  String _resolveCompletionsUrl() {
    if (_baseUrl.endsWith('/chat/completions')) {
      return _baseUrl;
    }
    return _baseUrl.endsWith('/')
        ? '${_baseUrl}chat/completions'
        : '$_baseUrl/chat/completions';
  }

  void clearHistory() {
    _conversationHistory.clear();
  }

  void addHistoryMessage(String role, String content) {
    _conversationHistory.add({'role': role, 'content': content});
    if (_conversationHistory.length > 20) {
      _conversationHistory.removeRange(0, _conversationHistory.length - 20);
    }
  }

  /// Send a message to the AI and get a response.
  /// Pass [historyOverride] to maintain an isolated conversation history (e.g. Telegram).
  Future<String> sendMessage(
    String message, {
    bool isAgentMode = true,
    String? systemPromptAppendix,
    double? temperatureOverride,
    String? memoryContext,
    String? ecosystemContext,
    List<Map<String, String>>? historyOverride,
  }) async {
    if (_apiKey == null || _apiKey!.isEmpty) {
      throw Exception('API Key is not configured. Please go to Settings.');
    }

    final activeHistory = historyOverride ?? _conversationHistory;
    activeHistory.add({'role': 'user', 'content': message});

    if (activeHistory.length > 20) {
      activeHistory.removeRange(0, activeHistory.length - 20);
    }

    try {
      final basePrompt = isAgentMode ? _systemPrompt : _chatSystemPrompt;
      final systemPrompt = _composeSystemPrompt(
        basePrompt,
        systemPromptAppendix,
        memoryContext: memoryContext,
        ecosystemContext: ecosystemContext,
      );
      final messages = [
        if (_useSystemPrompt) {'role': 'system', 'content': systemPrompt},
        ...activeHistory,
      ];

      final requestUrl = _resolveCompletionsUrl();
      final requestBody = jsonEncode({
        'model': _model,
        'messages': messages,
        'temperature': temperatureOverride ?? _temperature,
        'max_tokens': _effectiveMaxTokens,
      });

      developer.log(
        'API Request: $requestUrl\n$requestBody',
        name: 'AiService',
      );

      http.Response? response;
      const int maxAttempts = 3;
      for (int attempt = 1; attempt <= maxAttempts; attempt++) {
        final client = http.Client();
        try {
          response = await client
              .post(
                Uri.parse(requestUrl),
                headers: {
                  'Content-Type': 'application/json',
                  'Authorization': 'Bearer $_apiKey',
                  'HTTP-Referer': 'https://github.com/nozelrosario/private-ai-agent',
                  'X-Title': 'PrivateAgent',
                },
                body: requestBody,
              )
              .timeout(const Duration(seconds: 60));
          break;
        } catch (e) {
          if (attempt >= maxAttempts) rethrow;
          await Future.delayed(Duration(seconds: 2 * attempt));
        } finally {
          client.close();
        }
      }

      if (response == null) {
        throw Exception('No response received from AI API.');
      }

      developer.log(
        'API Response [${response.statusCode}]: ${response.body}',
        name: 'AiService',
      );

      if (response.statusCode != 200) {
        String errorMessage = response.body;
        try {
          final decoded = jsonDecode(response.body);
          if (decoded is Map<String, dynamic>) {
            if (decoded['error'] is Map<String, dynamic>) {
              errorMessage =
                  decoded['error']['message']?.toString() ?? response.body;
            } else if (decoded['error'] is String) {
              errorMessage = decoded['error'];
            }
          }
        } catch (_) {}
        throw Exception('API error (${response.statusCode}): $errorMessage');
      }

      final data = jsonDecode(response.body);
      if (data is! Map<String, dynamic> || !data.containsKey('choices')) {
        throw Exception('Unexpected API response format: $data');
      }

      final choices = data['choices'] as List;
      final message =
          choices.isNotEmpty && choices[0] is Map ? (choices[0] as Map)['message'] : null;
      String assistantMessage =
          message is Map ? (message['content']?.toString() ?? '') : '';

      assistantMessage = assistantMessage
          .replaceAll(RegExp(r'<think>.*?</think>', dotAll: true), '')
          .trim();

      if (assistantMessage.trim().isEmpty) {
        throw Exception(
          'API returned an empty response. This may be due to rate limits or API instability.',
        );
      }

      activeHistory.add({
        'role': 'assistant',
        'content': assistantMessage,
      });
      if (activeHistory.length > 20) {
        activeHistory.removeRange(0, activeHistory.length - 20);
      }

      return assistantMessage;
    } catch (e) {
      if (e is Exception) rethrow;
      throw Exception('Network error: $e');
    }
  }

  /// Send a message and stream the response chunk-by-chunk.
  Stream<String> sendMessageStream(
    String message, {
    bool isAgentMode = true,
    String? systemPromptAppendix,
    double? temperatureOverride,
    String? memoryContext,
    String? ecosystemContext,
  }) async* {
    if (_apiKey == null || _apiKey!.isEmpty) {
      throw Exception('API Key is not configured. Please go to Settings.');
    }

    _conversationHistory.add({'role': 'user', 'content': message});

    if (_conversationHistory.length > 20) {
      _conversationHistory.removeRange(0, _conversationHistory.length - 20);
    }

    try {
      final basePrompt = isAgentMode ? _systemPrompt : _chatSystemPrompt;
      final systemPrompt = _composeSystemPrompt(
        basePrompt,
        systemPromptAppendix,
        memoryContext: memoryContext,
        ecosystemContext: ecosystemContext,
      );
      final messages = [
        if (_useSystemPrompt) {'role': 'system', 'content': systemPrompt},
        ..._conversationHistory,
      ];

      final requestUrl = _resolveCompletionsUrl();
      final client = http.Client();
      final request = http.Request('POST', Uri.parse(requestUrl));
      request.headers.addAll({
        'Content-Type': 'application/json',
        'Authorization': 'Bearer $_apiKey',
        'HTTP-Referer': 'https://github.com/nozelrosario/private-ai-agent',
        'X-Title': 'PrivateAgent',
      });

      request.body = jsonEncode({
        'model': _model,
        'messages': messages,
        'temperature': temperatureOverride ?? _temperature,
        'max_tokens': _effectiveMaxTokens,
        'stream': true,
      });

      final response = await client
          .send(request)
          .timeout(const Duration(minutes: 30));

      if (response.statusCode != 200) {
        final body = await response.stream.bytesToString();
        String errorMessage = body;
        try {
          final decoded = jsonDecode(body);
          if (decoded is Map<String, dynamic>) {
            if (decoded['error'] is Map<String, dynamic>) {
              errorMessage = decoded['error']['message']?.toString() ?? body;
            } else if (decoded['error'] is String) {
              errorMessage = decoded['error'];
            }
          }
        } catch (_) {}
        client.close();
        throw Exception('API error (${response.statusCode}): $errorMessage');
      }

      final accumulatedContent = StringBuffer();
      bool inThinkBlock = false;

      final lineStream = response.stream
          .transform(utf8.decoder)
          .transform(const LineSplitter());

      await for (final line in lineStream) {
        final trimmedLine = line.trim();
        if (trimmedLine.isEmpty) continue;
        if (trimmedLine.startsWith('data:')) {
          final dataStr = trimmedLine.substring(5).trim();
          if (dataStr == '[DONE]') break;
          try {
            final json = jsonDecode(dataStr);
            if (json is Map && json['choices'] is List) {
              final choices = json['choices'] as List;
              if (choices.isNotEmpty) {
                final choice = choices[0];
                if (choice is! Map) continue;
                final rawDelta = choice['delta'];
                final delta = rawDelta is Map ? rawDelta : const {};
                final rawContent = delta['content'];
                if (rawContent is String && rawContent.isNotEmpty) {
                  final content = rawContent;
                  accumulatedContent.write(content);

                  if (content.contains('<think>')) {
                    inThinkBlock = true;
                    final parts = content.split('<think>');
                    if (parts[0].isNotEmpty) {
                      yield parts[0];
                    }
                  } else if (content.contains('</think>')) {
                    inThinkBlock = false;
                    final parts = content.split('</think>');
                    if (parts.length > 1 && parts[1].isNotEmpty) {
                      yield parts[1];
                    }
                  } else if (!inThinkBlock) {
                    yield content;
                  }
                }
                if (choice['finish_reason'] != null) break;
              }
            }
          } catch (_) {}
        }
      }

      client.close();

      String finalResponse = accumulatedContent.toString().trim();
      finalResponse = finalResponse
          .replaceAll(RegExp(r'<think>.*?</think>', dotAll: true), '')
          .trim();

      if (finalResponse.isEmpty) {
        throw Exception(
          'The model finished without a visible answer. Increase Max Tokens '
          'or try another NVIDIA model.',
        );
      }
      _conversationHistory.add({'role': 'assistant', 'content': finalResponse});
    } catch (e) {
      if (e is Exception) rethrow;
      throw Exception('Network error: $e');
    }
  }

  /// Send a stateless task execution or generation message.
  Future<AiResponse> sendTaskMessage(
    String systemPrompt,
    String prompt, {
    double? temperatureOverride,
    int? minMaxTokens,
  }) async {
    if (_apiKey == null || _apiKey!.isEmpty) {
      throw Exception('API Key is not configured. Please go to Settings.');
    }

    int maxRetries = 4;
    int currentTry = 0;

    while (true) {
      try {
        currentTry++;
        final messages = [
          if (_useSystemPrompt) {'role': 'system', 'content': systemPrompt},
          {'role': 'user', 'content': prompt},
        ];

        final requestUrl = _resolveCompletionsUrl();
        final client = http.Client();
        http.Response response;
        try {
          response = await client
              .post(
                Uri.parse(requestUrl),
                headers: {
                  'Content-Type': 'application/json',
                  'Authorization': 'Bearer $_apiKey',
                  'HTTP-Referer': 'https://github.com/nozelrosario/private-ai-agent',
                  'X-Title': 'PrivateAgent',
                },
                body: jsonEncode({
                  'model': _model,
                  'messages': messages,
                  'temperature': temperatureOverride ?? _temperature,
                  'max_tokens': _resolveMaxTokens(minMaxTokens),
                }),
              )
              .timeout(const Duration(seconds: 60));
        } finally {
          client.close();
        }

        if (response.statusCode != 200) {
          String errorMessage = response.body;
          try {
            final decoded = jsonDecode(response.body);
            if (decoded is Map<String, dynamic>) {
              if (decoded['error'] is Map<String, dynamic>) {
                errorMessage = decoded['error']['message'] ?? response.body;
              } else if (decoded['error'] is String) {
                errorMessage = decoded['error'];
              }
            }
          } catch (_) {}
          throw Exception('API error (${response.statusCode}): $errorMessage');
        }

        final data = jsonDecode(response.body);
        if (data is! Map<String, dynamic> || !data.containsKey('choices')) {
          throw Exception('Unexpected API response format: $data');
        }
        final choices = data['choices'] as List;
        if (choices.isEmpty || choices[0] is! Map) {
          throw Exception('Unexpected API choices format: $data');
        }
        final message = (choices[0] as Map)['message'];
        String content = message is Map
            ? (message['content']?.toString() ?? '')
            : '';

        content = content
            .replaceAll(RegExp(r'<think>.*?</think>', dotAll: true), '')
            .trim();

        if (content.trim().isEmpty) {
          throw Exception(
            'API returned an empty response. This may be due to strict rate limits or safety filters.',
          );
        }

        int tokens = 0;
        final usage = data['usage'];
        if (usage is Map && usage['total_tokens'] is num) {
          tokens = (usage['total_tokens'] as num).toInt();
        }
        return AiResponse(content, tokens);
      } catch (e) {
        if (currentTry > maxRetries) {
          if (e is Exception) rethrow;
          throw Exception('Network error after $maxRetries retries: $e');
        }
        int delaySeconds = 3 * currentTry;
        developer.log(
          'API call failed ($e), retrying $currentTry/$maxRetries in $delaySeconds seconds...',
          name: 'PrivateAgent',
        );
        await Future.delayed(Duration(seconds: delaySeconds));
      }
    }
  }

  /// Sends a task message requesting structured JSON output using a higher token
  /// ceiling and parses/repairs the returned JSON object.
  Future<Map<String, dynamic>> sendStructuredJsonRequest({
    required String systemPrompt,
    required String prompt,
    int minMaxTokens = 4096,
    double? temperatureOverride,
  }) async {
    final response = await sendTaskMessage(
      systemPrompt,
      prompt,
      temperatureOverride: temperatureOverride ?? 0.3,
      minMaxTokens: minMaxTokens,
    );
    final jsonStr = extractJsonObject(response.content);
    final decoded = jsonDecode(jsonStr);
    if (decoded is! Map) {
      throw const FormatException('LLM response did not contain a JSON object.');
    }
    return Map<String, dynamic>.from(decoded);
  }

  /// Parse the AI response to check if it's an action or plain text
  AgentAction? parseAction(String response) {
    try {
      final trimmed = response.trim();
      String jsonStr = trimmed;

      final codeBlockMatch = RegExp(
        r'```(?:json)?\s*(\{[\s\S]*?\})\s*```',
      ).firstMatch(trimmed);
      if (codeBlockMatch != null) {
        jsonStr = codeBlockMatch.group(1)!.trim();
      } else {
        final startIdx = trimmed.indexOf('{');
        final endIdx = trimmed.lastIndexOf('}');
        if (startIdx != -1 && endIdx > startIdx) {
          jsonStr = trimmed.substring(startIdx, endIdx + 1).trim();
        } else if (startIdx != -1) {
          jsonStr = '${trimmed.substring(startIdx).trim()}\n}';
        }
      }

      if (jsonStr.startsWith('{') && jsonStr.contains('"action"')) {
        try {
          final json = jsonDecode(jsonStr) as Map<String, dynamic>;
          if (json.containsKey('action')) {
            return AgentAction.fromJson(json);
          }
        } catch (e) {
          if (e.toString().contains('Unexpected end of input')) {
            jsonStr += '\n}';
            final json = jsonDecode(jsonStr) as Map<String, dynamic>;
            if (json.containsKey('action')) {
              return AgentAction.fromJson(json);
            }
          }
        }
      }
    } catch (_) {}
    return null;
  }

  /// Fetches available models from the provider's /models endpoint
  Future<List<String>> fetchAvailableModels(
    String baseUrl,
    String apiKey,
  ) async {
    try {
      String cleanBaseUrl = baseUrl;
      if (cleanBaseUrl.endsWith('/chat/completions')) {
        cleanBaseUrl = cleanBaseUrl.replaceAll('/chat/completions', '');
      }

      final response = await http.get(
        Uri.parse('$cleanBaseUrl/models'),
        headers: {'Authorization': 'Bearer $apiKey'},
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        List<String> models;
        if (data is Map && data.containsKey('data')) {
          final modelsList = data['data'] as List;
          models = modelsList.map((m) => m['id'].toString()).toList();
        } else if (data is List) {
          models = data.map((m) => m['id'].toString()).toList();
        } else {
          return [];
        }

        if (isNvidiaBaseUrl(cleanBaseUrl)) {
          return filterNvidiaFreeModels(models);
        }
        models.sort();
        return models;
      }
      return [];
    } catch (e) {
      print('Error fetching models: $e');
      return [];
    }
  }
}
