import 'package:contracts/contracts.dart';

class VizhiConstants {
  static const String appName = 'VIZHI';
  static const String deviceChannelName = 'com.vizhi.app/device';
  static const String customModelId = 'vizhi_blind_custom';
  static const String customModelAsset = 'assets/models/vizhi_blind_custom.tflite';

  static const List<ModelMetadata> bundledModels = <ModelMetadata>[
    ModelMetadata(
      id: customModelId,
      version: '1.0.0',
      task: 'detect',
      assetPath: customModelAsset,
      sha256: '9b190b14a157adf3c727843e7001f2d0700ca3e831cb6d6f935fe83cf90054df',
      license: 'AGPL-3.0 (Ultralytics YOLO26n — see models/licenses/MODEL_LICENSES.md)',
      approxMemoryMb: 120,
      platform: 'android',
      languages: <String>['en', 'ta'],
    ),
  ];
}
