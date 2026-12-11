import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../models/agent_action.dart';
import 'agent_tool_registry.dart';

class AiResponse {
  final String content;
  final int totalTokens;
  final String? finishReason;
  AiResponse(this.content, this.totalTokens, {this.finishReason});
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

  /// Strips `<think>` blocks, extracts fenced or top-level JSON objects with
  /// full JSON string awareness, and repairs common LLM JSON syntax/truncation
  /// issues (trailing commas, comments, unescaped control chars, mismatched
  /// array/object closers, and unclosed tails) before `jsonDecode`.
  static String extractJsonObject(String rawText) {
    final cleaned = _stripThinkingBlocks(rawText);
    if (cleaned.isEmpty) return '';

    final candidates = _collectJsonCandidates(cleaned);
    for (final candidate in candidates) {
      final resolved = _tryResolveJsonObject(candidate);
      if (resolved != null) {
        return resolved;
      }
    }

    if (candidates.isNotEmpty) {
      return _repairTruncatedOrMismatchedJson(
        _sanitizeJsonSyntax(candidates.first),
      );
    }
    return cleaned;
  }

  static String _stripThinkingBlocks(String rawText) {
    return rawText
        .replaceAll(RegExp(r'<think>[\s\S]*?</think>', caseSensitive: false), '')
        .trim();
  }

  static List<String> _collectJsonCandidates(String cleaned) {
    final candidates = <String>[];
    final seen = <String>{};

    void addCandidate(String value) {
      final trimmed = value.trim();
      if (trimmed.isNotEmpty && seen.add(trimmed)) {
        candidates.add(trimmed);
      }
    }

    // 1. Complete fenced blocks (non-greedy so multiple blocks stay isolated)
    final fencedMatches = RegExp(
      r'```(?:json)?\s*([\s\S]*?)\s*```',
      caseSensitive: false,
    ).allMatches(cleaned);
    for (final m in fencedMatches) {
      final block = (m.group(1) ?? '').trim();
      final braceIdx = block.indexOf('{');
      if (braceIdx != -1) {
        addCandidate(block.substring(braceIdx));
      }
    }

    // 2. Unclosed code fence (e.g. response truncated before closing ```)
    final openFenceMatch = RegExp(
      r'```(?:json)?\s*(\{[\s\S]*)',
      caseSensitive: false,
    ).firstMatch(cleaned);
    if (openFenceMatch != null) {
      addCandidate(openFenceMatch.group(1)!);
    }

    // 3. Top-level object slices starting from '{' positions (capped to stay linear)
    var scanIdx = 0;
    var fallbackStarts = 0;
    while (scanIdx < cleaned.length) {
      final start = cleaned.indexOf('{', scanIdx);
      if (start == -1) break;
      final balanced = _sliceBalancedJsonObject(cleaned, start);
      if (balanced != null) {
        addCandidate(balanced);
        scanIdx = start + balanced.length;
      } else {
        addCandidate(cleaned.substring(start));
        fallbackStarts++;
        if (fallbackStarts >= 8) break;
        scanIdx = start + 1;
      }
    }

    return candidates;
  }

  static String? _tryResolveJsonObject(String candidate) {
    final directSlice = _sliceBalancedJsonObject(candidate, 0);
    if (directSlice != null && _decodesToMap(directSlice)) {
      return directSlice;
    }
    if (_decodesToMap(candidate)) {
      return candidate;
    }

    final sanitized = _sanitizeJsonSyntax(candidate);
    final sanitizedSlice = _sliceBalancedJsonObject(sanitized, 0);
    if (sanitizedSlice != null && _decodesToMap(sanitizedSlice)) {
      return sanitizedSlice;
    }
    if (_decodesToMap(sanitized)) {
      return sanitized;
    }

    final repaired = _repairTruncatedOrMismatchedJson(sanitized);
    if (_decodesToMap(repaired)) {
      return repaired;
    }
    return null;
  }

  static bool _decodesToMap(String candidate) {
    try {
      return jsonDecode(candidate) is Map;
    } catch (_) {
      return false;
    }
  }

  /// Tracks string escapes and brace/bracket nesting to return the exact slice
  /// of the outermost JSON object at [startIdx], ignoring trailing text or braces.
  static String? _sliceBalancedJsonObject(String input, int startIdx) {
    if (startIdx < 0 || startIdx >= input.length || input[startIdx] != '{') {
      return null;
    }
    var inString = false;
    var escaped = false;
    final stack = <String>[];

    for (var i = startIdx; i < input.length; i++) {
      final ch = input[i];
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (ch == '\\') {
          escaped = true;
        } else if (ch == '"') {
          inString = false;
        }
        continue;
      }

      if (ch == '"') {
        inString = true;
      } else if (ch == '{' || ch == '[') {
        stack.add(ch);
      } else if (ch == '}') {
        if (stack.isNotEmpty && stack.last == '{') {
          stack.removeLast();
          if (stack.isEmpty) {
            return input.substring(startIdx, i + 1);
          }
        } else {
          return null;
        }
      } else if (ch == ']') {
        if (stack.isNotEmpty && stack.last == '[') {
          stack.removeLast();
        } else {
          return null;
        }
      }
    }
    return null;
  }

  static bool _isHexDigit(String ch) {
    if (ch.length != 1) return false;
    final code = ch.codeUnitAt(0);
    return (code >= 48 && code <= 57) ||
        (code >= 65 && code <= 70) ||
        (code >= 97 && code <= 102);
  }

  /// Removes JS comments and trailing commas outside strings, quotes bare
  /// unquoted string values after `:`, and escapes raw control characters and
  /// invalid backslashes inside strings.
  static String _sanitizeJsonSyntax(String input) {
    final out = StringBuffer();
    var inString = false;
    var escaped = false;
    var justSawColon = false;

    for (var i = 0; i < input.length; i++) {
      final ch = input[i];
      if (inString) {
        if (escaped) {
          escaped = false;
          if (ch == 'u') {
            final has4Hex = i + 4 < input.length &&
                _isHexDigit(input[i + 1]) &&
                _isHexDigit(input[i + 2]) &&
                _isHexDigit(input[i + 3]) &&
                _isHexDigit(input[i + 4]);
            if (has4Hex) {
              out.write('\\u');
            } else {
              out.write('\\\\u');
            }
          } else if ('"\\/bfnrt'.contains(ch)) {
            out.write('\\$ch');
          } else {
            // Invalid JSON escape such as \d or \s -> double-escape backslash
            out.write('\\\\$ch');
          }
          continue;
        }
        if (ch == '\\') {
          escaped = true;
          continue;
        }
        if (ch == '"') {
          inString = false;
          out.write(ch);
          continue;
        }
        if (ch == '\n') {
          out.write('\\n');
        } else if (ch == '\r') {
          out.write('\\r');
        } else if (ch == '\t') {
          out.write('\\t');
        } else if (ch.codeUnitAt(0) < 0x20) {
          out.write(' ');
        } else {
          out.write(ch);
        }
        continue;
      }

      // Skip // line comments outside strings
      if (ch == '/' && i + 1 < input.length && input[i + 1] == '/') {
        i += 2;
        while (i < input.length && input[i] != '\n') {
          i++;
        }
        if (i < input.length) out.write('\n');
        continue;
      }

      // Skip /* ... */ block comments outside strings
      if (ch == '/' && i + 1 < input.length && input[i + 1] == '*') {
        i += 2;
        while (i + 1 < input.length &&
            !(input[i] == '*' && input[i + 1] == '/')) {
          i++;
        }
        i++;
        continue;
      }

      if (ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r') {
        out.write(ch);
        continue;
      }

      if (justSawColon) {
        justSawColon = false;
        if (ch != '"' &&
            ch != '{' &&
            ch != '[' &&
            ch != '}' &&
            ch != ']' &&
            ch != ',') {
          final primLen = _matchJsonPrimitiveLength(input, i);
          if (primLen > 0) {
            out.write(input.substring(i, i + primLen));
            i += primLen - 1;
            continue;
          }

          if (ch == "'") {
            final sqEnd = _findSingleQuotedEnd(input, i);
            if (sqEnd != -1) {
              final inner = input
                  .substring(i + 1, sqEnd)
                  .replaceAll("\\'", "'");
              out.write(jsonEncode(inner));
              i = sqEnd;
              continue;
            }
          }

          final bareEnd = _findUnquotedValueEnd(input, i);
          var rawVal = input.substring(i, bareEnd).trimRight();
          if (rawVal.endsWith('"') && '"'.allMatches(rawVal).length == 1) {
            rawVal = rawVal.substring(0, rawVal.length - 1).trimRight();
          }
          out.write(jsonEncode(rawVal));
          i = bareEnd - 1;
          continue;
        }
      }

      // Skip trailing commas before closing '}' or ']'
      if (ch == ',') {
        var look = i + 1;
        while (look < input.length && _isWhitespaceOrCommentStart(input, look)) {
          if (input[look] == '/' &&
              look + 1 < input.length &&
              input[look + 1] == '/') {
            look += 2;
            while (look < input.length && input[look] != '\n') {
              look++;
            }
          } else if (input[look] == '/' &&
              look + 1 < input.length &&
              input[look + 1] == '*') {
            look += 2;
            while (look + 1 < input.length &&
                !(input[look] == '*' && input[look + 1] == '/')) {
              look++;
            }
            look += 2;
          } else {
            look++;
          }
        }
        if (look < input.length &&
            (input[look] == '}' || input[look] == ']')) {
          continue;
        }
      }

      if (ch == '"') {
        inString = true;
      } else if (ch == ':') {
        justSawColon = true;
      }
      out.write(ch);
    }

    if (inString && escaped) {
      out.write('\\\\');
    }
    return out.toString();
  }

  static int _skipWsAndComments(String input, int idx) {
    var look = idx;
    while (look < input.length) {
      final ch = input[look];
      if (ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r') {
        look++;
      } else if (ch == '/' &&
          look + 1 < input.length &&
          input[look + 1] == '/') {
        look += 2;
        while (look < input.length && input[look] != '\n') {
          look++;
        }
      } else if (ch == '/' &&
          look + 1 < input.length &&
          input[look + 1] == '*') {
        look += 2;
        while (look + 1 < input.length &&
            !(input[look] == '*' && input[look + 1] == '/')) {
          look++;
        }
        look = (look + 1 < input.length) ? look + 2 : input.length;
      } else {
        break;
      }
    }
    return look;
  }

  static bool _looksLikeObjectKeyStart(String input, int quoteIdx) {
    if (quoteIdx >= input.length || input[quoteIdx] != '"') return false;
    var escaped = false;
    for (var k = quoteIdx + 1; k < input.length; k++) {
      final ch = input[k];
      if (escaped) {
        escaped = false;
      } else if (ch == '\\') {
        escaped = true;
      } else if (ch == '\n' || ch == '\r') {
        return false;
      } else if (ch == '"') {
        final after = _skipWsAndComments(input, k + 1);
        return after < input.length && input[after] == ':';
      }
    }
    return false;
  }

  static int _matchJsonPrimitiveLength(String input, int start) {
    int? len;
    if (input.startsWith('true', start)) {
      len = 4;
    } else if (input.startsWith('false', start)) {
      len = 5;
    } else if (input.startsWith('null', start)) {
      len = 4;
    } else {
      final numMatch = RegExp(
        r'-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?',
      ).matchAsPrefix(input, start);
      if (numMatch != null) {
        len = numMatch.end - start;
      }
    }
    if (len == null || len == 0) return 0;

    var after = start + len;
    while (after < input.length &&
        (input[after] == ' ' || input[after] == '\t')) {
      after++;
    }
    if (after >= input.length) return len;
    final boundary = input[after];
    if (boundary == ',' || boundary == '}' || boundary == ']') {
      return len;
    }
    if (boundary == '/' &&
        after + 1 < input.length &&
        (input[after + 1] == '/' || input[after + 1] == '*')) {
      return len;
    }
    if (boundary == '\n' || boundary == '\r') {
      final next = _skipWsAndComments(input, after);
      if (next >= input.length ||
          input[next] == '}' ||
          input[next] == ']' ||
          input[next] == ',' ||
          (input[next] == '"' && _looksLikeObjectKeyStart(input, next))) {
        return len;
      }
    }
    return 0;
  }

  static int _findSingleQuotedEnd(String input, int start) {
    var escaped = false;
    for (var k = start + 1; k < input.length; k++) {
      final ch = input[k];
      if (escaped) {
        escaped = false;
      } else if (ch == '\\') {
        escaped = true;
      } else if (ch == '\n' || ch == '\r') {
        return -1;
      } else if (ch == "'") {
        return k;
      }
    }
    return -1;
  }

  static int _findUnquotedValueEnd(String input, int start) {
    for (var k = start; k < input.length; k++) {
      final ch = input[k];
      if (ch == '\n' || ch == '\r') {
        final next = _skipWsAndComments(input, k + 1);
        if (next >= input.length ||
            input[next] == '}' ||
            input[next] == ']' ||
            (input[next] == '"' && _looksLikeObjectKeyStart(input, next))) {
          return k;
        }
      } else if (ch == ',') {
        final next = _skipWsAndComments(input, k + 1);
        if (next >= input.length ||
            input[next] == '}' ||
            input[next] == ']' ||
            (input[next] == '"' && _looksLikeObjectKeyStart(input, next))) {
          return k;
        }
      } else if (ch == '}' || ch == ']') {
        final next = _skipWsAndComments(input, k + 1);
        if (next >= input.length ||
            input[next] == ',' ||
            input[next] == '}' ||
            input[next] == ']' ||
            (input[next] == '"' && _looksLikeObjectKeyStart(input, next))) {
          return k;
        }
      }
    }
    return input.length;
  }

  static bool _isWhitespaceOrCommentStart(String text, int index) {
    final ch = text[index];
    if (ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r') return true;
    if (ch == '/' && index + 1 < text.length) {
      return text[index + 1] == '/' || text[index + 1] == '*';
    }
    return false;
  }

  /// Repairs truncated tails and mismatched container closers (for example when
  /// a model forgets ']' and emits '}}}') while keeping LIFO bracket order.
  static String _repairTruncatedOrMismatchedJson(String input) {
    final startIdx = input.indexOf('{');
    if (startIdx == -1) return input.trim();

    final out = StringBuffer();
    final stack = <String>[];
    final expectingValueStack = <bool>[];
    var inString = false;
    var escaped = false;

    for (var i = startIdx; i < input.length; i++) {
      final ch = input[i];
      if (inString) {
        if (escaped) {
          escaped = false;
          out.write(ch);
        } else if (ch == '\\') {
          escaped = true;
          out.write(ch);
        } else if (ch == '"') {
          inString = false;
          out.write(ch);
        } else {
          out.write(ch);
        }
        continue;
      }

      if (ch == '"') {
        inString = true;
        out.write(ch);
      } else if (ch == '{') {
        stack.add('{');
        expectingValueStack.add(false);
        out.write(ch);
      } else if (ch == '[') {
        stack.add('[');
        expectingValueStack.add(true);
        out.write(ch);
      } else if (ch == ':') {
        if (stack.isNotEmpty && stack.last == '{') {
          expectingValueStack[expectingValueStack.length - 1] = true;
        }
        out.write(ch);
      } else if (ch == ',') {
        if (stack.isNotEmpty && stack.last == '{') {
          expectingValueStack[expectingValueStack.length - 1] = false;
        }
        out.write(ch);
      } else if (ch == '}') {
        // If an array '[' was left open before enclosing object '}', close ']' first.
        while (stack.isNotEmpty &&
            stack.last == '[' &&
            stack.contains('{')) {
          _trimTrailingCommaInBuffer(out);
          stack.removeLast();
          expectingValueStack.removeLast();
          out.write(']');
        }
        if (stack.isNotEmpty && stack.last == '{') {
          _trimTrailingCommaInBuffer(out);
          stack.removeLast();
          expectingValueStack.removeLast();
          out.write('}');
          if (stack.isEmpty) {
            return out.toString();
          }
        }
      } else if (ch == ']') {
        while (stack.isNotEmpty &&
            stack.last == '{' &&
            stack.contains('[')) {
          _trimTrailingCommaInBuffer(out);
          stack.removeLast();
          expectingValueStack.removeLast();
          out.write('}');
        }
        if (stack.isNotEmpty && stack.last == '[') {
          _trimTrailingCommaInBuffer(out);
          stack.removeLast();
          expectingValueStack.removeLast();
          out.write(']');
        }
      } else {
        out.write(ch);
      }
    }

    var repaired = out.toString();
    if (inString) {
      if (escaped && repaired.isNotEmpty) {
        repaired = repaired.substring(0, repaired.length - 1);
      }
      repaired += '"';
      if (stack.isNotEmpty &&
          stack.last == '{' &&
          !expectingValueStack.last) {
        repaired += ': null';
      }
    } else {
      repaired = _repairNonStringTail(repaired);
      if (stack.isNotEmpty &&
          stack.last == '{' &&
          !expectingValueStack.last &&
          repaired.endsWith('"')) {
        repaired += ': null';
      }
    }

    final closeBuf = StringBuffer(repaired);
    for (final opener in stack.reversed) {
      closeBuf.write(opener == '[' ? ']' : '}');
    }
    return closeBuf.toString();
  }

  static void _trimTrailingCommaInBuffer(StringBuffer buf) {
    final s = buf.toString();
    final trimmedRight = s.replaceFirst(RegExp(r',\s*$'), '');
    if (trimmedRight.length != s.length) {
      buf
        ..clear()
        ..write(trimmedRight);
    }
  }

  static String _repairNonStringTail(String text) {
    var trimmed = text.trimRight();
    if (trimmed.endsWith(',')) {
      return trimmed.substring(0, trimmed.length - 1).trimRight();
    }
    if (trimmed.endsWith(':')) {
      return '$trimmed null';
    }
    final tokenMatch = RegExp(r'(^|[\s:\[,])(tru|tr|t|fals|fal|fa|f|nul|nu|n)$')
        .firstMatch(trimmed);
    if (tokenMatch != null) {
      final partial = tokenMatch.group(2)!;
      final completed = partial.startsWith('t')
          ? 'true'
          : (partial.startsWith('f') ? 'false' : 'null');
      return trimmed.substring(0, trimmed.length - partial.length) + completed;
    }
    final numMatch = RegExp(r'(^|[\s:\[,])(-|\d+\.|\d+(?:\.\d+)?[eE][+-]?)$')
        .firstMatch(trimmed);
    if (numMatch != null) {
      return '${trimmed}0';
    }
    return trimmed;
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
  bool _enableVerbosePromptTrace = false;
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
- send_media: {"media_type": "photo|video|document|audio|any", "query": "optional keyword or filename", "latest": true} - Finds a matching photo, video, audio, or file on the phone to send back

MULTI-STEP TASK (for anything that requires more than one action):
- execute_task: {"goal": "description of the full task"} - Automatically combines native tools (camera photo, audio recording, filesystem read/write/list, flashlight, telemetry, location, notifications, SMS, call log, clipboard, media delivery) AND screen UI automation step by step

CRITICAL RULES:
1. If the user request contains "and" or involves MULTIPLE steps (e.g., take a photo and share with me, read a file and summarize, open + search, open + send), you MUST use execute_task. NEVER use open_app for these.
2. execute_task handles everything: native hardware/camera/file tools, delivering media back to the originating chat channel, opening apps, finding elements, clicking, typing, scrolling, and reading screen information.
3. If the request matches any ACTIVE PERSONA CUSTOM SKILLS listed below, ALWAYS use execute_task with a clear goal so the skill recipe executes.
4. When the user asks to "share with me" or "send me" media/files without naming WhatsApp or another external app, respond via the originating channel context rather than opening external share sheets.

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
    _enableVerbosePromptTrace = prefs.getBool('api_verbose_prompt_trace') ?? false;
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
    bool? enableVerbosePromptTrace,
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
    if (enableVerbosePromptTrace != null) {
      _enableVerbosePromptTrace = enableVerbosePromptTrace;
      await prefs.setBool('api_verbose_prompt_trace', enableVerbosePromptTrace);
    }
  }

  Future<void> saveVerbosePromptTrace(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    _enableVerbosePromptTrace = enabled;
    await prefs.setBool('api_verbose_prompt_trace', enabled);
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
  bool get enableVerbosePromptTrace => _enableVerbosePromptTrace;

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
    if (basePrompt == _systemPrompt) {
      buf.write(
        '\n\nEXTENDED SINGLE-STEP TOOLS (also available inside execute_task):\n'
        '${AgentToolRegistry().buildSingleStepToolsPrompt()}',
      );
    }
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

  static const Object _cancelCheckZoneKey = #privateAgentAiCancelCheck;

  /// Runs [body] with a cancellation predicate visible to [sendTaskMessage]
  /// retry loops without altering subclass method signatures.
  static R runWithCancellationCheck<R>(
    bool Function() isCancelled,
    R Function() body,
  ) {
    return runZoned(body, zoneValues: {_cancelCheckZoneKey: isCancelled});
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

    final isCancelled =
        Zone.current[_cancelCheckZoneKey] as bool Function()?;
    int maxRetries = 4;
    int currentTry = 0;

    while (true) {
      if (isCancelled?.call() == true) {
        throw Exception('Task cancelled by user.');
      }
      try {
        currentTry++;
        final messages = [
          if (_useSystemPrompt) {'role': 'system', 'content': systemPrompt},
          {'role': 'user', 'content': prompt},
        ];

        final requestUrl = _resolveCompletionsUrl();
        if (_enableVerbosePromptTrace) {
          developer.log(
            'Task AI Request [model=$_model, systemEnabled=$_useSystemPrompt]:\n'
            '--- SYSTEM ---\n$systemPrompt\n--- USER ---\n$prompt',
            name: 'AiService',
          );
        }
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
        final firstChoice = choices[0] as Map;
        final message = firstChoice['message'];
        final finishReason = firstChoice['finish_reason']?.toString();
        String content = message is Map
            ? (message['content']?.toString() ?? '')
            : '';

        content = _stripThinkingBlocks(content);

        if (content.trim().isEmpty) {
          throw Exception(
            finishReason == 'length'
                ? 'API exhausted its token limit during reasoning before answering. Try again or increase Max Tokens in Settings.'
                : 'API returned an empty response. This may be due to strict rate limits or safety filters.',
          );
        }

        int tokens = 0;
        final usage = data['usage'];
        if (usage is Map && usage['total_tokens'] is num) {
          tokens = (usage['total_tokens'] as num).toInt();
        }
        if (_enableVerbosePromptTrace) {
          developer.log(
            'Task AI Response [tokens=$tokens, finish=${finishReason ?? "unknown"}]:\n$content',
            name: 'AiService',
          );
        }
        return AiResponse(content, tokens, finishReason: finishReason);
      } catch (e) {
        if (isCancelled?.call() == true) {
          rethrow;
        }
        if (currentTry > maxRetries) {
          if (e is Exception) rethrow;
          throw Exception('Network error after $maxRetries retries: $e');
        }
        int delaySeconds = 3 * currentTry;
        developer.log(
          'API call failed ($e), retrying $currentTry/$maxRetries in $delaySeconds seconds...',
          name: 'PrivateAgent',
        );
        for (int s = 0; s < delaySeconds * 4; s++) {
          if (isCancelled?.call() == true) {
            throw Exception('Task cancelled by user.');
          }
          await Future.delayed(const Duration(milliseconds: 250));
        }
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
    int parseRetries = 0,
  }) async {
    var activePrompt = prompt;
    var activeMinTokens = minMaxTokens;
    FormatException? lastFormatError;

    for (var attempt = 0; attempt <= parseRetries; attempt++) {
      final response = await sendTaskMessage(
        systemPrompt,
        activePrompt,
        temperatureOverride: temperatureOverride ?? 0.3,
        minMaxTokens: activeMinTokens,
      );
      final jsonStr = extractJsonObject(response.content);
      try {
        final decoded = jsonDecode(jsonStr);
        if (decoded is! Map) {
          throw const FormatException(
            'LLM response did not contain a JSON object.',
          );
        }
        return Map<String, dynamic>.from(decoded);
      } on FormatException catch (e) {
        lastFormatError = e;
        if (attempt >= parseRetries) {
          rethrow;
        }
        if (response.finishReason == 'length' && activeMinTokens < 8192) {
          activeMinTokens = 8192;
        }
        activePrompt = '''
Your previous response could not be parsed as valid JSON (${e.message}).
Respond again with ONLY ONE complete, strictly valid JSON object matching the exact schema requested.
CRITICAL:
- Output raw JSON only (no markdown code fences, no commentary, no extra trailing braces).
- Keep all strings valid JSON and close every array "[" before closing "}".

Original request:
$prompt
''';
      }
    }

    throw lastFormatError ??
        const FormatException('LLM response did not contain a JSON object.');
  }

  /// Parse the AI response to check if it's an action or plain text
  AgentAction? parseAction(String response) {
    try {
      final trimmed = response.trim();
      if (!trimmed.contains('{') || !trimmed.contains('"action"')) {
        return null;
      }

      final jsonStr = extractJsonObject(trimmed);
      if (jsonStr.startsWith('{') && jsonStr.contains('"action"')) {
        final json = jsonDecode(jsonStr);
        if (json is Map && json.containsKey('action')) {
          return AgentAction.fromJson(Map<String, dynamic>.from(json));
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
