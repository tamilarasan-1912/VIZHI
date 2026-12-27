import 'package:contracts/contracts.dart';
import 'device_speech_services.dart';
import 'native_platform_bridge.dart';

/// Offline-first TTS router: uses local Sherpa-ONNX Tamil/English packs via
/// native bridge when installed on device, otherwise falls back transparently
/// to DeviceSpeechSynthesisService with native AudioFocus management.
class HybridSpeechSynthesisService implements SpeechSynthesisService {
  final NativePlatformBridge bridge;
  final DeviceSpeechSynthesisService fallbackTts;
  String _localeId = 'ta-IN';
  bool _sherpaPackAvailable = false;

  HybridSpeechSynthesisService({
    required this.bridge,
    required this.fallbackTts,
  });

  bool get usingSherpaOfflinePack => _sherpaPackAvailable;

  @override
  Future<void> initialize(String languageCode) async {
    _localeId = languageCode;
    final InstalledModelsStatus status = await bridge.checkInstalledModels();
    _sherpaPackAvailable = status.sherpaTamilTtsInstalled;
    await fallbackTts.initialize(languageCode);
  }

  @override
  Future<void> speak(
    String text, {
    double rate = 0.5,
    bool interrupt = false,
  }) async {
    await bridge.requestAudioFocus(urgent: interrupt);
    if (_sherpaPackAvailable) {
      final bool handled = await bridge.synthesizeOfflineTts(
        text: text,
        localeId: _localeId,
        speed: rate <= 0.0 ? 1.0 : (rate * 2.0).clamp(0.7, 1.5),
      );
      if (handled) return;
    }
    await fallbackTts.speak(text, rate: rate, interrupt: interrupt);
  }

  @override
  Future<void> stop() async {
    await fallbackTts.stop();
    await bridge.abandonAudioFocus();
  }

  @override
  Future<void> dispose() async {
    await bridge.abandonAudioFocus();
    await fallbackTts.dispose();
  }
}
