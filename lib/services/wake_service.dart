import 'package:porcupine_flutter/porcupine.dart';
import 'package:porcupine_flutter/porcupine_manager.dart';

/// On-device wake word detector ("Jarvis"), powered by Picovoice Porcupine.
/// The detector is a tiny keyword spotter, not a language model.
class WakeService {
  PorcupineManager? _manager;
  bool _listening = false;
  String lastError = '';

  /// Called every time the wake word is heard.
  void Function()? onWake;

  bool get isListening => _listening;

  Future<bool> start(String accessKey) async {
    if (_manager != null) {
      return resume();
    }
    try {
      _manager = await PorcupineManager.fromBuiltInKeywords(
        accessKey,
        [BuiltInKeyword.JARVIS],
        (int keywordIndex) {
          onWake?.call();
        },
        errorCallback: (error) {
          lastError = error.toString();
        },
      );
      await _manager!.start();
      _listening = true;
      return true;
    } catch (e) {
      lastError = e.toString();
      _manager = null;
      _listening = false;
      return false;
    }
  }

  /// Temporarily release the microphone (e.g. while recording a command).
  Future<void> pause() async {
    if (_manager == null || !_listening) return;
    try {
      await _manager!.stop();
    } catch (_) {}
    _listening = false;
  }

  Future<bool> resume() async {
    if (_manager == null) return false;
    if (_listening) return true;
    try {
      await _manager!.start();
      _listening = true;
      return true;
    } catch (e) {
      lastError = e.toString();
      return false;
    }
  }

  Future<void> stop() async {
    try {
      await _manager?.stop();
      await _manager?.delete();
    } catch (_) {}
    _manager = null;
    _listening = false;
  }
}
