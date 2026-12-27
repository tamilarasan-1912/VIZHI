import 'package:contracts/contracts.dart';
import 'package:flutter/services.dart';
import '../../core/constants.dart';

typedef CurrencyResult = Map<String, dynamic>;
typedef DoubleList = List<double>;
typedef IntList = List<int>;

class InstalledModelsStatus {
  final bool detectorBundled;
  final bool multiClassDetectorInstalled;
  final bool depthModelInstalled;
  final bool currencyModelInstalled;
  final bool segmentationModelInstalled;
  final bool sherpaTamilSttInstalled;
  final bool sherpaTamilTtsInstalled;
  final bool tesseractTamilInstalled;

  const InstalledModelsStatus({
    this.detectorBundled = true,
    this.multiClassDetectorInstalled = false,
    this.depthModelInstalled = false,
    this.currencyModelInstalled = false,
    this.segmentationModelInstalled = false,
    this.sherpaTamilSttInstalled = false,
    this.sherpaTamilTtsInstalled = false,
    this.tesseractTamilInstalled = false,
  });

  factory InstalledModelsStatus.fromMap(Map<Object?, Object?>? map) {
    if (map == null) return const InstalledModelsStatus();
    return InstalledModelsStatus(
      detectorBundled: (map['detectorBundled'] as bool?) ?? true,
      multiClassDetectorInstalled:
          (map['multiClassDetectorInstalled'] as bool?) ?? false,
      depthModelInstalled: (map['depthModelInstalled'] as bool?) ?? false,
      currencyModelInstalled: (map['currencyModelInstalled'] as bool?) ?? false,
      segmentationModelInstalled:
          (map['segmentationModelInstalled'] as bool?) ?? false,
      sherpaTamilSttInstalled:
          (map['sherpaTamilSttInstalled'] as bool?) ?? false,
      sherpaTamilTtsInstalled:
          (map['sherpaTamilTtsInstalled'] as bool?) ?? false,
      tesseractTamilInstalled:
          (map['tesseractTamilInstalled'] as bool?) ?? false,
    );
  }
}

class NativePlatformBridge {
  static const MethodChannel _channel = MethodChannel(
    VizhiConstants.deviceChannelName,
  );
  static const EventChannel _sensorChannel = EventChannel(
    'com.vizhi.app/sensors',
  );

  Stream<SensorReading> get nativeSensorStream {
    return _sensorChannel.receiveBroadcastStream().map((dynamic event) {
      if (event is Map) {
        final List<dynamic> rawVals =
            (event['values'] as List<dynamic>?) ?? <dynamic>[];
        return SensorReading(
          type: (event['type'] as String?) ?? 'unknown',
          values: rawVals.map((dynamic e) => (e as num).toDouble()).toList(),
          timestampMs: (event['timestampMs'] as int?) ??
              DateTime.now().millisecondsSinceEpoch,
          available: (event['available'] as bool?) ?? true,
          accuracy: (event['accuracy'] as String?) ?? 'medium',
        );
      }
      return SensorReading(
        type: 'unknown',
        values: const <double>[],
        timestampMs: DateTime.now().millisecondsSinceEpoch,
        available: false,
        accuracy: 'unknown',
      );
    });
  }

  Future<DeviceCapabilities> getDeviceCapabilities() async {
    try {
      final dynamic res = await _channel.invokeMethod('getCapabilities');
      if (res is Map) {
        return DeviceCapabilities(
          availableMemoryMb: (res['availableMemoryMb'] as int?) ?? 0,
          totalMemoryMb: (res['totalMemoryMb'] as int?) ?? 0,
          thermalStatus: (res['thermalStatus'] as int?) ?? 0,
          hasGyroscope: (res['hasGyroscope'] as bool?) ?? false,
          hasAccelerometer: (res['hasAccelerometer'] as bool?) ?? false,
          hasVibrator: (res['hasVibrator'] as bool?) ?? false,
          hasBackCamera: (res['hasBackCamera'] as bool?) ?? true,
          onDeviceSpeechAvailable:
              (res['onDeviceSpeechAvailable'] as bool?) ?? false,
        );
      }
    } catch (_) {}
    return const DeviceCapabilities(
      availableMemoryMb: 2048,
      totalMemoryMb: 6144,
      thermalStatus: 0,
      hasGyroscope: false,
      hasAccelerometer: false,
      hasVibrator: true,
      hasBackCamera: true,
      onDeviceSpeechAvailable: false,
    );
  }

  Future<InstalledModelsStatus> checkInstalledModels() async {
    try {
      final dynamic res = await _channel.invokeMethod('checkInstalledModels');
      if (res is Map) {
        return InstalledModelsStatus.fromMap(res.cast<Object?, Object?>());
      }
    } catch (_) {}
    return const InstalledModelsStatus();
  }

  Future<void> triggerHaptic(HapticCue cue) async {
    if (cue == HapticCue.none) return;
    final String pattern = switch (cue) {
      HapticCue.urgentDoubleBurst => 'urgent',
      HapticCue.dropOffWarning => 'dropoff',
      HapticCue.softPulse => 'soft',
      HapticCue.none => 'soft',
    };
    try {
      await _channel.invokeMethod<void>('triggerHaptic', <String, String>{
        'pattern': pattern,
      });
    } catch (_) {
      if (cue == HapticCue.urgentDoubleBurst ||
          cue == HapticCue.dropOffWarning) {
        await HapticFeedback.heavyImpact();
      } else {
        await HapticFeedback.mediumImpact();
      }
    }
  }

  Future<void> requestAudioFocus({required bool urgent}) async {
    try {
      await _channel.invokeMethod<void>('requestAudioFocus', <String, bool>{
        'urgent': urgent,
      });
    } catch (_) {}
  }

  Future<void> abandonAudioFocus() async {
    try {
      await _channel.invokeMethod<void>('abandonAudioFocus');
    } catch (_) {}
  }

  Future<bool> setTorch(bool enabled) async {
    try {
      final bool? ok = await _channel.invokeMethod<bool>(
        'setTorch',
        <String, bool>{'enabled': enabled},
      );
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<CurrencyResult?> classifyCurrencyFromPath(String imagePath) async {
    try {
      final dynamic res = await _channel.invokeMethod(
        'classifyCurrencyFromPath',
        <String, String>{'imagePath': imagePath},
      );
      if (res is! Map) return null;
      return <String, dynamic>{
        'label': (res['label'] as String?) ?? 'unknown_or_unclear',
        'denomination': (res['denomination'] as int?) ?? 0,
        'confidence': (res['confidence'] as num?)?.toDouble() ?? 0.0,
      };
    } catch (_) {
      return null;
    }
  }

  Future<String?> recognizeTextTesseract({
    required String imagePath,
    required String languageCode,
  }) async {
    try {
      return await _channel.invokeMethod<String>(
        'recognizeTextTesseract',
        <String, String>{
          'imagePath': imagePath,
          'language': languageCode,
        },
      );
    } catch (_) {
      return null;
    }
  }

  Future<DoubleList?> runDepthFromBytes(Uint8List jpegBytes) async {
    try {
      final dynamic res = await _channel.invokeMethod(
        'runDepthFromBytes',
        <String, Object>{'jpegBytes': jpegBytes},
      );
      if (res is! List) return null;
      return res.map((dynamic e) => (e as num).toDouble()).toList();
    } catch (_) {
      return null;
    }
  }

  Future<DoubleList?> runDepthInference({required String frameHandle}) async {
    try {
      final dynamic res = await _channel.invokeMethod(
        'runDepthInference',
        <String, String>{'frameHandle': frameHandle},
      );
      if (res is! List) return null;
      return res.map((dynamic e) => (e as num).toDouble()).toList();
    } catch (_) {
      return null;
    }
  }

  Future<IntList?> runSegmentationInference({required String frameHandle}) async {
    try {
      final dynamic res = await _channel.invokeMethod(
        'runSegmentationInference',
        <String, String>{'frameHandle': frameHandle},
      );
      if (res is! List) return null;
      return res.map((dynamic e) => (e as num).toInt()).toList();
    } catch (_) {
      return null;
    }
  }

  Future<bool> synthesizeOfflineTts({
    required String text,
    required String localeId,
    required double speed,
  }) async {
    try {
      final bool? ok = await _channel.invokeMethod<bool>(
        'synthesizeOfflineTts',
        <String, Object>{
          'text': text,
          'localeId': localeId,
          'speed': speed,
        },
      );
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }
}