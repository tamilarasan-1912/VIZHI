import 'package:contracts/contracts.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:perception/perception.dart';
import 'package:speech_engine/speech_engine.dart';

void main() {
  group('Section 5: MathematicalDistanceEstimator', () {
    test('computes pinhole distance for known person height', () {
      const MathematicalDistanceEstimator est = MathematicalDistanceEstimator();
      const CameraIntrinsics intrinsics = CameraIntrinsics(
        focalLengthMm: 4.7,
        sensorHeightMm: 5.6,
      );
      const Detection person = Detection(
        classId: 0,
        label: 'person',
        confidence: 0.90,
        box: BoundingBox(left: 0.35, top: 0.25, right: 0.65, bottom: 0.75),
        trackId: 1,
        timestampMs: 1000,
      );

      final DistanceEstimate result =
          est.estimate(detection: person, intrinsics: intrinsics);
      expect(result.meters, isNotNull);
      expect(result.confidence, DistanceConfidence.estimated);
      // (4.7/5.6) * 1.65 / 0.50 ≈ 2.77m
      expect(result.meters!, closeTo(2.77, 0.15));
    });

    test('uses ground-plane geometry for unknown obstacle class', () {
      const MathematicalDistanceEstimator est = MathematicalDistanceEstimator();
      const Detection generic = Detection(
        classId: 0,
        label: 'obstacle',
        confidence: 0.85,
        box: BoundingBox(left: 0.30, top: 0.35, right: 0.70, bottom: 0.85),
        trackId: 2,
        timestampMs: 1000,
      );

      final DistanceEstimate result = est.estimate(detection: generic);
      expect(result.meters, isNotNull);
      expect(result.confidence, DistanceConfidence.lowConfidence);
      expect(result.method, 'ground_plane_geometry');
    });
  });

  group('Section 8: Anti-Spam AnnouncementGate', () {
    test('does not spam same stationary P0 obstacle within 6 seconds', () {
      final AnnouncementGate gate = AnnouncementGate();
      const SafetyEvaluation p0 = SafetyEvaluation(
        severity: HazardSeverity.p0Immediate,
        interruptSpeech: true,
        haptic: HapticCue.urgentDoubleBurst,
        messageKey: 'stop_very_close',
        objectLabel: 'obstacle',
        observationValid: true,
      );

      expect(gate.shouldSpeak(p0, 'Stop...', 10000, trackId: 1), isTrue);
      expect(gate.shouldSpeak(p0, 'Stop...', 12000, trackId: 1), isFalse);
      expect(gate.shouldSpeak(p0, 'Stop...', 14500, trackId: 1), isFalse);
      expect(gate.shouldSpeak(p0, 'Stop...', 16500, trackId: 1), isTrue);
    });
  });

  group('Section 9: BusRouteAssistant', () {
    test('requires 2-frame consensus for 555S and avoids duplicates', () {
      final BusRouteAssistant bus = BusRouteAssistant();
      final BusBoardReading r1 = bus.parseOcrText(
        '555S - Kelambakkam, VIT, Vandalur',
        ocrConfidence: 0.88,
        timestampMs: 1000,
      );
      expect(r1.routeNumber, '555S');
      expect(
        bus.evaluateBusAnnouncement(
          busDetected: true,
          board: r1,
          nowMs: 1000,
          isTamil: false,
        ),
        isNull,
      );
      final String? spoken = bus.evaluateBusAnnouncement(
        busDetected: true,
        board: r1,
        nowMs: 1500,
        isTamil: false,
      );
      expect(spoken, isNotNull);
      expect(spoken!, contains('555S'));
      // Duplicate suppression
      expect(
        bus.evaluateBusAnnouncement(
          busDetected: true,
          board: r1,
          nowMs: 3000,
          isTamil: false,
        ),
        isNull,
      );
    });
  });

  group('Sections 10 & 11: CurrencyTransactionEngine', () {
    test('calculates Rs 500 paid -> 4x100 + 6x10 + 1x10 coin = 470 and rejects Rs 3 coin', () {
      final CurrencyTransactionEngine tx = CurrencyTransactionEngine();
      tx.startTransaction(paidInr: 500, fareInr: 30);
      for (int i = 0; i < 4; i++) {
        tx.addReturnedItem(const CurrencyItem(
          denominationInr: 100,
          kind: CurrencyKind.note,
          confidence: 0.94,
        ));
      }
      for (int i = 0; i < 6; i++) {
        tx.addReturnedItem(const CurrencyItem(
          denominationInr: 10,
          kind: CurrencyKind.note,
          confidence: 0.91,
        ));
      }
      tx.addReturnedItem(const CurrencyItem(
        denominationInr: 10,
        kind: CurrencyKind.coin,
        confidence: 0.90,
      ));
      // Unfamiliar Rs 3 coin from Master Prompt Section 11
      tx.addReturnedItem(const CurrencyItem(
        denominationInr: 3,
        kind: CurrencyKind.coin,
        confidence: 0.95,
      ));

      final CurrencyTransactionSummary summary = tx.summarize();
      expect(summary.totalReturnedInr, 470);
      expect(summary.expectedChangeInr, 470);
      expect(summary.differenceInr, 0);
      expect(summary.unrecognizedDenominations, contains(3));
      expect(summary.hasUncertainty, isTrue);
      expect(
        summary.formatSpokenSummary(isTamil: false),
        contains('470 rupees'),
      );
    });
  });
}
