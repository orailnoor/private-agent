import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'cloud_stt_service.dart';
import 'secure_store.dart';
import 'wake_service.dart';

/// Hands-free "Jarvis" loop:
///
///   wake word -> record command -> cloud speech-to-text -> agent -> spoken reply
///
/// The wake word runs on-device. Everything heavy (speech recognition and the
/// language model) runs in the cloud, so no model is installed on the phone.
class JarvisController {
  JarvisController._();
  static final JarvisController instance = JarvisController._();

  static const String picovoiceKeyName = 'picovoice_access_key';
  static const String _enabledPref = 'jarvis_enabled';
  static const MethodChannel _channel = MethodChannel('com.privateagent/wake');

  final WakeService _wake = WakeService();
  final CloudSttService _stt = CloudSttService();

  /// Set by the home screen: runs a transcribed command through the agent.
  Future<void> Function(String text)? onCommand;

  /// Set by the home screen: speaks short status messages out loud.
  void Function(String message)? onMessage;

  bool _active = false;
  bool _busy = false;

  bool get isActive => _active;

  /// Returns null on success, or a human-readable error.
  Future<String?> enable() async {
    final picovoiceKey = await SecureStore.read(picovoiceKeyName);
    if (picovoiceKey == null || picovoiceKey.isEmpty) {
      return 'Add your Picovoice AccessKey first.';
    }
    if (!await _stt.isConfigured) {
      return 'Add your Groq API key (for speech-to-text) first.';
    }

    final mic = await Permission.microphone.request();
    if (!mic.isGranted) {
      return 'Microphone permission is required.';
    }
    await Permission.notification.request();

    try {
      await _channel.invokeMethod('start');
    } catch (_) {
      // The service only keeps the process alive; carry on without it.
    }

    _wake.onWake = _handleWake;
    final ok = await _wake.start(picovoiceKey);
    if (!ok) {
      try {
        await _channel.invokeMethod('stop');
      } catch (_) {}
      return 'Wake word could not start: ${_wake.lastError}';
    }

    _active = true;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_enabledPref, true);
    return null;
  }

  Future<void> disable() async {
    _active = false;
    await _wake.stop();
    try {
      await _channel.invokeMethod('stop');
    } catch (_) {}
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_enabledPref, false);
  }

  /// Called once at app start: turns Jarvis back on if it was on before.
  Future<void> restoreIfEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_enabledPref) ?? false) {
      await enable();
    }
  }

  Future<void> _handleWake() async {
    if (_busy || !_active) return;
    _busy = true;
    try {
      await _wake.pause(); // release the mic for recording
      await HapticFeedback.heavyImpact();

      final text = await _stt.listenAndTranscribe();
      if (text == null) {
        onMessage?.call("I didn't catch that.");
        return;
      }

      final handler = onCommand;
      if (handler != null) {
        await handler(text);
      }
    } catch (e) {
      onMessage?.call('Sorry, something went wrong with voice input.');
    } finally {
      _busy = false;
      if (_active) {
        await _wake.resume();
      }
    }
  }
}
