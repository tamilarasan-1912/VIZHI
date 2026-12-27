import 'dart:io';
import 'dart:async';
import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:localization/localization.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:safety_engine/safety_engine.dart';
import '../../data/services/device_speech_services.dart';
import '../../data/services/hybrid_ocr_service.dart';
import '../../data/services/native_platform_bridge.dart';

class OcrScreen extends StatefulWidget {
  final VizhiLanguage language;
  final double speechRate;

  const OcrScreen({
    super.key,
    required this.language,
    required this.speechRate,
  });

  @override
  State<OcrScreen> createState() => _OcrScreenState();
}

class _OcrScreenState extends State<OcrScreen> {
  final DeviceSpeechSynthesisService _tts = DeviceSpeechSynthesisService();
  final HybridOcrService _ocr = HybridOcrService(bridge: NativePlatformBridge());
  final DeterministicSafetyEngine _safety = const DeterministicSafetyEngine();

  CameraController? _camera;
  Timer? _autoScanTimer;
  bool _scanning = false;
  bool _denied = false;
  String _lastSpoken = '';
  String _normOcr(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9\u0B80-\u0BFF]+'), ' ').trim();
  String _engineLabel = 'Auto Tamil+Eng OCR';
  late String _recognizedText;

  VizhiStrings get _str => VizhiStrings(widget.language);
  bool get _isTamil => widget.language == VizhiLanguage.tamil;

  @override
  void initState() {
    super.initState();
    _recognizedText = _isTamil
        ? '\u0B8E\u0BB4\u0BC1\u0BA4\u0BCD\u0BA4\u0BC1\u0BAA\u0BCD \u0BAA\u0B9F\u0BBF\u0BA4\u0BCD\u0BA4\u0BB2\u0BCD \u0BA4\u0BCA\u0B9F\u0B99\u0BCD\u0B95\u0BBF\u0BAF\u0BA4\u0BC1. \u0B95\u0BC7\u0BAE\u0BB0\u0BBE\u0BB5\u0BC8 \u0B8E\u0BB4\u0BC1\u0BA4\u0BCD\u0BA4\u0BBF\u0BA9\u0BCD \u0BAE\u0BC1\u0BA9\u0BCD \u0B95\u0BBE\u0B9F\u0BCD\u0B9F\u0BC1\u0B99\u0BCD\u0B95\u0BB3\u0BCD, \u0BA4\u0BBE\u0BA9\u0BBE\u0B95\u0BAA\u0BCD \u0BAA\u0B9F\u0BBF\u0B95\u0BCD\u0B95\u0BC1\u0BAE\u0BCD. \u0B89\u0B9F\u0BA9\u0BC7 \u0BAA\u0B9F\u0BBF\u0B95\u0BCD\u0B95 \u0BA4\u0B9F\u0BCD\u0B9F\u0BB5\u0BC1\u0BAE\u0BCD. \u0BB5\u0BC6\u0BB3\u0BBF\u0BAF\u0BC7\u0BB1 \u0B95\u0BC0\u0BB4\u0BC7 \u0BA4\u0B9F\u0BB5\u0BB5\u0BC1\u0BAE\u0BCD.'
        : 'Reading mode active. Point camera at text, scanning automatically. Tap anywhere to re-read, or swipe down to go back.';
    _initCamera();
  }

  Future<void> _initCamera() async {
    await _tts.initialize(widget.language.locale);
    await _tts.speak(_recognizedText, rate: widget.speechRate);
    final PermissionStatus status = await Permission.camera.request();
    if (!status.isGranted) {
      if (!mounted) return;
      setState(() {
        _denied = true;
        _recognizedText = _str.cameraPermissionDenied;
      });
      await _tts.speak(_str.cameraPermissionDenied, rate: widget.speechRate);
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
      _autoScanTimer = Timer.periodic(
        const Duration(milliseconds: 3500),
        (_) => _scanNow(forceSpeak: false),
      );
    } catch (e) {
      if (mounted) setState(() => _recognizedText = 'Camera error: $e');
    }
  }

  Future<void> _scanNow({required bool forceSpeak}) async {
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
      final String raw = res.text.trim();
      if (!mounted) return;
      setState(() => _engineLabel = res.engineUsed);
      if (raw.isEmpty) {
        if (forceSpeak) {
          setState(() => _recognizedText = _str.ocrNoText);
          await _tts.speak(_str.ocrNoText, rate: widget.speechRate, interrupt: true);
        }
        return;
      }
      final String safe = _safety.sanitizeSpokenText(raw);
      if (forceSpeak || _normOcr(safe) != _normOcr(_lastSpoken)) {
        _lastSpoken = safe;
        HapticFeedback.lightImpact();
        setState(() => _recognizedText = safe);
        await _tts.speak(safe, rate: widget.speechRate, interrupt: true);
      }
    } catch (_) {
    } finally {
      if (pic != null) { try { final f = File(pic.path); if (await f.exists()) await f.delete(); } catch (_) {} }
      _scanning = false;
    }
  }

  @override
  void dispose() {
    _autoScanTimer?.cancel();
    _tts.dispose();
    _ocr.dispose();
    _camera?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(_str.ocrTitle)),
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          HapticFeedback.selectionClick();
          _scanNow(forceSpeak: true);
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
                        child: Text(_str.openAppSettings),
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
                      '$_engineLabel | Auto-Scanning (Tap anywhere to re-read)',
                      style: const TextStyle(fontSize: 13, color: Colors.amberAccent),
                    ),
                    const SizedBox(height: 8),
                    Expanded(
                      child: SingleChildScrollView(
                        child: Semantics(
                          liveRegion: true,
                          child: Text(
                            _recognizedText,
                            style: const TextStyle(fontSize: 18, color: Colors.white),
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