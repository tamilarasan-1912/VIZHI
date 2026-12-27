import 'package:adaptive_scheduler/adaptive_scheduler.dart';
import 'package:contracts/contracts.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localization/localization.dart';
import 'package:model_registry/model_registry.dart';
import 'package:perception/perception.dart';
import 'package:safety_engine/safety_engine.dart';
import 'package:vizhi_mobile/app/vizhi_app.dart';
import 'package:vizhi_mobile/domain/assistance_orchestrator.dart';

void main() {
  test('Phase 1 Bug 4: Never advises stepping left/right or claiming path is clear', () {
    const DeterministicSafetyEngine engine = DeterministicSafetyEngine();
    final ScenePerceptionAnalyzer perception = ScenePerceptionAnalyzer();
    final SceneObservation obs = perception.analyze(<Detection>[
      const Detection(
        classId: 0,
        label: 'chair',
        confidence: 0.90,
        box: BoundingBox(left: 0.30, top: 0.10, right: 0.70, bottom: 0.85),
        trackId: 0,
        timestampMs: 1000,
      ),
    ], 1000);

    final SafetyEvaluation eval = engine.evaluate(obs, 1100);
    final String en = const VizhiStrings(VizhiLanguage.english)
        .formatSafetyMessage(eval)
        .toLowerCase();
    expect(en.contains('left'), isFalse);
    expect(en.contains('right'), isFalse);
    expect(en.contains('path is clear'), isFalse);
    expect(en.contains('white cane'), isTrue);
  });

  test('Phase 1 Bug 5: Tamil safety speech translates object labels with zero English words', () {
    const VizhiStrings ta = VizhiStrings(VizhiLanguage.tamil);
    const SafetyEvaluation eval = SafetyEvaluation(
      severity: HazardSeverity.p0Immediate,
      interruptSpeech: true,
      haptic: HapticCue.urgentDoubleBurst,
      messageKey: 'stop_very_close',
      objectLabel: 'obstacle',
      observationValid: true,
    );
    final String msg = ta.formatSafetyMessage(eval);
    expect(RegExp(r'[A-Za-z]').hasMatch(msg), isFalse);
    expect(msg.contains('தடை'), isTrue);
  });

  test('Phase 1 Bug 6: Stale frame timestamp fires observation_stale & stall watchdog warns', () {
    const DeterministicSafetyEngine engine = DeterministicSafetyEngine(
      maxStalenessMs: 1500,
    );
    const SceneObservation staleObs = SceneObservation(
      detections: <Detection>[],
      timestampMs: 1000,
      leftLoad: 0,
      rightLoad: 0,
      centerBlocked: false,
      centerProximity: RelativeProximity.unknown,
      primaryHazard: null,
    );
    final SafetyEvaluation eval = engine.evaluate(staleObs, 4000);
    expect(eval.observationValid, isFalse);
    expect(eval.messageKey, 'observation_stale');

    final AssistanceOrchestrator orch = AssistanceOrchestrator();
    final OrchestratedGuidance stall = orch.buildStallGuidance(5000);
    expect(stall.evaluation.messageKey, 'camera_stalled');
    expect(stall.evaluation.interruptSpeech, isTrue);
  });

  test('Phase 3: Template scene description works in English and Tamil with zero English in Tamil', () {
    final AssistanceOrchestrator enOrch =
        AssistanceOrchestrator(language: VizhiLanguage.english);
    enOrch.processDetections(
      <Detection>[
        const Detection(
          classId: 0,
          label: 'person',
          confidence: 0.9,
          box: BoundingBox(left: 0.4, top: 0.2, right: 0.6, bottom: 0.8),
          trackId: 0,
          timestampMs: 1000,
        ),
      ],
      frameTimestampMs: 1000,
      nowMs: 1050,
      inferenceMs: 45,
    );
    expect(enOrch.describeCurrentScene().toLowerCase().contains('person'), isTrue);
    expect(enOrch.diagnostics.p50Ms, 45);

    enOrch.language = VizhiLanguage.tamil;
    final String taScene = enOrch.describeCurrentScene();
    expect(RegExp(r'[A-Za-z]').hasMatch(taScene), isFalse);
    expect(taScene.contains('நபர்'), isTrue);
  });

  test('Phase 2: Adaptive scheduler throttles native FPS on thermalLimited', () {
    final AdaptiveTaskScheduler sched = AdaptiveTaskScheduler();
    sched.selectProfile(const DeviceCapabilities(
      availableMemoryMb: 2000,
      totalMemoryMb: 6144,
      thermalStatus: 3,
      hasGyroscope: true,
      hasAccelerometer: true,
      hasVibrator: true,
    ));
    expect(sched.currentProfile, DeviceProfile.thermalLimited);
    expect(sched.policy.inferenceFrequency, lessThanOrEqualTo(2));
    expect(sched.policy.maxFps, lessThanOrEqualTo(8));
  });

  test('Security: ModelRegistry rejects tampered model bytes', () async {
    const LocalModelRegistry reg = LocalModelRegistry(<ModelMetadata>[
      ModelMetadata(
        id: 'test_model',
        version: '1.0',
        task: 'detect',
        assetPath: 'assets/models/test.tflite',
        sha256: '0000000000000000000000000000000000000000000000000000000000000000',
        license: 'MIT',
        approxMemoryMb: 50,
        platform: 'android',
        languages: <String>['en', 'ta'],
      ),
    ]);
    expect(await reg.verifyModelIntegrity('test_model', <int>[1, 2, 3]), isFalse);
  });

  testWidgets('Accessibility: Home screen renders dedicated Voice Command button', (WidgetTester tester) async {
    await tester.pumpWidget(const VizhiApp(autoGreet: false));
    await tester.pump();
    expect(find.text('VIZHI'), findsOneWidget);
    expect(find.text('Start Vision'), findsOneWidget);
    expect(find.text('Voice Command'), findsOneWidget);
  });
}
