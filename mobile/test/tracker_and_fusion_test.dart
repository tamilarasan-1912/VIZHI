import 'package:contracts/contracts.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:perception/perception.dart';
import 'package:safety_engine/safety_engine.dart';

void main() {
  group('KalmanIouTracker (#4)', () {
    test('preserves persistent trackId across 2-frame brief occlusion', () {
      final KalmanIouTracker tracker = KalmanIouTracker(maxMissedFrames: 4);

      final List<Detection> f1 = tracker.update(
        const <Detection>[
          Detection(
            classId: 0,
            label: 'person',
            confidence: 0.90,
            box: BoundingBox(left: 0.40, top: 0.30, right: 0.55, bottom: 0.65),
            trackId: 0,
            timestampMs: 1000,
          ),
        ],
        frameTimestampMs: 1000,
      );
      expect(f1.length, 1);
      final int initialId = f1.first.trackId;

      // 2 occluded/dropped frames
      tracker.update(const <Detection>[], frameTimestampMs: 1100);
      tracker.update(const <Detection>[], frameTimestampMs: 1200);
      expect(tracker.activeTrackCount, 1);

      // Reappears nearby
      final List<Detection> f4 = tracker.update(
        const <Detection>[
          Detection(
            classId: 0,
            label: 'person',
            confidence: 0.88,
            box: BoundingBox(left: 0.41, top: 0.29, right: 0.56, bottom: 0.66),
            trackId: 0,
            timestampMs: 1300,
          ),
        ],
        frameTimestampMs: 1300,
      );
      expect(f4.length, 1);
      expect(f4.first.trackId, initialId);
    });

    test('detects approaching hazard and escalates nearby to P0 immediate', () {
      final ScenePerceptionAnalyzer analyzer = ScenePerceptionAnalyzer();
      const DeterministicSafetyEngine safety = DeterministicSafetyEngine();

      // Frame 1: height = 0.28 (nearby)
      analyzer.analyze(
        const <Detection>[
          Detection(
            classId: 0,
            label: 'person',
            confidence: 0.90,
            box: BoundingBox(left: 0.40, top: 0.36, right: 0.60, bottom: 0.64),
            trackId: 0,
            timestampMs: 1000,
          ),
        ],
        1000,
      );

      // Frame 2 (300ms later): height = 0.38 -> growing rapidly (~0.33/sec)
      final SceneObservation obs2 = analyzer.analyze(
        const <Detection>[
          Detection(
            classId: 0,
            label: 'person',
            confidence: 0.91,
            box: BoundingBox(left: 0.38, top: 0.31, right: 0.62, bottom: 0.69),
            trackId: 0,
            timestampMs: 1300,
          ),
        ],
        1300,
      );

      expect(obs2.primaryHazard?.motionState, TrackMotionState.approaching);
      final SafetyEvaluation eval = safety.evaluate(obs2, 1320);
      expect(eval.severity, HazardSeverity.p0Immediate);
      expect(eval.interruptSpeech, isTrue);
    });
  });

  group('DepthSegmentationFusion (#5)', () {
    test('triggers P0 drop-off warning when depth shows sudden downward cliff', () {
      final DepthSegmentationFusion fusion = DepthSegmentationFusion();
      const DeterministicSafetyEngine safety = DeterministicSafetyEngine();

      // 6x6 synthetic inverse depth: top/middle far (0.1), bottom close (0.95)
      final List<double> depthMap = List<double>.generate(36, (int idx) {
        final int y = idx ~/ 6;
        return y >= 4 ? 0.95 : 0.10;
      });

      final DepthGridEstimate est = fusion.processDepthMap(
        rawInverseDepth: depthMap,
        width: 6,
        height: 6,
        timestampMs: 2000,
      );
      expect(est.dropOffDetected, isTrue);

      final SceneObservation obs = SceneObservation(
        detections: const <Detection>[],
        timestampMs: 2000,
        leftLoad: 0.0,
        rightLoad: 0.0,
        centerBlocked: false,
        centerProximity: RelativeProximity.unknown,
        primaryHazard: null,
        depthEstimate: est,
      );

      final SafetyEvaluation eval = safety.evaluate(obs, 2050);
      expect(eval.severity, HazardSeverity.p0Immediate);
      expect(eval.haptic, HapticCue.dropOffWarning);
      expect(eval.messageKey, 'drop_off_ahead');
    });
  });
}
