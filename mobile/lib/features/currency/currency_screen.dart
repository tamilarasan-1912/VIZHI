import 'dart:io';
import 'dart:async';
import 'package:camera/camera.dart';
import 'package:contracts/contracts.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:localization/localization.dart';
import 'package:perception/perception.dart';
import 'package:permission_handler/permission_handler.dart';
import '../../data/services/device_speech_services.dart';
import '../../data/services/native_platform_bridge.dart';

class CurrencyScreen extends StatefulWidget {
  final VizhiLanguage language;
  final double speechRate;

  const CurrencyScreen({
    super.key,
    required this.language,
    required this.speechRate,
  });

  @override
  State<CurrencyScreen> createState() => _CurrencyScreenState();
}

class _CurrencyScreenState extends State<CurrencyScreen> {
  final DeviceSpeechSynthesisService _tts = DeviceSpeechSynthesisService();
  final DeviceSpeechRecognitionService _stt =
      DeviceSpeechRecognitionService.instance;
  final NativePlatformBridge _bridge = NativePlatformBridge();
  final CurrencyTransactionEngine _engine = CurrencyTransactionEngine();

  StreamSubscription<SpeechTranscript>? _transcriptSub;
  StreamSubscription<bool>? _listenSub;
  CameraController? _camera;
  Timer? _autoTimer;

  bool _scanning = false;
  bool _denied = false;
  bool _listening = false;
  int _lastCountedDenom = 0;
  bool _currencySceneCleared = true;
  int _lastCountedMs = 0;
  String _statusText = '';

  bool get _isTamil => widget.language == VizhiLanguage.tamil;

  @override
  void initState() {
    super.initState();
    _statusText = _isTamil
        ? '\u0BB0\u0BC2\u0BAA\u0BBE\u0BAF\u0BCD \u0BAA\u0BAF\u0BA9\u0BCD\u0BAE\u0BC1\u0BB1\u0BC8 \u0BA4\u0BCA\u0B9F\u0B99\u0BCD\u0B95\u0BBF\u0BAF\u0BA4\u0BC1. \u0BA8\u0BCB\u0B9F\u0BCD\u0B9F\u0BC8 \u0B95\u0BC7\u0BAE\u0BB0\u0BBE\u0BB5\u0BBF\u0BA9\u0BCD \u0BAE\u0BC1\u0BA9\u0BCD \u0B95\u0BBE\u0B9F\u0BCD\u0B9F\u0BC1\u0B99\u0BCD\u0B95\u0BB3\u0BCD, \u0BA4\u0BBE\u0BA9\u0BBE\u0B95 \u0B85\u0B9F\u0BC8\u0BAF\u0BBE\u0BB3\u0BAE\u0BCD \u0B95\u0BBE\u0BA3\u0BC1\u0BAE\u0BCD. \u0BA4\u0BCA\u0B95\u0BC8 \u0B9A\u0BCA\u0BB2\u0BCD\u0BB2 \u0BA8\u0BC0\u0BA3\u0BCD\u0B9F \u0BA8\u0BC7\u0BB0\u0BAE\u0BCD \u0B85\u0BB4\u0BC1\u0BA4\u0BCD\u0BA4\u0BB5\u0BC1\u0BAE\u0BCD. \u0BAE\u0BCA\u0BA4\u0BCD\u0BA4\u0BAE\u0BCD \u0B95\u0BC7\u0B9F\u0BCD\u0B95 \u0BA4\u0B9F\u0BCD\u0B9F\u0BB5\u0BC1\u0BAE\u0BCD. \u0BAE\u0BC0\u0B9F\u0BCD\u0B9F\u0BAE\u0BC8\u0B95\u0BCD\u0B95 \u0B87\u0BB0\u0BC1\u0BAE\u0BC1\u0BB1\u0BC8 \u0BA4\u0B9F\u0BCD\u0B9F\u0BB5\u0BC1\u0BAE\u0BCD.'
        : 'Currency mode active. Hold notes in front of camera, scanning automatically. Long-press anywhere to speak paid amount and fare. Tap to hear total, double-tap to reset, swipe down to exit.';
    _init();
  }

  Future<void> _init() async {
    await _tts.initialize(widget.language.locale);
    await _tts.speak(_statusText, rate: widget.speechRate);

    _listenSub = _stt.listeningState.listen((bool active) {
      if (mounted) setState(() => _listening = active);
    });
    _transcriptSub = _stt.results.listen(_onVoiceSetup);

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
        const Duration(milliseconds: 2500),
        (_) => _scanNoteAuto(),
      );
    } catch (e) {
      if (mounted) setState(() => _statusText = 'Camera error: $e');
    }
  }

  Future<void> _startVoiceSetup() async {
    HapticFeedback.heavyImpact();
    final PermissionStatus mic = await Permission.microphone.request();
    if (!mic.isGranted) return;
    await _tts.stop();
    final String prompt = _isTamil
        ? '\u0B95\u0BCA\u0B9F\u0BC1\u0BA4\u0BCD\u0BA4 \u0BA4\u0BCA\u0B95\u0BC8 \u0BAE\u0BB1\u0BCD\u0BB1\u0BC1\u0BAE\u0BCD \u0B95\u0B9F\u0BCD\u0B9F\u0BA3\u0BA4\u0BCD\u0BA4\u0BC8\u0B9A\u0BCD \u0B9A\u0BCA\u0BB2\u0BCD\u0BB2\u0BC1\u0B99\u0BCD\u0B95\u0BB3\u0BCD. \u0B89\u0BA4\u0BBE\u0BB0\u0BA3\u0BAE\u0BCD: 500 30.'
        : 'Say paid amount and fare. For example: paid 500 fare 30.';
    await _tts.speak(prompt, rate: widget.speechRate);
    await _stt.startListening(localeId: widget.language.locale);
  }

  Future<void> _onVoiceSetup(SpeechTranscript t) async {
    if (!mounted || t.text.isEmpty) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    final List<int> nums = RegExp(r'\d+')
        .allMatches(t.text)
        .map((RegExpMatch m) => int.tryParse(m.group(0) ?? '') ?? 0)
        .where((int n) => n > 0)
        .toList();
    if (nums.isEmpty) return;
    await _stt.stopListening();
    final RegExp paidRx = RegExp(r'(?:paid|gave|given|hand(?:ed)?|\u0B95\u0BCA\u0B9F\u0BC1\u0BA4\u0BCD\u0BA4\u0BA4\u0BC1?)\s*(?:is|rs\.?|inr)?\s*(\d+)', caseSensitive: false);
    final RegExp fareRx = RegExp(r'(?:fare|cost|bill|price|ticket|\u0B95\u0B9F\u0BCD\u0B9F\u0BA3\u0BAE\u0BCD?)\s*(?:is|rs\.?|inr)?\s*(\d+)', caseSensitive: false);
    final int? paidKw = int.tryParse(paidRx.firstMatch(t.text)?.group(1) ?? '');
    final int? fareKw = int.tryParse(fareRx.firstMatch(t.text)?.group(1) ?? '');
    final int paid = paidKw ?? nums[0];
    final int fare = fareKw ?? (nums.length >= 2 ? nums[1] : 0);
    _engine.startTransaction(paidInr: paid, fareInr: fare);
    final int expected = paid >= fare ? (paid - fare) : 0;
    final String msg = _isTamil
        ? '\u0B95\u0BCA\u0B9F\u0BC1\u0BA4\u0BCD\u0BA4\u0BA4\u0BC1 $paid \u0BB0\u0BC2\u0BAA\u0BBE\u0BAF\u0BCD, \u0B95\u0B9F\u0BCD\u0B9F\u0BA3\u0BAE\u0BCD $fare \u0BB0\u0BC2\u0BAA\u0BBE\u0BAF\u0BCD. \u0B8E\u0BA4\u0BBF\u0BB0\u0BCD\u0BAA\u0BBE\u0BB0\u0BCD\u0BA4\u0BCD\u0BA4 \u0BAE\u0BC0\u0BA4\u0BBF $expected \u0BB0\u0BC2\u0BAA\u0BBE\u0BAF\u0BCD. \u0B87\u0BAA\u0BCD\u0BAA\u0BCB\u0BA4\u0BC1 \u0BA8\u0BCB\u0B9F\u0BCD\u0B9F\u0BC1\u0B95\u0BB3\u0BC8\u0B95\u0BCD \u0B95\u0BBE\u0B9F\u0BCD\u0B9F\u0BC1\u0B99\u0BCD\u0B95\u0BB3\u0BCD.'
        : 'Paid $paid rupees, fare $fare rupees. Expected change is $expected rupees. Now hold returned notes in front of the camera.';
    if (!mounted) return;
    setState(() => _statusText = msg);
    await _tts.speak(msg, rate: widget.speechRate, interrupt: true);
  }

  Future<void> _scanNoteAuto() async {
    if (_scanning || _listening || _camera == null || !_camera!.value.isInitialized) {
      return;
    }
    _scanning = true;
    XFile? pic;
    try {
      pic = await _camera!.takePicture();
      final CurrencyResult? res = await _bridge.classifyCurrencyFromPath(pic.path);
      if (res == null) { _currencySceneCleared = true; return; }

      final int denom = (res['denomination'] as int?) ?? 0;
      final double conf = (res['confidence'] as num?)?.toDouble() ?? 0.0;
      if (denom == 0 || conf < CurrencyTransactionEngine.minConfidence) { _currencySceneCleared = true; return; }

      final int nowMs = DateTime.now().millisecondsSinceEpoch;
      if (!_currencySceneCleared && denom == _lastCountedDenom) {
        return;
      }
      _lastCountedDenom = denom;
      _lastCountedMs = nowMs;
      _currencySceneCleared = false;

      _engine.addReturnedItem(
        CurrencyItem(denominationInr: denom, kind: CurrencyKind.note, confidence: conf),
      );
      final CurrencyTransactionSummary summary = _engine.summarize();
      final int pct = (conf * 100).round();
      final String spoken = _isTamil
          ? '$denom \u0BB0\u0BC2\u0BAA\u0BBE\u0BAF\u0BCD \u0BA8\u0BCB\u0B9F\u0BCD\u0B9F\u0BC1 ($pct%). ${summary.formatSpokenSummary(isTamil: true)}'
          : 'Appears to be $denom rupees ($pct%). ${summary.formatSpokenSummary(isTamil: false)}';
      if (!mounted) return;
      HapticFeedback.heavyImpact();
      setState(() => _statusText = spoken);
      await _tts.speak(spoken, rate: widget.speechRate, interrupt: true);
    } catch (_) {
    } finally {
      if (pic != null) { try { final f = File(pic.path); if (await f.exists()) await f.delete(); } catch (_) {} }
      _scanning = false;
    }
  }

  Future<void> _speakTotal() async {
    HapticFeedback.selectionClick();
    final String spoken = _engine.summarize().formatSpokenSummary(isTamil: _isTamil);
    setState(() => _statusText = spoken);
    await _tts.speak(spoken, rate: widget.speechRate, interrupt: true);
  }

  Future<void> _resetTransaction() async {
    HapticFeedback.mediumImpact();
    _engine.startTransaction(paidInr: 0, fareInr: 0);
    _lastCountedDenom = 0;
    final String msg = _isTamil
        ? '\u0B95\u0BA3\u0B95\u0BCD\u0B95\u0BC1 \u0BAE\u0BC0\u0B9F\u0BCD\u0B9F\u0BAE\u0BC8\u0B95\u0BCD\u0B95\u0BAA\u0BCD\u0BAA\u0B9F\u0BCD\u0B9F\u0BA4\u0BC1. \u0BAA\u0BC1\u0BA4\u0BBF\u0BAF \u0BA8\u0BCB\u0B9F\u0BCD\u0B9F\u0BC8\u0B95\u0BCD \u0B95\u0BBE\u0B9F\u0BCD\u0B9F\u0BC1\u0B99\u0BCD\u0B95\u0BB3\u0BCD.'
        : 'Transaction reset. Hold a new note in front of the camera.';
    setState(() => _statusText = msg);
    await _tts.speak(msg, rate: widget.speechRate, interrupt: true);
  }

  @override
  void dispose() {
    _autoTimer?.cancel();
    _transcriptSub?.cancel();
    _listenSub?.cancel();
    _stt.stopListening();
    _tts.dispose();
    _camera?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_isTamil ? '\u0BB0\u0BC2\u0BAA\u0BBE\u0BAF\u0BCD & \u0BAE\u0BC0\u0BA4\u0BBF (\u0BA4\u0BBE\u0BA9\u0BBF\u0BAF\u0B99\u0BCD\u0B95\u0BBF)' : 'Currency & Change (Auto)'),
      ),
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _speakTotal,
        onDoubleTap: _resetTransaction,
        onLongPress: _listening ? null : _startVoiceSetup,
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
                color: Colors.black,
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Text(
                      _isTamil
                          ? '\u0BA4\u0BBE\u0BA9\u0BBF\u0BAF\u0B99\u0BCD\u0B95\u0BBF \u0BB8\u0BCD\u0B95\u0BC7\u0BA9\u0BCD | \u0BA4\u0B9F\u0BCD\u0B9F\u0BC1: \u0BAE\u0BCA\u0BA4\u0BCD\u0BA4\u0BAE\u0BCD | \u0B87\u0BB0\u0BC1\u0BAE\u0BC1\u0BB1\u0BC8: \u0BAE\u0BC0\u0B9F\u0BCD\u0B9F\u0BAE\u0BC8 | \u0BA8\u0BC0\u0BA3\u0BCD\u0B9F \u0B85\u0BB4\u0BC1\u0BA4\u0BCD\u0BA4\u0BAE\u0BCD: \u0B95\u0BC1\u0BB0\u0BB2\u0BCD'
                          : 'Auto-Scanning Notes | Tap: Total | Double-Tap: Reset | Long-Press: Speak Paid/Fare',
                      style: const TextStyle(fontSize: 12, color: Colors.amberAccent),
                    ),
                    const SizedBox(height: 10),
                    Expanded(
                      child: SingleChildScrollView(
                        child: Semantics(
                          liveRegion: true,
                          child: Text(
                            _statusText,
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