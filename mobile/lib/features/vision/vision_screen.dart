import 'dart:io';
import 'dart:async';
import 'package:adaptive_scheduler/adaptive_scheduler.dart';
import 'package:contracts/contracts.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:localization/localization.dart';
import 'package:model_registry/model_registry.dart';
import 'package:perception/perception.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:ultralytics_yolo/ultralytics_yolo.dart';
import '../../core/constants.dart';
import '../../data/services/device_sensor_and_camera_services.dart';
import '../../data/services/device_speech_services.dart';
import '../../data/services/native_platform_bridge.dart';
import '../../data/vizhi_sqlite_store.dart';
import '../../domain/assistance_orchestrator.dart';
import '../../domain/spoken_digit_parser.dart';
import '../../domain/companion_guide_controller.dart';
import '../bus/bus_screen.dart';
import '../currency/currency_screen.dart';
import '../ocr/ocr_screen.dart';

class VisionScreen extends StatefulWidget {
  final VizhiLanguage language;
  final double speechRate;
  final bool hapticsEnabled;
  final AssistanceOrchestrator? sharedOrchestrator;

  const VisionScreen({
    super.key,
    required this.language,
    required this.speechRate,
    required this.hapticsEnabled,
    this.sharedOrchestrator,
  });

  @override
  State<VisionScreen> createState() => _VisionScreenState();
}

class _VisionScreenState extends State<VisionScreen> with WidgetsBindingObserver {
  final DeviceSpeechSynthesisService _tts = DeviceSpeechSynthesisService();
  final DeviceSpeechRecognitionService _stt =
      DeviceSpeechRecognitionService.instance;
  final NativePlatformBridge _bridge = NativePlatformBridge();
  final VizhiSqliteStore _store = VizhiSqliteStore();
  final LocalModelRegistry _registry =
      const LocalModelRegistry(VizhiConstants.bundledModels);
  final YOLOViewController _yoloController = YOLOViewController();
  final DeviceCameraService _cameraService = DeviceCameraService();
  final YoloObjectDetectionService _detectorService =
      YoloObjectDetectionService();

  late final DeviceSensorService _sensorService;
  late final AssistanceOrchestrator _orchestrator;
  final SceneMotionTracker _brain2Tracker = SceneMotionTracker();
  final CompanionGuideController _brain2Controller = CompanionGuideController();

  StreamSubscription<SensorReading>? _sensorSub;
  StreamSubscription<SpeechTranscript>? _transcriptSub;
  StreamSubscription<bool>? _listenStateSub;
  Timer? _capabilityTimer;
  Timer? _stallWatchdog;
  Timer? _depthTimer;
  final DepthSegmentationFusion _depthFusion = DepthSegmentationFusion();
  DepthGridEstimate? _latestDepth;
  bool _depthRunning = false;
  bool _depthActive = false;
  bool _torchOn = false;
  bool _btAudioConnected = false;
  Timer? _adaptiveVolTimer;
  StreamSubscription<dynamic>? _hwTriggerSub;
  static const EventChannel _hwTriggerChannel = EventChannel('com.vizhi.app/hw_trigger');
  static const MethodChannel _metaDeviceChannel = MethodChannel('com.vizhi.app/device');
  int _dropoffStreak = 0;
  int _overheadStreak = 0;
  int _lastOverheadAlertMs = 0;

  String _modelPath = VizhiConstants.customModelAsset;
  String _modelBadge = '';
  String _guidanceText = '';
  List<String> _labels = <String>[];
  bool _ready = false;
  bool _cameraPermitted = false;
  bool _paused = false;
  bool _listening = false;
  bool _gyroAvailable = false;
  bool _accelAvailable = false;
  int _lastFrameArrivalMs = 0;
  int _lastCallbackEndMs = 0;
  DeviceProfile _profile = DeviceProfile.balanced;

  VizhiStrings get _str => VizhiStrings(widget.language);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _sensorService = DeviceSensorService(_bridge);
    _orchestrator = widget.sharedOrchestrator ??
        AssistanceOrchestrator(language: widget.language);
    _orchestrator.language = widget.language;
    _guidanceText = _str.safetyDisclaimer;
    _bootstrap();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _paused = true;
      _tts.stop();
      _brain2Controller.dispose();
    _stt.stopListening();
    } else if (state == AppLifecycleState.resumed) {
      _paused = false;
      _lastFrameArrivalMs = DateTime.now().millisecondsSinceEpoch;
    }
  }

  Future<void> _bootstrap() async {
    await _tts.initialize(widget.language.locale);

    // 1. Explicit camera permission check with spoken feedback
    final PermissionStatus camStatus = await Permission.camera.request();
    if (!camStatus.isGranted) {
      if (!mounted) return;
      setState(() {
        _cameraPermitted = false;
        _ready = true;
        _guidanceText = _str.cameraPermissionDenied;
      });
      await _tts.speak(_str.cameraPermissionDenied, rate: widget.speechRate);
      return;
    }
    _cameraPermitted = true;

    // 2. Measure real device capabilities + start periodic re-check
    await _refreshCapabilities();
    _capabilityTimer = Timer.periodic(
      const Duration(seconds: 10),
      (_) => _refreshCapabilities(),
    );

    // 3. Verify bundled model SHA-256 (zero runtime downloads)
    try {
      final ByteData data = await rootBundle.load(VizhiConstants.customModelAsset);
      final bool verified = await _registry.verifyModelIntegrity(
        VizhiConstants.customModelId,
        data.buffer.asUint8List(),
      );
      if (verified) {
        final ModelMetadata meta = _registry.findModel(VizhiConstants.customModelId)!;
        await _detectorService.loadModel(meta);
        _modelPath = VizhiConstants.customModelAsset;
        _modelBadge = 'VIZHI Custom (SHA-256 OK)';
      } else {
        _modelBadge = 'Model checksum mismatch';
      }
    } catch (_) {
      _modelBadge = 'Bundled model unavailable';
    }

    // 4. Start Gyroscope + Accelerometer with honest missing-sensor reporting
    await _sensorService.start();
    _sensorSub = _sensorService.readings.listen((SensorReading r) {
      if (r.type == 'gyroscope') {
        _gyroAvailable = r.available;
        if (r.available && r.values.length >= 3) {
          if (r.values[1].abs() > 1.1 || r.values[2].abs() > 1.1) {
            _orchestrator.notifyUserMovedOrTurned();
          }
        }
      } else if (r.type == 'accelerometer') {
        _accelAvailable = r.available;
        if (r.available && r.values.length >= 3) {
          final double mag = r.values[0].abs() + r.values[1].abs() + r.values[2].abs();
          if (mag > 22.0) {
            _orchestrator.notifyUserMovedOrTurned();
          }
        }
      }
    });

    // 5. Subscribe to singleton-safe speech streams
    _listenStateSub = _stt.listeningState.listen((bool active) {
      if (mounted) setState(() => _listening = active);
    });
    _transcriptSub = _stt.results.listen(_handleTranscript);
    try {
      _hwTriggerSub = _hwTriggerChannel.receiveBroadcastStream().listen((_) {
        if (mounted && ModalRoute.of(context)?.isCurrent == true && !_listening) {
          HapticFeedback.heavyImpact();
          _startVoiceCommand();
        }
      }, onError: (_) {});
    } catch (_) {}

    // 6. Start camera service + 3-second stall watchdog
    await _cameraService.start();
    _lastFrameArrivalMs = DateTime.now().millisecondsSinceEpoch;
    _stallWatchdog = Timer.periodic(const Duration(seconds: 2), (_) {
      if (!mounted || _paused || !_cameraPermitted) return;
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
      if ((nowMs - _lastFrameArrivalMs) > 5500) {
        final OrchestratedGuidance stall = _orchestrator.buildStallGuidance(nowMs);
        setState(() => _guidanceText = stall.spokenText);
        if (stall.shouldSpeakNow) {
          if (widget.hapticsEnabled) {
            _bridge.triggerHaptic(stall.evaluation.haptic);
          }
          _tts.speak(stall.spokenText, rate: widget.speechRate, interrupt: true);
        }
      }
    });

    _depthTimer = Timer.periodic(const Duration(milliseconds: 1400), (_) => _pollDepth());
    _adaptiveVolTimer = Timer.periodic(const Duration(seconds: 8), (_) => _syncAdaptiveVolume());
    _syncAdaptiveVolume();
    if (!mounted) return;
    setState(() => _ready = true);
    await _tts.speak(
      '${_str.cameraActiveSpoken} ${_str.safetyDisclaimer}',
      rate: widget.speechRate,
    );
  }

  Future<void> _refreshCapabilities() async {
    final DeviceCapabilities caps = await _bridge.getDeviceCapabilities();
    _orchestrator.updateCapabilities(caps);
    final DeviceProfile nextProfile = _orchestrator.scheduler.currentProfile;
    final int? p50 = _orchestrator.diagnostics.p50Ms;
    final int? p95 = _orchestrator.diagnostics.p95Ms;
    if (p50 != null && p95 != null) {
      await _store.logDiagnosticSample(
        p50Ms: p50,
        p95Ms: p95,
        profile: nextProfile.name,
      );
    }
    if (!mounted) return;
    setState(() {
      _profile = nextProfile;
      _gyroAvailable = caps.hasGyroscope;
      _accelAvailable = caps.hasAccelerometer;
    });
  }

  Future<void> _syncAdaptiveVolume() async {
    if (!mounted || _paused || _listening) return;
    try {
      final dynamic raw = await _metaDeviceChannel.invokeMethod('applyAdaptiveVolume');
      if (raw is Map && mounted) {
        final bool bt = raw['bluetoothConnected'] == true;
        if (bt != _btAudioConnected) {
          setState(() => _btAudioConnected = bt);
          if (bt) {
            final bool isTa = widget.language.locale.startsWith('ta');
            await _tts.speak(
              isTa ? '\u0BAA\u0BC1\u0BB3\u0BC2\u0B9F\u0BC2\u0BA4\u0BCD \u0B86\u0B9F\u0BBF\u0BAF\u0BCB \u0B87\u0BA3\u0BC8\u0B95\u0BCD\u0B95\u0BAA\u0BCD\u0BAA\u0B9F\u0BCD\u0B9F\u0BA4\u0BC1.' : 'Bluetooth open-ear audio connected.',
              rate: widget.speechRate,
            );
          }
        }
      }
    } catch (_) {}
  }

  Future<void> _pollDepth() async {
    if (!mounted || _paused || !_cameraPermitted || _depthRunning) return;
    _depthRunning = true;
    try {
      final Uint8List? jpeg = await _yoloController.captureFrame();
      if (jpeg == null || jpeg.isEmpty) return;
      final List<double>? grid = await _bridge.runDepthFromBytes(jpeg);
      if (grid == null || grid.length < 1024) return;
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
      final DepthGridEstimate est = _depthFusion.processDepthMap(
        rawInverseDepth: grid,
        width: 32,
        height: 32,
        timestampMs: nowMs,
      );
      // Fix #3: Require 2 consecutive depth frames to suppress shadow false warnings
      _dropoffStreak = est.dropOffDetected ? (_dropoffStreak + 1) : 0;
      final bool confirmedDropOff = _dropoffStreak >= 2;

      // Fix #1 (Geometry): Upper-center 32x32 MiDaS band for overhead hazards (>1.4m)
      double upperSum = 0.0, midSum = 0.0;
      int upperCnt = 0, midCnt = 0;
      for (int r = 2; r <= 9; r++) {
        for (int c = 10; c <= 21; c++) { upperSum += grid[r * 32 + c]; upperCnt++; }
      }
      for (int r = 12; r <= 19; r++) {
        for (int c = 6; c <= 25; c++) { midSum += grid[r * 32 + c]; midCnt++; }
      }
      final double upperMean = upperCnt > 0 ? upperSum / upperCnt : 0.0;
      final double midMean = midCnt > 0 ? midSum / midCnt : 0.0;
      final bool overheadNear = upperMean > 0.55 && midMean > 0.05 && upperMean > (midMean * 1.45);
      _overheadStreak = overheadNear ? (_overheadStreak + 1) : 0;
      if (_overheadStreak >= 2 && (nowMs - _lastOverheadAlertMs) > 4000 && mounted) {
        _lastOverheadAlertMs = nowMs;
        HapticFeedback.heavyImpact();
        final String ohMsg = widget.language.locale.startsWith('ta')
            ? '\u0B8E\u0B9A\u0BCD\u0B9A\u0BB0\u0BBF\u0B95\u0BCD\u0B95\u0BC8, \u0BA4\u0BB2\u0BC8 \u0B89\u0BAF\u0BB0\u0BA4\u0BCD\u0BA4\u0BBF\u0BB2\u0BCD \u0BA4\u0B9F\u0BC8 \u0B89\u0BB3\u0BCD\u0BB3\u0BA4\u0BC1.'
            : 'Caution, overhead obstacle at head height.';
        setState(() => _guidanceText = ohMsg);
        _tts.speak(ohMsg, rate: widget.speechRate, interrupt: true);
      }

      if (!mounted) return;
      setState(() {
        _latestDepth = confirmedDropOff || !est.dropOffDetected ? est : _latestDepth;
        _depthActive = true;
      });
    } catch (_) {
      // Keep YOLO obstacle detection unaffected if a depth frame capture skips.
    } finally {
      _depthRunning = false;
    }
  }

  void _onYoloResults(List<YOLOResult> results) {
    if (!mounted || _paused) return;
    final int arrivalMs = DateTime.now().millisecondsSinceEpoch;
    final int? deltaMs =
        _lastCallbackEndMs > 0 ? (arrivalMs - _lastCallbackEndMs) : null;
    _lastFrameArrivalMs = arrivalMs;

    _cameraService.notifyNativeFrame(CameraFrame(
      width: 640,
      height: 640,
      rotationDegrees: 0,
      timestampMs: arrivalMs,
      opaqueNativeHandle: 'native_yolo_$arrivalMs',
    ));

    final List<Detection> dets = <Detection>[];
    for (final YOLOResult r in results) {
      if (r.confidence < 0.50) continue;
      if (RegExp(r'^class\s*\d+$', caseSensitive: false).hasMatch(r.className.trim())) continue;
      final Rect b = r.normalizedBox;
      dets.add(Detection(
        classId: r.classIndex,
        label: r.className,
        confidence: r.confidence,
        box: BoundingBox(
          left: b.left.clamp(0.0, 1.0),
          top: b.top.clamp(0.0, 1.0),
          right: b.right.clamp(0.0, 1.0),
          bottom: b.bottom.clamp(0.0, 1.0),
        ),
        trackId: 0,
        timestampMs: arrivalMs,
      ));
    }
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    _brain2Tracker.update(dets, arrivalMs);
    final OrchestratedGuidance? guidance = _orchestrator.processDetections(
      dets,
      frameTimestampMs: arrivalMs,
      nowMs: nowMs,
      inferenceMs: deltaMs,
      depthEstimate: (_latestDepth != null && (nowMs - _latestDepth!.timestampMs) < 2000) ? _latestDepth : null,
    );
    _lastCallbackEndMs = DateTime.now().millisecondsSinceEpoch;
    if (guidance == null) return;

    final List<String> chipLabels = guidance.observation.detections
        .take(5)
        .map((Detection d) =>
            '${_str.translateLabel(d.label)} ${(d.confidence * 100).round()}%')
        .toList();

    setState(() {
      _labels = chipLabels;
      _guidanceText = guidance.spokenText;
    });

    // Phase 1 Bug 1 Fix: P0 urgent hazards ALWAYS interrupt even while listening!
    final bool isP0 = guidance.evaluation.severity == HazardSeverity.p0Immediate;
    if (_listening && !isP0) return;

    if (guidance.shouldSpeakNow) {
      if (isP0 && _listening) {
        _brain2Controller.dispose();
    _stt.stopListening();
      }
      if (widget.hapticsEnabled && guidance.evaluation.haptic != HapticCue.none) {
        _bridge.triggerHaptic(guidance.evaluation.haptic);
      }
      _tts.speak(
        guidance.spokenText,
        rate: widget.speechRate,
        interrupt: guidance.evaluation.interruptSpeech,
      );
    }
  }

  Future<void> _toggleBrain2Guide({bool? enable}) async {
    final bool target = enable ?? !_brain2Controller.active;
    final bool isTa = widget.language.locale.startsWith('ta');
    if (target) {
      await _brain2Controller.reset();
      _brain2Controller.startLoop(onProactiveTick: () => _askBrain2WithFrame('', proactive: true));
      if (mounted) setState(() {});
      final String msg = isTa
          ? '\u0BA8\u0BC7\u0BB0\u0B9F\u0BBF \u0BB5\u0BB4\u0BBF\u0B95\u0BBE\u0B9F\u0BCD\u0B9F\u0BBF \u0BA4\u0BCA\u0B9F\u0B99\u0BCD\u0B95\u0BBF\u0BAF\u0BA4\u0BC1. \u0BA8\u0BBE\u0BA9\u0BCD \u0B89\u0B99\u0BCD\u0B95\u0BB3\u0BC1\u0B9F\u0BA9\u0BCD \u0B87\u0BB0\u0BC1\u0B95\u0BCD\u0B95\u0BBF\u0BB1\u0BC7\u0BA9\u0BCD.'
          : 'Live human guide is on. I am watching ahead with you—ask me anything anytime.';
      if (mounted) setState(() => _guidanceText = msg);
      await _tts.speak(msg, rate: widget.speechRate, interrupt: true);
      await _askBrain2WithFrame('Give me a quick friendly starting orientation of what is ahead.', proactive: false);
    } else {
      _brain2Controller.stopLoop();
      if (mounted) setState(() {});
      final String msg = isTa
          ? '\u0BA8\u0BC7\u0BB0\u0B9F\u0BBF \u0BB5\u0BB4\u0BBF\u0B95\u0BBE\u0B9F\u0BCD\u0B9F\u0BBF \u0BA8\u0BBF\u0BB1\u0BC1\u0BA4\u0BCD\u0BA4\u0BAA\u0BCD\u0BAA\u0B9F\u0BCD\u0B9F\u0BA4\u0BC1.'
          : 'Live human guide paused.';
      if (mounted) setState(() => _guidanceText = msg);
      await _tts.speak(msg, rate: widget.speechRate, interrupt: true);
    }
  }

  Future<void> _askBrain2WithFrame(String userMessage, {required bool proactive}) async {
    if (!mounted || _paused || _listening) return;
    final bool isTa = widget.language.locale.startsWith('ta');
    final String motionSummary = _brain2Tracker.buildMotionSummary();
    try {
      final Uint8List? frame = await _yoloController.captureFrame();
      if (frame == null || frame.isEmpty) return;
      final Map<String, dynamic> res = await _brain2Controller.queryBrain2(
        imageBytes: frame,
        userMessage: userMessage,
        motionSummary: motionSummary,
        languageCode: widget.language.locale,
        isProactiveTick: proactive,
      );
      if (!mounted || _paused) return;
      if (res['ok'] == true) {
        if (res['silent'] == true) return;
        final String reply = (res['reply'] ?? '').toString().trim();
        if (reply.isNotEmpty) {
          setState(() => _guidanceText = reply);
          await _tts.speak(reply, rate: widget.speechRate, interrupt: !proactive);
        }
      } else if (!proactive) {
        final String reason = (res['reason'] ?? '').toString();
        final String fallback = _brain2Tracker.buildOfflineHumanFallback(isTa);
        final String spoken = reason == 'no_key'
            ? (isTa
                ? '\u0B86\u0BA9\u0BCD\u0BB2\u0BC8\u0BA9\u0BCD AI \u0B95\u0BC0 \u0B87\u0BB2\u0BCD\u0BB2\u0BC8. \u0B86\u0B83\u0BAA\u0BCD\u0BB2\u0BC8\u0BA9\u0BCD \u0BA4\u0B95\u0BB5\u0BB2\u0BCD: $fallback'
                : 'No online AI key saved yet. Offline guide: $fallback')
            : fallback;
        setState(() => _guidanceText = spoken);
        await _tts.speak(spoken, rate: widget.speechRate, interrupt: true);
      }
    } catch (_) {}
  }

  Future<void> _speakSceneDescription() async {
    final String summary = _orchestrator.describeCurrentScene();
    setState(() => _guidanceText = summary);
    await _tts.speak(summary, rate: widget.speechRate, interrupt: true);
  }

  Future<void> _startVoiceCommand() async {
    final PermissionStatus mic = await Permission.microphone.request();
    if (!mic.isGranted) {
      await _tts.speak(_str.micPermissionDenied, rate: widget.speechRate);
      return;
    }
    await _tts.stop();
    HapticFeedback.mediumImpact();
    await Future<void>.delayed(const Duration(milliseconds: 220));
    final bool started = await _stt.startListening(
      localeId: widget.language.locale,
    );
    if (!started && mounted) {
      setState(() => _guidanceText = _str.offlineSpeechUnavailable);
      await _tts.speak(_str.offlineSpeechUnavailable, rate: widget.speechRate);
    }
  }

  Future<void> _runInlineLiveOcr() async {
    final bool isTa = widget.language.locale.startsWith('ta');
    final Uint8List? jpeg = await _yoloController.captureFrame();
    if (jpeg == null || jpeg.isEmpty) {
      await _tts.speak(isTa ? '\u0B95\u0BC7\u0BAE\u0BB0\u0BBE \u0BA4\u0BAF\u0BBE\u0BB0\u0BBE\u0B95 \u0B87\u0BB2\u0BCD\u0BB2\u0BC8.' : 'Camera frame not ready.', rate: widget.speechRate, interrupt: true);
      return;
    }
    final File tmp = File('${Directory.systemTemp.path}/vizhi_inline_ocr_${DateTime.now().millisecondsSinceEpoch}.jpg');
    try {
      await tmp.writeAsBytes(jpeg, flush: true);
      final String? text = await _metaDeviceChannel.invokeMethod<String>(
        'recognizeTextTesseract',
        <String, dynamic>{'imagePath': tmp.path, 'language': isTa ? 'tam+eng' : 'eng'},
      );
      final String clean = (text ?? '').trim();
      final String msg = clean.isEmpty
          ? (isTa ? '\u0BA4\u0BC6\u0BB3\u0BBF\u0BB5\u0BBE\u0BA9 \u0B8E\u0BB4\u0BC1\u0BA4\u0BCD\u0BA4\u0BC1 \u0B8E\u0BA4\u0BC1\u0BB5\u0BC1\u0BAE\u0BCD \u0BA4\u0BC6\u0BB0\u0BBF\u0BAF\u0BB5\u0BBF\u0BB2\u0BCD\u0BB2\u0BC8.' : 'No clear text visible. Hold steady and try again.')
          : clean;
      if (mounted) setState(() => _guidanceText = msg);
      await _tts.speak(msg, rate: widget.speechRate, interrupt: true);
    } catch (_) {
      await _tts.speak(isTa ? '\u0B8E\u0BB4\u0BC1\u0BA4\u0BCD\u0BA4\u0BC1 \u0BAA\u0B9F\u0BBF\u0B95\u0BCD\u0B95 \u0BAE\u0BC1\u0B9F\u0BBF\u0BAF\u0BB5\u0BBF\u0BB2\u0BCD\u0BB2\u0BC8.' : 'Could not read text.', rate: widget.speechRate, interrupt: true);
    } finally {
      try { if (await tmp.exists()) await tmp.delete(); } catch (_) {}
    }
  }

  Future<void> _runInlineCurrencyCheck() async {
    final bool isTa = widget.language.locale.startsWith('ta');
    final Uint8List? jpeg = await _yoloController.captureFrame();
    if (jpeg == null || jpeg.isEmpty) return;
    final File tmp = File('${Directory.systemTemp.path}/vizhi_inline_inr_${DateTime.now().millisecondsSinceEpoch}.jpg');
    try {
      await tmp.writeAsBytes(jpeg, flush: true);
      final dynamic rawRes = await _metaDeviceChannel.invokeMethod(
        'classifyCurrencyFromPath',
        <String, dynamic>{'imagePath': tmp.path},
      );
      final Map? res = rawRes is Map ? rawRes : null;
      final int denom = (res?['denomination'] as int?) ?? 0;
      final double conf = (res?['confidence'] as num?)?.toDouble() ?? 0.0;
      final String msg = (denom > 0 && conf >= 0.70)
          ? (isTa ? '$denom \u0BB0\u0BC2\u0BAA\u0BBE\u0BAF\u0BCD \u0BA8\u0BCB\u0B9F\u0BCD\u0B9F\u0BC1 (${(conf * 100).round()}%).' : 'Appears to be a $denom rupee note (${(conf * 100).round()} percent).')
          : (isTa ? '\u0BA8\u0BCB\u0B9F\u0BCD\u0B9F\u0BC1 \u0BA4\u0BC6\u0BB3\u0BBF\u0BB5\u0BBE\u0B95 \u0BA4\u0BC6\u0BB0\u0BBF\u0BAF\u0BB5\u0BBF\u0BB2\u0BCD\u0BB2\u0BC8.' : 'Note unclear. Hold the currency flat in front of the camera.');
      if (mounted) setState(() => _guidanceText = msg);
      await _tts.speak(msg, rate: widget.speechRate, interrupt: true);
    } catch (_) {
    } finally {
      try { if (await tmp.exists()) await tmp.delete(); } catch (_) {}
    }
  }

  Future<void> _showVlmKeyDialog() async {
    final TextEditingController ctrl = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        title: const Text('Optional Online Detailed AI Key'),
        content: TextField(
          controller: ctrl,
          obscureText: true,
          decoration: const InputDecoration(
            hintText: 'Paste Gemini API key (leave empty for offline only)',
          ),
        ),
        actions: <Widget>[
          IconButton(icon: const Icon(Icons.key, size: 20), tooltip: 'Online AI Key', onPressed: _showVlmKeyDialog),
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () async {
              await _metaDeviceChannel.invokeMethod('saveVlmApiKey', <String, dynamic>{'apiKey': ctrl.text.trim()});
              if (ctx.mounted) Navigator.of(ctx).pop();
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  Future<void> _askHybridDetailedVlm(String question) async {
    final bool isTa = widget.language.locale.startsWith('ta');
    final Uint8List? jpeg = await _yoloController.captureFrame();
    if (jpeg == null || jpeg.isEmpty) {
      await _speakDetailedResponse();
      return;
    }
    final File tmp = File('${Directory.systemTemp.path}/vizhi_vlm_${DateTime.now().millisecondsSinceEpoch}.jpg');
    try {
      await tmp.writeAsBytes(jpeg, flush: true);
      final dynamic ans = await _metaDeviceChannel.invokeMethod('askHybridVlm', <String, dynamic>{
        'imagePath': tmp.path,
        'question': question,
        'language': isTa ? 'ta' : 'en',
      });
      if (ans is String && ans.trim().isNotEmpty) {
        final String clean = ans.trim();
        if (mounted) setState(() => _guidanceText = clean);
        await _tts.speak(clean, rate: widget.speechRate, interrupt: true);
        return;
      }
    } catch (_) {
    } finally {
      try { if (await tmp.exists()) await tmp.delete(); } catch (_) {}
    }
    // Seamless offline fallback to local INT8 YOLO + MiDaS description
    await _speakDetailedResponse();
  }

  Future<void> _speakDetailedResponse() async {
    final bool isTa = widget.language.locale.startsWith('ta');
    final String objs = _labels.isEmpty
        ? (isTa ? '\u0BA4\u0BC6\u0BB3\u0BBF\u0BB5\u0BBE\u0BA9 \u0BAA\u0BCA\u0BB0\u0BC1\u0B9F\u0BCD\u0B95\u0BB3\u0BCD \u0B8E\u0BA4\u0BC1\u0BB5\u0BC1\u0BAE\u0BCD \u0B87\u0BB2\u0BCD\u0BB2\u0BC8' : 'no clear obstacles detected')
        : _labels.take(5).join(', ');
    final String depthNote = _latestDepth?.dropOffDetected == true
        ? (isTa ? ' \u0B8E\u0B9A\u0BCD\u0B9A\u0BB0\u0BBF\u0B95\u0BCD\u0B95\u0BC8, \u0BAE\u0BC1\u0BA9\u0BCD\u0BA9\u0BBE\u0BB2\u0BCD \u0BAA\u0B9F\u0BBF \u0B85\u0BB2\u0BCD\u0BB2\u0BA4\u0BC1 \u0BAA\u0BB3\u0BCD\u0BB3\u0BAE\u0BCD \u0B89\u0BB3\u0BCD\u0BB3\u0BA4\u0BC1.' : ' Caution, downward drop-off detected ahead.')
        : (isTa ? ' \u0BA4\u0BB0\u0BC8 \u0BAE\u0B9F\u0BCD\u0B9F\u0BAE\u0BCD \u0B9A\u0BC0\u0BB0\u0BBE\u0B95 \u0B89\u0BB3\u0BCD\u0BB3\u0BA4\u0BC1.' : ' Ground level looks steady.');
    final String msg = isTa
        ? '\u0BAE\u0BC1\u0BA9\u0BCD\u0BA9\u0BBE\u0BB2\u0BCD: $objs.$depthNote'
        : 'In front of you: $objs.$depthNote';
    if (mounted) setState(() => _guidanceText = msg);
    await _tts.speak(msg, rate: widget.speechRate, interrupt: true);
  }

  Future<void> _handleTranscript(SpeechTranscript t) async {
    if (!mounted || t.text.isEmpty) return;
    final String brain2Lower = t.text.toLowerCase();
    if (brain2Lower.contains('stop guide') || brain2Lower.contains('pause guide') || brain2Lower.contains('\u0BB5\u0BB4\u0BBF\u0B95\u0BBE\u0B9F\u0BCD\u0B9F\u0BBF \u0BA8\u0BBF\u0BB1\u0BC1\u0BA4\u0BCD\u0BA4\u0BC1')) {
      await _stt.stopListening();
      await _toggleBrain2Guide(enable: false);
      return;
    }
    if (brain2Lower.contains('live guide') || brain2Lower.contains('guide me') || brain2Lower.contains('companion') || brain2Lower.contains('\u0BB5\u0BB4\u0BBF\u0B95\u0BBE\u0B9F\u0BCD\u0B9F\u0BC1')) {
      await _stt.stopListening();
      await _toggleBrain2Guide(enable: true);
      return;
    }
    final String lower = t.text.toLowerCase();
    final bool isTa = widget.language.locale.startsWith('ta');

    // 0a. Save trusted helper phone number by voice (e.g. "save helper 9876543210")
    if ((lower.contains('save helper') || lower.contains('helper number') || lower.contains('\u0B89\u0BA4\u0BB5\u0BBF \u0B8E\u0BA3\u0BCD')) && (extractIndianPhoneDigits(lower).length >= 10 || t.isFinal)) {
      await _stt.stopListening();
      final String digits = extractIndianPhoneDigits(lower);
      if (digits.length >= 10) {
        await _metaDeviceChannel.invokeMethod('saveHelperNumber', <String, dynamic>{'phone': digits});
        final String spaced = digits.split('').join(' ');
        final String msg = isTa
            ? '\u0B89\u0BA4\u0BB5\u0BBF \u0B8E\u0BA3\u0BCD \u0B9A\u0BC7\u0BAE\u0BBF\u0B95\u0BCD\u0B95\u0BAA\u0BCD\u0BAA\u0B9F\u0BCD\u0B9F\u0BA4\u0BC1: $spaced'
            : 'Trusted helper number saved: $spaced';
        if (mounted) setState(() => _guidanceText = msg);
        await _tts.speak(msg, rate: widget.speechRate, interrupt: true);
      } else {
        await _tts.speak(isTa ? '\u0BAE\u0BC1\u0BB4\u0BC1 \u0BAA\u0BA4\u0BCD\u0BA4\u0BC1 \u0B87\u0BB2\u0B95\u0BCD\u0B95 \u0B8E\u0BA3\u0BCD\u0BA3\u0BC8\u0B9A\u0BCD \u0B9A\u0BCA\u0BB2\u0BCD\u0BB2\u0BC1\u0B99\u0BCD\u0B95\u0BB3\u0BCD.' : 'Please say the full 10 digit phone number.', rate: widget.speechRate, interrupt: true);
      }
      return;
    }

    // 0b. Be My Eyes hands-free volunteer escalation
    if (lower.contains('be my eyes') || lower.contains('volunteer') || lower.contains('\u0BA4\u0BA9\u0BCD\u0BA9\u0BBE\u0BB0\u0BCD\u0BB5\u0BB2\u0BB0\u0BCD')) {
      await _stt.stopListening();
      final dynamic launched = await _metaDeviceChannel.invokeMethod('launchBeMyEyes');
      if (launched == true) {
        await _tts.speak(isTa ? '\u0BAA\u0BBF \u0BAE\u0BC8 \u0B90\u0BB8\u0BCD \u0BA4\u0BBF\u0BB1\u0B95\u0BCD\u0B95\u0BBF\u0BB1\u0BA4\u0BC1.' : 'Opening Be My Eyes.', rate: widget.speechRate, interrupt: true);
      } else {
        final dynamic called = await _metaDeviceChannel.invokeMethod('callHelper', <String, dynamic>{'whatsapp': false});
        final String msg = called == true
            ? (isTa ? '\u0BAA\u0BBF \u0BAE\u0BC8 \u0B90\u0BB8\u0BCD \u0B87\u0BB2\u0BCD\u0BB2\u0BC8. \u0B89\u0B99\u0BCD\u0B95\u0BB3\u0BCD \u0B89\u0BA4\u0BB5\u0BBF\u0BAF\u0BBE\u0BB3\u0BB0\u0BC8 \u0B85\u0BB4\u0BC8\u0B95\u0BCD\u0B95\u0BBF\u0BB1\u0BC7\u0BA9\u0BCD.' : 'Be My Eyes is not installed. Calling your saved helper instead.')
            : (isTa ? '\u0BAA\u0BBF \u0BAE\u0BC8 \u0B90\u0BB8\u0BCD \u0B87\u0BB2\u0BCD\u0BB2\u0BC8. \u0BAE\u0BC1\u0BA4\u0BB2\u0BBF\u0BB2\u0BCD \u0B89\u0BA4\u0BB5\u0BBF \u0B8E\u0BA3\u0BCD\u0BA3\u0BC8 \u0B9A\u0BC7\u0BAE\u0BBF\u0B95\u0BCD\u0B95\u0BB5\u0BC1\u0BAE\u0BCD.' : 'Be My Eyes is not installed. Say save helper followed by a phone number first.');
        await _tts.speak(msg, rate: widget.speechRate, interrupt: true);
      }
      return;
    }

    // 0c. Call Trusted Helper / WhatsApp Helper / SOS
    if (lower.contains('call help') || lower.contains('call helper') || lower.contains('whatsapp helper') || lower.contains('sos') || lower.contains('\u0B89\u0BA4\u0BB5\u0BBF \u0B85\u0BB4\u0BC8')) {
      await _stt.stopListening();
      final bool wa = lower.contains('whatsapp');
      final dynamic ok = await _metaDeviceChannel.invokeMethod('callHelper', <String, dynamic>{'whatsapp': wa});
      final String msg = ok == true
          ? (isTa ? '\u0B89\u0BA4\u0BB5\u0BBF\u0BAF\u0BBE\u0BB3\u0BB0\u0BC8 \u0B85\u0BB4\u0BC8\u0B95\u0BCD\u0B95\u0BBF\u0BB1\u0BC7\u0BA9\u0BCD.' : (wa ? 'Opening WhatsApp for your trusted helper.' : 'Opening dialer for your trusted helper.'))
          : (isTa ? '\u0B89\u0BA4\u0BB5\u0BBF \u0B8E\u0BA3\u0BCD \u0B9A\u0BC7\u0BAE\u0BBF\u0B95\u0BCD\u0B95\u0BAA\u0BCD\u0BAA\u0B9F\u0BB5\u0BBF\u0BB2\u0BCD\u0BB2\u0BC8.' : 'No helper number saved yet. Say save helper followed by a 10 digit number.');
      if (mounted) setState(() => _guidanceText = msg);
      await _tts.speak(msg, rate: widget.speechRate, interrupt: true);
      return;
    }

    // 1. Repeat last guidance from memory
    if (lower.contains('repeat') || lower.contains('again') || lower.contains('\u0BAE\u0BB1\u0BC1\u0BAA\u0B9F\u0BBF\u0BAF\u0BC1\u0BAE\u0BCD')) {
      await _stt.stopListening();
      await _tts.speak(_guidanceText, rate: widget.speechRate, interrupt: true);
      return;
    }

    // 2. Voice flashlight toggle
    if (lower.contains('torch') || lower.contains('flash') || lower.contains('light') || lower.contains('\u0BB5\u0BBF\u0BB3\u0B95\u0BCD\u0B95\u0BC1')) {
      await _stt.stopListening();
      _torchOn = !_torchOn;
      try { await _metaDeviceChannel.invokeMethod<void>('setTorch', <String, dynamic>{'enabled': _torchOn}); } catch (_) {}
      await _tts.speak(_torchOn ? (isTa ? '\u0BB5\u0BBF\u0BB3\u0B95\u0BCD\u0B95\u0BC1 \u0B86\u0BA9\u0BCD.' : 'Flashlight on.') : (isTa ? '\u0BB5\u0BBF\u0BB3\u0B95\u0BCD\u0B95\u0BC1 \u0B86\u0B83\u0BAA\u0BCD.' : 'Flashlight off.'), rate: widget.speechRate, interrupt: true);
      return;
    }

    // 3. Detailed Scene Response (Meta Glasses style)
    if (lower.contains('detail') || lower.contains('around') || lower.contains('what is') || lower.contains('color') || lower.contains('colour') || lower.contains('medicine') || lower.contains('expiry') || lower.contains('explain') || lower.contains('\u0BAE\u0BC1\u0BA9\u0BCD\u0BA9\u0BBE\u0BB2\u0BCD') || lower.contains('\u0BB5\u0BBF\u0BB5\u0BB0\u0BAE\u0BCD') || lower.contains('\u0BA8\u0BBF\u0BB1\u0BAE\u0BCD') || lower.contains('\u0BAE\u0BB0\u0BC1\u0BA8\u0BCD\u0BA4\u0BC1')) {
      await _stt.stopListening();
      await _askHybridDetailedVlm(t.text);
      return;
    }

    // 4. Inline Live-Frame OCR (zero mode switching!)
    if (lower.contains('read') || lower.contains('text') || lower.contains('sign') || lower.contains('board') || lower.contains('\u0BAA\u0B9F\u0BBF') || lower.contains('\u0B8E\u0BB4\u0BC1\u0BA4\u0BCD\u0BA4\u0BC1')) {
      await _stt.stopListening();
      await _runInlineLiveOcr();
      return;
    }

    // 5. Currency: inline single-note check OR full change-counting screen if "change/fare" requested
    if (lower.contains('money') || lower.contains('currency') || lower.contains('note') || lower.contains('rupee') || lower.contains('\u0BAA\u0BA3\u0BAE\u0BCD') || lower.contains('\u0BA8\u0BCB\u0B9F\u0BCD\u0B9F\u0BC1') || lower.contains('\u0BB0\u0BC2\u0BAA\u0BBE\u0BAF\u0BCD')) {
      await _stt.stopListening();
      if (lower.contains('change') || lower.contains('fare') || lower.contains('count') || lower.contains('\u0BAE\u0BC0\u0BA4\u0BBF')) {
        if (mounted) {
          await Navigator.of(context).pushReplacement(MaterialPageRoute<void>(builder: (_) => CurrencyScreen(language: widget.language, speechRate: widget.speechRate)));
        }
      } else {
        await _runInlineCurrencyCheck();
      }
      return;
    }

    // 6. Bus Mode (fixed clean Tamil Unicode)
    if (lower.contains('bus') || lower.contains('\u0BAA\u0BC7\u0BB0\u0BC1\u0BA8\u0BCD\u0BA4\u0BC1')) {
      await _stt.stopListening();
      if (mounted) {
        await Navigator.of(context).pushReplacement(MaterialPageRoute<void>(builder: (_) => BusScreen(language: widget.language, speechRate: widget.speechRate)));
      }
      return;
    }

    final String? intent = _str.parseIntent(t.text);
    if (intent == null) {
      if (_brain2Controller.active && t.isFinal) {
        await _stt.stopListening();
        await _askBrain2WithFrame(t.text, proactive: false);
      }
      return;
    }
    await _stt.stopListening();
    if (!mounted) return;
    if (intent == 'describe') {
      await _speakDetailedResponse();
    } else if (intent == 'ocr') {
      await _runInlineLiveOcr();
    } else if (intent == 'stop') {
      Navigator.of(context).pop();
    }
  }
  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _capabilityTimer?.cancel();
    _stallWatchdog?.cancel();
    _depthTimer?.cancel();
    _adaptiveVolTimer?.cancel();
    _sensorSub?.cancel();
    _transcriptSub?.cancel();
    _listenStateSub?.cancel();
    _hwTriggerSub?.cancel();
    _sensorService.dispose();
    _cameraService.dispose();
    _detectorService.dispose();
    _brain2Controller.dispose();
    _stt.stopListening();
    _tts.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final SchedulerPolicy policy = _orchestrator.scheduler.policy;
    return Scaffold(
      appBar: AppBar(
        title: Text(_str.visionTitle),
        actions: <Widget>[
          IconButton(icon: const Icon(Icons.key, size: 20), tooltip: 'Online AI Key', onPressed: _showVlmKeyDialog),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Center(
              child: Text(
                '${_cameraPermitted ? "CAM ON" : "CAM OFF"} | ${_listening ? "MIC ON" : "MIC OFF"} | ${_profile.name.toUpperCase()}',
                style: const TextStyle(
                  color: Colors.amberAccent,
                  fontWeight: FontWeight.bold,
                  fontSize: 11,
                ),
              ),
            ),
          ),
        ],
      ),
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          HapticFeedback.selectionClick();
          _speakSceneDescription();
        },
        onLongPress: _listening ? null : () {
          HapticFeedback.heavyImpact();
          _startVoiceCommand();
        },
        onVerticalDragEnd: (DragEndDetails d) {
          if ((d.primaryVelocity ?? 0) > 250) {
            HapticFeedback.mediumImpact();
            Navigator.of(context).pop();
          }
        },
        child: Column(
        children: <Widget>[
          Container(
            width: double.infinity,
            color: const Color(0xFF1A1A1A),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Text(
              '$_modelBadge • Gyro: ${_gyroAvailable ? "ON" : "Unavailable"} • Accel: ${_accelAvailable ? "ON" : "Unavailable"} • Depth: ${_depthActive ? (_latestDepth?.dropOffDetected == true ? "DROP-OFF!" : "ON") : "Waiting"} • Audio: ${_btAudioConnected ? "BT" : "Phone"}',
              style: const TextStyle(fontSize: 12, color: Colors.white70),
            ),
          ),
          Expanded(
            child: !_ready
                ? const Center(child: CircularProgressIndicator())
                : !_cameraPermitted
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(20),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Text(
                                _str.cameraPermissionDenied,
                                textAlign: TextAlign.center,
                                style: const TextStyle(fontSize: 18),
                              ),
                              const SizedBox(height: 16),
                              ElevatedButton(
                                onPressed: openAppSettings,
                                child: Text(_str.openAppSettings),
                              ),
                            ],
                          ),
                        ),
                      )
                    : AbsorbPointer(
                        child: YOLOView(
                        modelPath: _modelPath,
                        task: YOLOTask.detect,
                        controller: _yoloController,
                        streamingConfig: YOLOStreamingConfig.custom(
                          includeDetections: true,
                          throttleInterval: Duration(
                            milliseconds: policy.minInferenceIntervalMs,
                          ),
                          maxFPS: policy.maxFps,
                          inferenceFrequency: policy.inferenceFrequency,
                        ),
                        onResult: _onYoloResults,
                        ),
                      ),
          ),
          Container(
            width: double.infinity,
            color: Colors.black,
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Semantics(
                  liveRegion: true,
                  child: Text(
                    _guidanceText,
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                      color: Colors.amberAccent,
                    ),
                  ),
                ),
                if (_labels.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: _labels
                        .map((String l) => Chip(label: Text(l)))
                        .toList(),
                  ),
                ],
                const SizedBox(height: 10),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Semantics(
                        button: true,
                        label: _str.describeScene,
                        child: OutlinedButton(
                          onPressed: _speakSceneDescription,
                          child: Text(_str.describeScene),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Semantics(
                        button: true,
                        label: _str.voiceCommand,
                        child: OutlinedButton(
                          onPressed: _listening ? null : _startVoiceCommand,
                          child: Text(
                            _listening ? _str.listening : _str.voiceCommand,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
      ),
    );
  }
}
