import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:private_agent/services/ai_service.dart';

class _TestSequenceAiService extends AiService {
  final List<AiResponse> responses;
  int calls = 0;
  final List<int?> seenMinMaxTokens = [];

  _TestSequenceAiService(this.responses);

  @override
  bool get isConfigured => true;

  @override
  Future<AiResponse> sendTaskMessage(
    String systemPrompt,
    String prompt, {
    double? temperatureOverride,
    int? minMaxTokens,
  }) async {
    seenMinMaxTokens.add(minMaxTokens);
    final idx = calls < responses.length ? calls : responses.length - 1;
    calls++;
    return responses[idx];
  }
}

void main() {
  test('recognizes only the NVIDIA hosted API URL', () {
    expect(
      AiService.isNvidiaBaseUrl('https://integrate.api.nvidia.com/v1'),
      isTrue,
    );
    expect(AiService.isNvidiaBaseUrl('https://api.deepseek.com'), isFalse);
  });

  test('NVIDIA model picker keeps only verified free chat models', () {
    final models = AiService.filterNvidiaFreeModels([
      'paid/partner-model',
      'nvidia/nemotron-3-super-120b-a12b',
      'nvidia/embed-qa-4',
      'openai/gpt-oss-20b',
    ]);

    expect(models, ['nvidia/nemotron-3-super-120b-a12b', 'openai/gpt-oss-20b']);
  });

  test('GLM is the default NVIDIA model', () {
    expect(AiService.nvidiaDefaultModel, 'z-ai/glm-5.2');
    expect(AiService.nvidiaFreeChatModels.first, 'z-ai/glm-5.2');
  });

  test('parseAction extracts JSON actions cleanly including prose-prefixed fenced responses', () {
    final ai = AiService();

    final raw = ai.parseAction(
      '{"action": "execute_task", "params": {"goal": "open whatsapp"}, "response": "Opening WhatsApp"}',
    );
    expect(raw, isNotNull);
    expect(raw!.action, 'execute_task');
    expect(raw.params['goal'], 'open whatsapp');

    final prefixedFence = ai.parseAction(
      'Sure, running that now:\n```json\n{"action": "execute_task", "params": {"goal": "check whatsapp"}, "response": "Checking"}\n```',
    );
    expect(prefixedFence, isNotNull);
    expect(prefixedFence!.action, 'execute_task');
    expect(prefixedFence.params['goal'], 'check whatsapp');

    final plainChat = ai.parseAction('Hello! How can I help you today?');
    expect(plainChat, isNull);
  });

  group('extractJsonObject & sendStructuredJsonRequest resilience', () {
    test('ignores unmatched braces inside strings and trailing extra braces or prose', () {
      const raw = '''
<think>Thinking with {unbalanced brace...</think>
{
  "skill": {
    "id": "demo_skill",
    "steps": [
      {
        "step_number": 1,
        "instruction": "Type {recipient or {{token in chat and send"
      }
    ]
  },
  "rationale": "Uses {recipient} safely"
}
}}}
Note: customize {another_placeholder} if desired.
''';
      final extracted = AiService.extractJsonObject(raw);
      final decoded = jsonDecode(extracted) as Map<String, dynamic>;
      expect((decoded['skill'] as Map)['id'], 'demo_skill');
      expect(decoded['rationale'], 'Uses {recipient} safely');
    });

    test('repairs truncated steps array and mismatched }}} instead of corrupting closing order', () {
      const truncatedAtStep = '''
{
  "skill": {
    "id": "wa_reply",
    "steps": [
      {
        "step_number": 1,
        "instruction": "Open WhatsApp"
      }
''';
      final decoded1 = jsonDecode(AiService.extractJsonObject(truncatedAtStep))
          as Map<String, dynamic>;
      final steps1 = (decoded1['skill'] as Map)['steps'] as List;
      expect(steps1.length, 1);

      const omittedBracketTripleBrace = '''
{
  "skill": {
    "id": "wa_reply_2",
    "steps": [
      {
        "step_number": 1,
        "instruction": "Tap Send"
      }
      }}}
''';
      final decoded2 = jsonDecode(
        AiService.extractJsonObject(omittedBracketTripleBrace),
      ) as Map<String, dynamic>;
      expect((decoded2['skill'] as Map)['id'], 'wa_reply_2');
      expect(((decoded2['skill'] as Map)['steps'] as List).length, 1);
    });

    test('sanitizes comments, trailing commas, raw newlines, invalid regex escapes, and truncated strings', () {
      const messy = '''
```json
{
  // explanatory comment
  "skill": {
    "id": "regex_test",
    "steps": [
      {
        "step_number": 1,
        "instruction": "Line one
Line two with \\d+ digits",
        "expected_element_hint": "OK",
      },
    ],
  },
  "rationale": "Truncated explanation mid-sentence
''';
      final decoded =
          jsonDecode(AiService.extractJsonObject(messy)) as Map<String, dynamic>;
      final skill = decoded['skill'] as Map<String, dynamic>;
      expect(skill['id'], 'regex_test');
      final steps = skill['steps'] as List;
      expect(steps.length, 1);
      expect((steps.first as Map)['instruction'], contains('Line one\nLine two'));
      expect(decoded['rationale'], 'Truncated explanation mid-sentence');
    });

    test('sendStructuredJsonRequest retries on parse failure when parseRetries > 0', () async {
      final seqAi = _TestSequenceAiService([
        AiResponse('Sorry, let me think about that first.', 50,
            finishReason: 'length'),
        AiResponse(
          jsonEncode({'ok': true, 'recovered': 'yes'}),
          80,
          finishReason: 'stop',
        ),
      ]);

      final res = await seqAi.sendStructuredJsonRequest(
        systemPrompt: 'sys',
        prompt: 'user',
        minMaxTokens: 4096,
        parseRetries: 1,
      );

      expect(res['ok'], isTrue);
      expect(res['recovered'], 'yes');
      expect(seqAi.calls, 2);
      expect(seqAi.seenMinMaxTokens, [4096, 8192]);
    });

    test('quotes unquoted bare string values and handles prose starting with numbers or booleans', () {
      const bareReasoning = '''
{
  "criteria_met": false,
  "reasoning": The response typing failed (Step 4) and no message was sent.
}
''';
      final decoded1 =
          jsonDecode(AiService.extractJsonObject(bareReasoning))
              as Map<String, dynamic>;
      expect(decoded1['criteria_met'], isFalse);
      expect(
        decoded1['reasoning'],
        'The response typing failed (Step 4) and no message was sent.',
      );

      const missingOpeningQuoteOnly = '''
{
  "criteria_met": false,
  "reasoning": Typing failed, no reply.",
  "step": 4
}
''';
      final decoded2 =
          jsonDecode(AiService.extractJsonObject(missingOpeningQuoteOnly))
              as Map<String, dynamic>;
      expect(decoded2['criteria_met'], isFalse);
      expect(decoded2['reasoning'], 'Typing failed, no reply.');
      expect(decoded2['step'], 4);

      const proseNumberAndBool = '''
{
  "ok": true,
  "count": 4,
  "note": 4 steps failed after click,
  "summary": true cause is unfocused EditText
}
''';
      final decoded3 =
          jsonDecode(AiService.extractJsonObject(proseNumberAndBool))
              as Map<String, dynamic>;
      expect(decoded3['ok'], isTrue);
      expect(decoded3['count'], 4);
      expect(decoded3['note'], '4 steps failed after click');
      expect(decoded3['summary'], 'true cause is unfocused EditText');
    });
  });
}
