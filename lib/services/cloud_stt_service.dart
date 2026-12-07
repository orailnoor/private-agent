import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'secure_store.dart';

/// Records one spoken command from the microphone and turns it into text with
/// a cloud Whisper endpoint (Groq by default, any OpenAI-compatible
/// /audio/transcriptions endpoint works).
///
/// Nothing is installed on the phone and no model runs locally.
class CloudSttService {
  static const String keyName = 'stt_api_key';
  static const String defaultBaseUrl = 'https://api.groq.com/openai/v1';
  static const String defaultModel = 'whisper-large-v3-turbo';

  final AudioRecorder _recorder = AudioRecorder();

  Future<bool> get isConfigured async {
    final key = await SecureStore.read(keyName);
    return key != null && key.isNotEmpty;
  }

  /// Listens until the user stops talking, then returns the transcript.
  /// Returns null when nothing was said or the microphone is unavailable.
  Future<String?> listenAndTranscribe({
    Duration maxLength = const Duration(seconds: 15),
    Duration waitForSpeech = const Duration(seconds: 7),
    Duration endSilence = const Duration(milliseconds: 1400),
    double speechThresholdDb = -32,
  }) async {
    if (!await _recorder.hasPermission()) return null;

    final dir = await getTemporaryDirectory();
    final path = '${dir.path}/jarvis_command.m4a';

    await _recorder.start(
      const RecordConfig(
        encoder: AudioEncoder.aacLc,
        sampleRate: 16000,
        numChannels: 1,
      ),
      path: path,
    );

    final startedAt = DateTime.now();
    DateTime lastVoiceAt = startedAt;
    bool heardSpeech = false;

    while (true) {
      await Future.delayed(const Duration(milliseconds: 120));
      final amplitude = await _recorder.getAmplitude();
      final now = DateTime.now();

      if (amplitude.current > speechThresholdDb) {
        heardSpeech = true;
        lastVoiceAt = now;
      }

      final elapsed = now.difference(startedAt);
      if (elapsed > maxLength) break;
      if (!heardSpeech && elapsed > waitForSpeech) break;
      if (heardSpeech && now.difference(lastVoiceAt) > endSilence) break;
    }

    final recordedPath = await _recorder.stop();
    if (!heardSpeech || recordedPath == null) {
      await _deleteQuietly(recordedPath ?? path);
      return null;
    }

    try {
      return await _transcribe(recordedPath);
    } finally {
      await _deleteQuietly(recordedPath);
    }
  }

  Future<String?> _transcribe(String path) async {
    final key = await SecureStore.read(keyName);
    if (key == null || key.isEmpty) return null;

    final prefs = await SharedPreferences.getInstance();
    final base = (prefs.getString('stt_base_url') ?? defaultBaseUrl)
        .replaceAll(RegExp(r'/+$'), '');
    final model = prefs.getString('stt_model') ?? defaultModel;

    final request =
        http.MultipartRequest('POST', Uri.parse('$base/audio/transcriptions'))
          ..headers['Authorization'] = 'Bearer $key'
          ..fields['model'] = model
          ..fields['response_format'] = 'json'
          ..fields['temperature'] = '0';
    request.files.add(
      await http.MultipartFile.fromPath('file', path, filename: 'command.m4a'),
    );

    final response = await request.send().timeout(const Duration(seconds: 30));
    final body = await response.stream.bytesToString();
    if (response.statusCode != 200) {
      throw Exception('Speech-to-text failed (${response.statusCode}): $body');
    }

    final decoded = jsonDecode(body);
    final text = (decoded is Map ? decoded['text'] : null);
    if (text is! String) return null;
    final trimmed = text.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  Future<void> _deleteQuietly(String path) async {
    try {
      final f = File(path);
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  Future<void> dispose() async {
    await _recorder.dispose();
  }
}
