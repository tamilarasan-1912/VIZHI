import 'dart:async';
import 'package:contracts/contracts.dart';
import 'package:sensors_plus/sensors_plus.dart';
import 'native_platform_bridge.dart';

/// Implements SensorService (Gyroscope + Accelerometer + missing-sensor reporting).
class DeviceSensorService implements SensorService {
  final NativePlatformBridge _bridge;
  final StreamController<SensorReading> _ctrl =
      StreamController<SensorReading>.broadcast();

  StreamSubscription<GyroscopeEvent>? _gyroSub;
  StreamSubscription<AccelerometerEvent>? _accelSub;

  DeviceSensorService(this._bridge);

  @override
  Future<DeviceCapabilities> getCapabilities() => _bridge.getDeviceCapabilities();

  @override
  Stream<SensorReading> get readings => _ctrl.stream;

  @override
  Future<void> start() async {
    final DeviceCapabilities caps = await getCapabilities();
    if (caps.hasGyroscope) {
      _gyroSub = gyroscopeEventStream().listen((GyroscopeEvent e) {
        if (!_ctrl.isClosed) {
          _ctrl.add(SensorReading(
            type: 'gyroscope',
            values: <double>[e.x, e.y, e.z],
            timestampMs: DateTime.now().millisecondsSinceEpoch,
            available: true,
            accuracy: 'normal',
          ));
        }
      }, onError: (_) {});
    } else if (!_ctrl.isClosed) {
      _ctrl.add(SensorReading(
        type: 'gyroscope',
        values: const <double>[],
        timestampMs: DateTime.now().millisecondsSinceEpoch,
        available: false,
        accuracy: 'unavailable',
      ));
    }

    if (caps.hasAccelerometer) {
      _accelSub = accelerometerEventStream().listen((AccelerometerEvent e) {
        if (!_ctrl.isClosed) {
          _ctrl.add(SensorReading(
            type: 'accelerometer',
            values: <double>[e.x, e.y, e.z],
            timestampMs: DateTime.now().millisecondsSinceEpoch,
            available: true,
            accuracy: 'normal',
          ));
        }
      }, onError: (_) {});
    } else if (!_ctrl.isClosed) {
      _ctrl.add(SensorReading(
        type: 'accelerometer',
        values: const <double>[],
        timestampMs: DateTime.now().millisecondsSinceEpoch,
        available: false,
        accuracy: 'unavailable',
      ));
    }
  }

  @override
  Future<void> stop() async {
    await _gyroSub?.cancel();
    await _accelSub?.cancel();
    _gyroSub = null;
    _accelSub = null;
  }

  @override
  Future<void> dispose() async {
    await stop();
    await _ctrl.close();
  }
}

/// Implements CameraService metadata stream for bounded native frame handles.
class DeviceCameraService implements CameraService {
  final StreamController<CameraFrame> _framesCtrl =
      StreamController<CameraFrame>.broadcast();
  bool _running = false;
  int _cameraIndex = 0;

  bool get isRunning => _running;
  int get cameraIndex => _cameraIndex;

  @override
  Stream<CameraFrame> get frames => _framesCtrl.stream;

  @override
  Future<void> initialize() async {}

  @override
  Future<void> start() async {
    _running = true;
  }

  @override
  Future<void> stop() async {
    _running = false;
  }

  @override
  Future<void> switchCamera() async {
    _cameraIndex = _cameraIndex == 0 ? 1 : 0;
  }

  void notifyNativeFrame(CameraFrame frame) {
    if (_running && !_framesCtrl.isClosed) {
      _framesCtrl.add(frame);
    }
  }

  @override
  Future<void> dispose() async {
    _running = false;
    await _framesCtrl.close();
  }
}

/// Implements ObjectDetectionService lifecycle tracking for bundled LiteRT/CoreML models.
class YoloObjectDetectionService implements ObjectDetectionService {
  ModelMetadata? _loadedModel;

  ModelMetadata? get loadedModel => _loadedModel;

  @override
  Future<void> loadModel(ModelMetadata model) async {
    _loadedModel = model;
  }

  @override
  Future<List<Detection>> detect(CameraFrame frame) async {
    // Live frame detection is executed natively inside YOLOView (zero raw buffer copy).
    return const <Detection>[];
  }

  @override
  Future<void> unloadModel() async {
    _loadedModel = null;
  }

  @override
  Future<void> dispose() async {
    await unloadModel();
  }
}
