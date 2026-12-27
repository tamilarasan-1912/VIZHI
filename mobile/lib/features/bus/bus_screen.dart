import 'dart:io';
import 'dart:async';
import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:localization/localization.dart';
import 'package:perception/perception.dart';
import 'package:permission_handler/permission_handler.dart';
import '../../data/services/device_speech_services.dart';
import '../../data/services/hybrid_ocr_service.dart';
import '../../data/services/native_platform_bridge.dart';

class BusScreen extends StatefulWidget {
  final VizhiLanguage language;
  final double speechRate;

  const BusScreen({
    super.key,
    required this.language,
    required this.speechRate,
  });

  @override
  State<BusScreen> createState() => _BusScreenState();
}

class _BusScreenState extends State<BusScreen> {
  final DeviceSpeechSynthesisService _tts = DeviceSpeechSynthesisService();
  final HybridOcrService _ocr = HybridOcrService(bridge: NativePlatformBridge());
  final BusRouteAssistant _busAssistant = BusRouteAssistant();

  CameraController? _camera;
  Timer? _autoTimer;
  bool _scanning = false;
  bool _denied = false;
  String _statusText = '';
  String _lastAnnouncement = '';

  bool get _isTamil => widget.language == VizhiLanguage.tamil;

  @override
  void initState() {
    super.initState();
    _statusText = _isTamil
        ? '\u0BAA\u0BC7\u0BB0\u0BC1\u0BA8\u0BCD\u0BA4\u0BC1 \u0BAA\u0BAF\u0BA9\u0BCD\u0BAE\u0BC1\u0BB1\u0BC8 \u0BA4\u0BCA\u0B9F\u0B99\u0BCD\u0B95\u0BBF\u0BAF\u0BA4\u0BC1. \u0B9A\u0BBE\u0BB2\u0BC8\u0BAF\u0BC8 \u0BA8\u0BCB\u0B95\u0BCD\u0B95\u0BBF \u0B95\u0BC7\u0BAE\u0BB0\u0BBE\u0BB5\u0BC8\u0BAA\u0BCD \u0BAA\u0BBF\u0B9F\u0BBF\u0BAF\u0BC1\u0B99\u0BCD\u0B95\u0BB3\u0BCD, \u0BAA\u0BC7\u0BB0\u0BC1\u0BA8\u0BCD\u0BA4\u0BC1 \u0B8E\u0BA3\u0BCD \u0BA4\u0BBE\u0BA9\u0BBE\u0B95 \u0B85\u0BB1\u0BBF\u0BB5\u0BBF\u0B95\u0BCD\u0B95\u0BAA\u0BCD\u0BAA\u0B9F\u0BC1\u0BAE\u0BCD. \u0BB5\u0BC6\u0BB3\u0BBF\u0BAF\u0BC7\u0BB1 \u0B95\u0BC0\u0BB4\u0BC7 \u0BA4\u0B9F\u0BB5\u0BB5\u0BC1\u0BAE\u0BCD.'
        : 'Bus mode active. Point phone toward the road, bus numbers will be announced automatically. Swipe down to go back.';
    _initCamera();
  }

  Future<void> _initCamera() async {
    await _tts.initialize(widget.language.locale);
    await _tts.speak(_statusText, rate: widget.speechRate);
    final PermissionStatus status = await Permission.camera.request();
    if (!status.isGranted) {
      if (!mounted) return;
      setState(() {
        _denied = true;
        _statusText = VizhiStrings(widget.language).cameraPermissionDenied;
      });
      await _tts.speak(_statusText, rate: widget.speechRate);
      return;
    }

    try {
      final List<CameraDescription> cams = await availableCameras();
      if (cams.isEmpty) return;
      final CameraController ctrl = CameraController(
        cams.first,
        ResolutionPreset.medium,
        enableAudio: false,
      );
      await ctrl.initialize();
      if (!mounted) {
        await ctrl.dispose();
        return;
      }
      setState(() => _camera = ctrl);
      _autoTimer = Timer.periodic(
        const Duration(milliseconds: 2000),
        (_) => _scanBusFrame(),
      );
    } catch (e) {
      if (mounted) setState(() => _statusText = 'Camera error: $e');
    }
  }

  Future<void> _scanBusFrame() async {
    if (_scanning || _camera == null || !_camera!.value.isInitialized) return;
    _scanning = true;
    XFile? pic;
    try {
      pic = await _camera!.takePicture();
      final HybridOcrResult res = await _ocr.recognizeImage(
        imagePath: pic.path,
        language: widget.language,
        preferTamil: true,
      );
      final int nowMs = DateTime.now().millisecondsSinceEpoch;
      final BusBoardReading reading = _busAssistant.parseOcrText(
        res.text,
        ocrConfidence: res.text.trim().isEmpty ? 0.0 : 0.85,
        timestampMs: nowMs,
      );
      if (reading.routeNumber == null) return;

      final String? announce = _busAssistant.evaluateBusAnnouncement(
        busDetected: true,
        board: reading,
        nowMs: nowMs,
        isTamil: _isTamil,
        requiredVotes: 2,
      );
      if (announce != null && mounted) {
        _lastAnnouncement = announce;
        HapticFeedback.heavyImpact();
        setState(() => _statusText = announce);
        await _tts.speak(announce, rate: widget.speechRate, interrupt: true);
      }
    } catch (_) {
    } finally {
      if (pic != null) { try { final f = File(pic.path); if (await f.exists()) await f.delete(); } catch (_) {} }
      _scanning = false;
    }
  }

  @override
  void dispose() {
    _autoTimer?.cancel();
    _tts.dispose();
    _ocr.dispose();
    _camera?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_isTamil ? '\u0BAA\u0BC7\u0BB0\u0BC1\u0BA8\u0BCD\u0BA4\u0BC1 \u0B89\u0BA4\u0BB5\u0BBF' : 'Bus Mode (Auto)'),
      ),
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          HapticFeedback.selectionClick();
          final String msg = _lastAnnouncement.isEmpty ? _statusText : _lastAnnouncement;
          _tts.speak(msg, rate: widget.speechRate, interrupt: true);
        },
        onVerticalDragEnd: (DragEndDetails d) {
          if ((d.primaryVelocity ?? 0) > 250) {
            HapticFeedback.mediumImpact();
            Navigator.of(context).pop();
          }
        },
        child: Column(
          children: <Widget>[
            Expanded(
              flex: 3,
              child: _denied
                  ? Center(
                      child: ElevatedButton(
                        onPressed: openAppSettings,
                        child: Text(VizhiStrings(widget.language).openAppSettings),
                      ),
                    )
                  : (_camera != null && _camera!.value.isInitialized)
                      ? CameraPreview(_camera!)
                      : const Center(child: CircularProgressIndicator()),
            ),
            Expanded(
              flex: 2,
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                color: Colors.black,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Text(
                      _isTamil
                          ? '\u0BA4\u0BBE\u0BA9\u0BBF\u0BAF\u0B99\u0BCD\u0B95\u0BBF \u0BB8\u0BCD\u0B95\u0BC7\u0BA9\u0BCD (\u0BAE\u0BC0\u0BA3\u0BCD\u0B9F\u0BC1\u0BAE\u0BCD \u0B95\u0BC7\u0B9F\u0BCD\u0B95 \u0BA4\u0B9F\u0BCD\u0B9F\u0BB5\u0BC1\u0BAE\u0BCD)'
                          : 'Auto-Scanning Every 2s (Tap to repeat | Swipe down to exit)',
                      style: const TextStyle(fontSize: 13, color: Colors.amberAccent),
                    ),
                    const SizedBox(height: 10),
                    Expanded(
                      child: SingleChildScrollView(
                        child: Semantics(
                          liveRegion: true,
                          child: Text(
                            _statusText,
                            style: const TextStyle(fontSize: 20, color: Colors.white),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}