import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:localization/localization.dart';
import 'native_platform_bridge.dart';

class HybridOcrResult {
  final String text;
  final String engineUsed;
  final bool tamilSupported;

  const HybridOcrResult({
    required this.text,
    required this.engineUsed,
    required this.tamilSupported,
  });
}

class HybridOcrService {
  final NativePlatformBridge bridge;
  final TextRecognizer _mlKitLatin =
      TextRecognizer(script: TextRecognitionScript.latin);

  HybridOcrService({required this.bridge});

  Future<HybridOcrResult> recognizeImage({
    required String imagePath,
    required VizhiLanguage language,
    bool preferTamil = false,
  }) async {
    if (language == VizhiLanguage.tamil || preferTamil) {
      final String? tessText = await bridge.recognizeTextTesseract(
        imagePath: imagePath,
        languageCode: 'tam+eng',
      );
      if (tessText != null && tessText.trim().isNotEmpty) {
        return HybridOcrResult(
          text: tessText.trim(),
          engineUsed: 'Tesseract Offline (tam+eng)',
          tamilSupported: true,
        );
      }
    }

    final InputImage input = InputImage.fromFilePath(imagePath);
    final RecognizedText recognized = await _mlKitLatin.processImage(input);
    return HybridOcrResult(
      text: recognized.text.trim(),
      engineUsed: 'ML Kit Offline (Latin/English only)',
      tamilSupported: false,
    );
  }

  Future<void> dispose() async {
    await _mlKitLatin.close();
  }
}