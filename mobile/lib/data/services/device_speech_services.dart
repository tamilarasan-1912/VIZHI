import 'dart:async';
import 'package:contracts/contracts.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:speech_to_text/speech_to_text.dart';

/// Singleton-safe wrapper around SpeechToText.
/// Fixes Phase 1 Bug 1 (stuck _listening flag & leaked singleton callbacks)
/// and Phase 1 Bug 2 (explicit localeId + forced onDevice recognition).
class DeviceSpeechRecognitionService implements SpeechRecognitionService {
  static final DeviceSpeechRecognitionService instance =
      DeviceSpeechRecognitionService._internal();

  DeviceSpeechRecognitionService._internal();

  final SpeechToText _stt = SpeechToText();
  final StreamController<SpeechTranscript> _resultsCtrl =
      StreamController<SpeechTranscript>.broadcast();
  final StreamController<bool> _listeningCtrl =
      StreamController<bool>.broadcast();

  bool _initialized = false;
  bool _isListening = false;
  Timer? _timeoutTimer;

  @override
  bool get isListening => _isListening;

  @override
  Stream<SpeechTranscript> get results => _resultsCtrl.stream;

  @override
  Stream<bool> get listeningState => _listeningCtrl.stream;

  void _setListening(bool value) {
    if (_isListening == value) return;
    _isListening = value;
    if (!value) {
      _timeoutTimer?.cancel();
      _timeoutTimer = null;
    }
    if (!_listeningCtrl.isClosed) {
      _listeningCtrl.add(value);
    }
  }

  @override
  Future<bool> initialize(String languageCode) async {
    if (_initialized) return true;
    try {
      _initialized = await _stt.initialize(
        onStatus: (String status) {
          if (status == 'done' || status == 'notListening') {
            _setListening(false);
          }
        },
        onError: (_) {
          _setListening(false);
        },
      );
      return _initialized;
    } catch (_) {
      _setListening(false);
      return false;
    }
  }

  @override
  Future<bool> startListening({required String localeId}) async {
    final bool ok = await initialize(localeId);
    if (!ok) {
      _setListening(false);
      return false;
    }

    await stopListening();
    _setListening(true);

    // Hard timeout guarantee: _listening can NEVER stay stuck true.
    _timeoutTimer?.cancel();
    _timeoutTimer = Timer(const Duration(seconds: 9), () {
      stopListening();
    });

    try {
      await _stt.listen(
        localeId: localeId,
        listenOptions: SpeechListenOptions(
          listenMode: ListenMode.confirmation,
          onDevice: true,
          partialResults: true,
        ),
        onResult: (res) {
          if (!_resultsCtrl.isClosed) {
            _resultsCtrl.add(
              SpeechTranscript(
                text: res.recognizedWords.trim(),
                isFinal: res.finalResult,
              ),
            );
          }
          if (res.finalResult) {
            _setListening(false);
          }
        },
      );
      return true;
    } catch (_) {
      _setListening(false);
      return false;
    }
  }

  @override
  Future<void> stopListening() async {
    _timeoutTimer?.cancel();
    _timeoutTimer = null;
    try {
      if (_stt.isListening) {
        await _stt.stop();
      }
    } catch (_) {}
    _setListening(false);
  }

  @override
  Future<void> dispose() async {
    await stopListening();
  }
}

class DeviceSpeechSynthesisService implements SpeechSynthesisService {
  final FlutterTts _tts = FlutterTts();

  @override
  Future<void> initialize(String languageCode) async {
    await _tts.setLanguage(languageCode);
  }

  @override
  Future<void> speak(String text, {double rate = 0.48, bool interrupt = false}) async {
    if (text.trim().isEmpty) return;
    if (interrupt) {
      await _tts.stop();
    }
    await _tts.setSpeechRate(rate);
    await _tts.speak(text);
  }

  @override
  Future<void> stop() async {
    await _tts.stop();
  }

  @override
  Future<void> dispose() async {
    await _tts.stop();
  }
}
