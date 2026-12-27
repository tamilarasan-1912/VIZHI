import 'dart:async';
import 'package:contracts/contracts.dart';
import 'package:flutter/material.dart';
import '../../domain/spoken_digit_parser.dart';
import 'package:flutter/services.dart';
import 'package:localization/localization.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:storage/storage.dart';
import '../../data/services/device_speech_services.dart';
import '../../data/vizhi_sqlite_store.dart';
import '../../domain/assistance_orchestrator.dart';
import '../bus/bus_screen.dart';
import '../currency/currency_screen.dart';
import '../ocr/ocr_screen.dart';
import '../settings/settings_screen.dart';
import '../vision/vision_screen.dart';

class HomeScreen extends StatefulWidget {
  final bool autoGreet;

  const HomeScreen({super.key, this.autoGreet = true});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final VizhiSqliteStore _store = VizhiSqliteStore();
  final DeviceSpeechSynthesisService _tts = DeviceSpeechSynthesisService();
  final DeviceSpeechRecognitionService _stt =
      DeviceSpeechRecognitionService.instance;
  final AssistanceOrchestrator _orchestrator = AssistanceOrchestrator();

  StreamSubscription<SpeechTranscript>? _transcriptSub;
  StreamSubscription<dynamic>? _hwTriggerSub;
  static const EventChannel _hwTriggerChannel = EventChannel('com.vizhi.app/hw_trigger');
  static const MethodChannel _homeDeviceChannel = MethodChannel('com.vizhi.app/device');
  StreamSubscription<bool>? _listenStateSub;

  VizhiUserSettings _settings = const VizhiUserSettings();
  bool _listening = false;
  String _transcript = '';
  int _selectedIndex = 0;

  VizhiLanguage get _lang => VizhiLanguage.fromCode(_settings.languageCode);
  VizhiStrings get _str => VizhiStrings(_lang);
  bool get _isTamil => _lang == VizhiLanguage.tamil;

  List<String> get _modeNames => _isTamil
      ? <String>[
          '\u0BAA\u0BBE\u0BB0\u0BCD\u0BB5\u0BC8 \u0BB5\u0BB4\u0BBF\u0B95\u0BBE\u0B9F\u0BCD\u0B9F\u0BBF',
          '\u0B8E\u0BB4\u0BC1\u0BA4\u0BCD\u0BA4\u0BC1 \u0BAA\u0B9F\u0BBF\u0BA4\u0BCD\u0BA4\u0BB2\u0BCD',
          '\u0BAA\u0BC7\u0BB0\u0BC1\u0BA8\u0BCD\u0BA4\u0BC1 \u0B89\u0BA4\u0BB5\u0BBF',
          '\u0BB0\u0BC2\u0BAA\u0BBE\u0BAF\u0BCD \u0B95\u0BA3\u0B95\u0BCD\u0B95\u0BC1',
          '\u0B85\u0BAE\u0BC8\u0BAA\u0BCD\u0BAA\u0BC1\u0B95\u0BB3\u0BCD',
        ]
      : <String>[
          _str.startVision,
          'Read Text (OCR)',
          'Bus Mode',
          'Currency & Change',
          'Settings',
        ];

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final VizhiUserSettings loaded = await _store.loadSettings();
    if (!mounted) return;
    setState(() => _settings = loaded);
    _orchestrator.language = _lang;

    _listenStateSub = _stt.listeningState.listen((bool active) {
      if (mounted) setState(() => _listening = active);
    });
    _transcriptSub = _stt.results.listen(_onTranscript);
    try {
      _hwTriggerSub = _hwTriggerChannel.receiveBroadcastStream().listen((_) {
        if (mounted && ModalRoute.of(context)?.isCurrent == true && !_listening) {
          HapticFeedback.heavyImpact();
          _startVoiceCommand();
        }
      }, onError: (_) {});
    } catch (_) {}

    if (widget.autoGreet) {
      await _tts.initialize(_lang.locale);
      final String welcome = _isTamil
          ? '\u0BB5\u0BBF\u0BB4\u0BBF \u0BA4\u0BAF\u0BBE\u0BB0\u0BCD. \u0B87\u0B9F\u0BA4\u0BC1 \u0B85\u0BB2\u0BCD\u0BB2\u0BA4\u0BC1 \u0BB5\u0BB2\u0BA4\u0BC1\u0BAA\u0BC1\u0BB1\u0BAE\u0BCD \u0BA4\u0B9F\u0BB5\u0BBF \u0BAA\u0BAF\u0BA9\u0BCD\u0BAE\u0BC1\u0BB1\u0BC8\u0BAF\u0BC8 \u0BAE\u0BBE\u0BB1\u0BCD\u0BB1\u0BB5\u0BC1\u0BAE\u0BCD. \u0B87\u0BB0\u0BC1\u0BAE\u0BC1\u0BB1\u0BC8 \u0BA4\u0B9F\u0BCD\u0B9F\u0BBF \u0BA4\u0BCA\u0B9F\u0B99\u0BCD\u0B95\u0BB5\u0BC1\u0BAE\u0BCD. \u0BA8\u0BC0\u0BA3\u0BCD\u0B9F \u0BA8\u0BC7\u0BB0\u0BAE\u0BCD \u0B85\u0BB4\u0BC1\u0BA4\u0BCD\u0BA4\u0BBF \u0B95\u0BC1\u0BB0\u0BB2\u0BCD \u0B95\u0B9F\u0BCD\u0B9F\u0BB3\u0BC8 \u0B95\u0BCA\u0B9F\u0BC1\u0B95\u0BCD\u0B95\u0BB5\u0BC1\u0BAE\u0BCD. \u0BA4\u0BB1\u0BCD\u0BAA\u0BCB\u0BA4\u0BC8\u0BAF \u0BAA\u0BAF\u0BA9\u0BCD\u0BAE\u0BC1\u0BB1\u0BC8: ${_modeNames[_selectedIndex]}.'
          : 'VIZHI ready. Swipe left or right to switch mode. Double-tap anywhere to open. Long-press anywhere for voice command. Current mode: ${_modeNames[_selectedIndex]}.';
      await _tts.speak(welcome, rate: _settings.speechRate);
    }
  }

  Future<void> _saveSettings(VizhiUserSettings next) async {
    await _store.saveSettings(next);
    if (!mounted) return;
    setState(() => _settings = next);
    _orchestrator.language = _lang;
  }

  Future<void> _cycleMode(int delta) async {
    final int count = _modeNames.length;
    final int next = (_selectedIndex + delta + count) % count;
    HapticFeedback.selectionClick();
    setState(() => _selectedIndex = next);
    final String msg = _isTamil
        ? '${_modeNames[next]}. \u0BA4\u0BBF\u0BB1\u0B95\u0BCD\u0B95 \u0B87\u0BB0\u0BC1\u0BAE\u0BC1\u0BB1\u0BC8 \u0BA4\u0B9F\u0BCD\u0B9F\u0BB5\u0BC1\u0BAE\u0BCD.'
        : '${_modeNames[next]}. Double-tap to open.';
    await _tts.speak(msg, rate: _settings.speechRate, interrupt: true);
  }

  void _openSelectedMode() {
    HapticFeedback.mediumImpact();
    switch (_selectedIndex) {
      case 0:
        _openVision();
        break;
      case 1:
        _openOcr();
        break;
      case 2:
        _openBus();
        break;
      case 3:
        _openCurrency();
        break;
      case 4:
        _openSettings();
        break;
    }
  }

  Future<void> _startVoiceCommand() async {
    HapticFeedback.heavyImpact();
    final PermissionStatus mic = await Permission.microphone.request();
    if (!mic.isGranted) {
      await _tts.initialize(_lang.locale);
      await _tts.speak(_str.micPermissionDenied, rate: _settings.speechRate);
      return;
    }
    await _tts.stop();
    HapticFeedback.mediumImpact();
    await Future<void>.delayed(const Duration(milliseconds: 220));
    final bool ok = await _stt.startListening(localeId: _lang.locale);
    if (!ok && mounted) {
      setState(() => _transcript = _str.offlineSpeechUnavailable);
      await _tts.speak(_str.offlineSpeechUnavailable, rate: _settings.speechRate);
    }
  }

  Future<void> _onTranscript(SpeechTranscript t) async {
    if (!mounted || t.text.isEmpty) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    final String cmdLower = t.text.toLowerCase();
    final bool isTa = _str.startVision.codeUnits.any((int c) => c >= 0x0B80 && c <= 0x0BFF);

    // Save trusted helper number from Home screen
    if ((cmdLower.contains('save helper') || cmdLower.contains('helper number') || cmdLower.contains('\u0B89\u0BA4\u0BB5\u0BBF \u0B8E\u0BA3\u0BCD')) && (extractIndianPhoneDigits(cmdLower).length >= 10 || t.isFinal)) {
      await _stt.stopListening();
      final String digits = extractIndianPhoneDigits(cmdLower);
      if (digits.length >= 10) {
        await _homeDeviceChannel.invokeMethod('saveHelperNumber', <String, dynamic>{'phone': digits});
        final String spaced = digits.split('').join(' ');
        final String msg = isTa
            ? '\u0B89\u0BA4\u0BB5\u0BBF \u0B8E\u0BA3\u0BCD \u0B9A\u0BC7\u0BAE\u0BBF\u0B95\u0BCD\u0B95\u0BAA\u0BCD\u0BAA\u0B9F\u0BCD\u0B9F\u0BA4\u0BC1: $spaced'
            : 'Trusted helper number saved: $spaced';
        if (mounted) setState(() => _transcript = msg);
        await _tts.speak(msg, rate: _settings.speechRate, interrupt: true);
      }
      return;
    }

    // Be My Eyes from Home screen
    if (cmdLower.contains('be my eyes') || cmdLower.contains('volunteer') || cmdLower.contains('\u0BA4\u0BA9\u0BCD\u0BA9\u0BBE\u0BB0\u0BCD\u0BB5\u0BB2\u0BB0\u0BCD')) {
      await _stt.stopListening();
      final dynamic launched = await _homeDeviceChannel.invokeMethod('launchBeMyEyes');
      if (launched == true) {
        await _tts.speak(isTa ? '\u0BAA\u0BBF \u0BAE\u0BC8 \u0B90\u0BB8\u0BCD \u0BA4\u0BBF\u0BB1\u0B95\u0BCD\u0B95\u0BBF\u0BB1\u0BA4\u0BC1.' : 'Opening Be My Eyes.', rate: _settings.speechRate, interrupt: true);
      } else {
        final dynamic called = await _homeDeviceChannel.invokeMethod('callHelper', <String, dynamic>{'whatsapp': false});
        final String msg = called == true
            ? (isTa ? '\u0BAA\u0BBF \u0BAE\u0BC8 \u0B90\u0BB8\u0BCD \u0B87\u0BB2\u0BCD\u0BB2\u0BC8. \u0B89\u0B99\u0BCD\u0B95\u0BB3\u0BCD \u0B89\u0BA4\u0BB5\u0BBF\u0BAF\u0BBE\u0BB3\u0BB0\u0BC8 \u0B85\u0BB4\u0BC8\u0B95\u0BCD\u0B95\u0BBF\u0BB1\u0BC7\u0BA9\u0BCD.' : 'Be My Eyes is not installed. Calling your saved helper instead.')
            : (isTa ? '\u0BAA\u0BBF \u0BAE\u0BC8 \u0B90\u0BB8\u0BCD \u0B87\u0BB2\u0BCD\u0BB2\u0BC8. \u0BAE\u0BC1\u0BA4\u0BB2\u0BBF\u0BB2\u0BCD \u0B89\u0BA4\u0BB5\u0BBF \u0B8E\u0BA3\u0BCD\u0BA3\u0BC8 \u0B9A\u0BC7\u0BAE\u0BBF\u0B95\u0BCD\u0B95\u0BB5\u0BC1\u0BAE\u0BCD.' : 'Be My Eyes is not installed. Say save helper followed by a phone number first.');
        await _tts.speak(msg, rate: _settings.speechRate, interrupt: true);
      }
      return;
    }

    // Call Trusted Helper / WhatsApp Helper / SOS from Home screen
    if (cmdLower.contains('call help') || cmdLower.contains('call helper') || cmdLower.contains('whatsapp helper') || cmdLower.contains('sos') || cmdLower.contains('\u0B89\u0BA4\u0BB5\u0BBF \u0B85\u0BB4\u0BC8')) {
      await _stt.stopListening();
      final bool wa = cmdLower.contains('whatsapp');
      final dynamic ok = await _homeDeviceChannel.invokeMethod('callHelper', <String, dynamic>{'whatsapp': wa});
      final String msg = ok == true
          ? (isTa ? '\u0B89\u0BA4\u0BB5\u0BBF\u0BAF\u0BBE\u0BB3\u0BB0\u0BC8 \u0B85\u0BB4\u0BC8\u0B95\u0BCD\u0B95\u0BBF\u0BB1\u0BC7\u0BA9\u0BCD.' : (wa ? 'Opening WhatsApp for your trusted helper.' : 'Opening dialer for your trusted helper.'))
          : (isTa ? '\u0B89\u0BA4\u0BB5\u0BBF \u0B8E\u0BA3\u0BCD \u0B9A\u0BC7\u0BAE\u0BBF\u0B95\u0BCD\u0B95\u0BAA\u0BCD\u0BAA\u0B9F\u0BB5\u0BBF\u0BB2\u0BCD\u0BB2\u0BC8.' : 'No helper number saved yet. Say save helper followed by a 10 digit number.');
      if (mounted) setState(() => _transcript = msg);
      await _tts.speak(msg, rate: _settings.speechRate, interrupt: true);
      return;
    }
    setState(() => _transcript = t.text);

    final String lower = t.text.toLowerCase();
    if (lower.contains('bus') ||
        lower.contains('\u0BAA\u0BC7\u0BB0\u0BC1\u0BA8\u0BCD\u0BA4\u0BC1') ||
        lower.contains('\u0BAA\u0BB8\u0BCD')) {
      await _stt.stopListening();
      if (mounted) _openBus();
      return;
    }
    if (lower.contains('currency') ||
        lower.contains('money') ||
        lower.contains('note') ||
        lower.contains('rupee') ||
        lower.contains('\u0BAA\u0BA3\u0BAE\u0BCD') ||
        lower.contains('\u0BB0\u0BC2\u0BAA\u0BBE\u0BAF\u0BCD')) {
      await _stt.stopListening();
      if (mounted) _openCurrency();
      return;
    }

    final String? intent = _str.parseIntent(t.text);
    if (intent == null) return;
    await _stt.stopListening();
    if (!mounted) return;

    if (intent == 'vision') {
      _openVision();
    } else if (intent == 'ocr') {
      _openOcr();
    } else if (intent == 'settings') {
      _openSettings();
    } else if (intent == 'lang_ta') {
      await _saveSettings(_settings.copyWith(languageCode: 'ta'));
      await _tts.initialize('ta-IN');
      await _tts.speak(
        '\u0BA4\u0BAE\u0BBF\u0BB4\u0BCD \u0BAE\u0BCA\u0BB4\u0BBF \u0BA4\u0BC7\u0BB0\u0BCD\u0BB5\u0BC1 \u0B9A\u0BC6\u0BAF\u0BCD\u0BAF\u0BAA\u0BCD\u0BAA\u0B9F\u0BCD\u0B9F\u0BA4\u0BC1.',
        rate: _settings.speechRate,
      );
    } else if (intent == 'lang_en') {
      await _saveSettings(_settings.copyWith(languageCode: 'en'));
      await _tts.initialize('en-IN');
      await _tts.speak('English selected.', rate: _settings.speechRate);
    }
  }

  void _openVision() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => VisionScreen(
          language: _lang,
          speechRate: _settings.speechRate,
          hapticsEnabled: _settings.hapticsEnabled,
          sharedOrchestrator: _orchestrator,
        ),
      ),
    );
  }

  void _openOcr() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => OcrScreen(
          language: _lang,
          speechRate: _settings.speechRate,
        ),
      ),
    );
  }

  void _openBus() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => BusScreen(
          language: _lang,
          speechRate: _settings.speechRate,
        ),
      ),
    );
  }

  void _openCurrency() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => CurrencyScreen(
          language: _lang,
          speechRate: _settings.speechRate,
        ),
      ),
    );
  }

  void _openSettings() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SettingsScreen(
          settings: _settings,
          diagnostics: _orchestrator.diagnostics,
          onChanged: _saveSettings,
          onClearData: () async {
            await _store.clearAll();
            _orchestrator.diagnostics.clear();
            if (mounted) {
              setState(() => _settings = const VizhiUserSettings());
            }
          },
        ),
      ),
    );
  }

  @override
  void dispose() {
    _transcriptSub?.cancel();
    _hwTriggerSub?.cancel();
    _listenStateSub?.cancel();
    _stt.stopListening();
    _tts.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final List<IconData> icons = <IconData>[
      Icons.visibility,
      Icons.text_fields,
      Icons.directions_bus,
      Icons.currency_rupee,
      Icons.settings,
    ];

    return Scaffold(
      appBar: AppBar(
        title: Text(_str.appTitle),
        actions: <Widget>[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Center(
              child: Text(
                _listening ? 'MIC ON' : 'EYES-FREE READY',
                style: const TextStyle(fontSize: 12, color: Colors.amberAccent),
              ),
            ),
          ),
        ],
      ),
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragEnd: (DragEndDetails details) {
          final double v = details.primaryVelocity ?? 0.0;
          if (v < -120) _cycleMode(1);
          if (v > 120) _cycleMode(-1);
        },
        onDoubleTap: _openSelectedMode,
        onLongPress: _listening ? null : _startVoiceCommand,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Text(
                  _isTamil
                      ? '\u0B87\u0B9F\u0BA4\u0BC1/\u0BB5\u0BB2\u0BA4\u0BC1: \u0BAE\u0BBE\u0BB1\u0BCD\u0BB1\u0BC1 | \u0B87\u0BB0\u0BC1\u0BAE\u0BC1\u0BB1\u0BC8 \u0BA4\u0B9F\u0BCD\u0B9F\u0BC1: \u0BA4\u0BBF\u0BB1 | \u0BA8\u0BC0\u0BA3\u0BCD\u0B9F \u0B85\u0BB4\u0BC1\u0BA4\u0BCD\u0BA4\u0BAE\u0BCD: \u0B95\u0BC1\u0BB0\u0BB2\u0BCD'
                      : 'Swipe Left/Right: Mode | Double-Tap: Open | Long-Press: Voice',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 14, color: Colors.amberAccent),
                ),
                const SizedBox(height: 16),
                Expanded(
                  child: Container(
                    decoration: BoxDecoration(
                      color: const Color(0xFF1A1A1A),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: Colors.amberAccent, width: 2),
                    ),
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: <Widget>[
                        Icon(icons[_selectedIndex], size: 84, color: Colors.amberAccent),
                        const SizedBox(height: 20),
                        Semantics(
                          liveRegion: true,
                          child: Text(
                            _modeNames[_selectedIndex],
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 28,
                              fontWeight: FontWeight.bold,
                              color: Colors.white,
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        Text(
                          '${_selectedIndex + 1} / ${_modeNames.length}',
                          style: const TextStyle(fontSize: 16, color: Colors.white70),
                        ),
                        if (_transcript.isNotEmpty) ...<Widget>[
                          const SizedBox(height: 14),
                          Text(
                            _transcript,
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: Colors.lightBlueAccent),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Semantics(
                  button: true,
                  label: _str.voiceCommand,
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(double.infinity, 54),
                    ),
                    onPressed: _listening ? null : _startVoiceCommand,
                    child: Text(_listening ? _str.listening : _str.voiceCommand),
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  _str.safetyDisclaimer,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 13, color: Colors.white60),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}