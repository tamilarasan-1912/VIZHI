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

    // 6. Start camera service + 3-second stall watchdog
    await _cameraService.start();
    _lastFrameArrivalMs = DateTime.now().millisecondsSinceEpoch;
    _stallWatchdog = Timer.periodic(const Duration(seconds: 2), (_) {
      if (!mounted || _paused || !_cameraPermitted) return;
      final int nowMs = DateTime.now().millisecondsSinceEpoch;
      if ((nowMs - _lastFrameArrivalMs) > 3500) {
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

    _depthTimer = Timer.periodic(const Duration(milliseconds: 2500), (_) => _pollDepth());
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
      if (!mounted) return;
      setState(() {
        _latestDepth = est;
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
    final OrchestratedGuidance? guidance = _orchestrator.processDetections(
      dets,
      frameTimestampMs: arrivalMs,
      nowMs: nowMs,
      inferenceMs: deltaMs,
      depthEstimate: (_latestDepth != null && (nowMs - _latestDepth!.timestampMs) < 5000) ? _latestDepth : null,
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
    await _tts.speak(_str.micActiveSpoken, rate: widget.speechRate);
    final bool started = await _stt.startListening(
      localeId: widget.language.locale,
    );
    if (!started && mounted) {
      setState(() => _guidanceText = _str.offlineSpeechUnavailable);
      await _tts.speak(_str.offlineSpeechUnavailable, rate: widget.speechRate);
    }
  }

  Future<void> _handleTranscript(SpeechTranscript t) async {
    if (!mounted || t.text.isEmpty) return;
    final String lower = t.text.toLowerCase();
    if (lower.contains('bus') || lower.contains('பேருந்து')) {
      await _stt.stopListening();
      if (mounted) {
        await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => BusScreen(language: widget.language, speechRate: widget.speechRate)));
      }
      return;
    }
    if (lower.contains('money') || lower.contains('currency') || lower.contains('பணம்') || lower.contains('ரூபாய்')) {
      await _stt.stopListening();
      if (mounted) {
        await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => CurrencyScreen(language: widget.language, speechRate: widget.speechRate)));
      }
      return;
    }
    final String? intent = _str.parseIntent(t.text);
    if (intent == null) return;
    await _stt.stopListening();
    if (!mounted) return;
    if (intent == 'describe') {
      await _speakSceneDescription();
    } else if (intent == 'ocr') {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => OcrScreen(
            language: widget.language,
            speechRate: widget.speechRate,
          ),
        ),
      );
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
    _sensorSub?.cancel();
    _transcriptSub?.cancel();
    _listenStateSub?.cancel();
    _sensorService.dispose();
    _cameraService.dispose();
    _detectorService.dispose();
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
              '$_modelBadge • Gyro: ${_gyroAvailable ? "ON" : "Unavailable"} • Accel: ${_accelAvailable ? "ON" : "Unavailable"} • Depth: ${_depthActive ? (_latestDepth?.dropOffDetected == true ? "DROP-OFF!" : "ON") : "Waiting"}',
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
                    : YOLOView(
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
