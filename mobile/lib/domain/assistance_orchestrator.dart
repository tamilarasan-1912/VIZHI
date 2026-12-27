import 'package:adaptive_scheduler/adaptive_scheduler.dart';
import 'package:contracts/contracts.dart';
import 'package:diagnostics/diagnostics.dart';
import 'package:localization/localization.dart';
import 'package:perception/perception.dart';
import 'package:safety_engine/safety_engine.dart';
import 'package:speech_engine/speech_engine.dart';

class OrchestratedGuidance {
  final SceneObservation observation;
  final SafetyEvaluation evaluation;
  final DistanceEstimate? primaryDistance;
  final String spokenText;
  final bool shouldSpeakNow;

  const OrchestratedGuidance({
    required this.observation,
    required this.evaluation,
    required this.spokenText,
    required this.shouldSpeakNow,
    this.primaryDistance,
  });
}

class AssistanceOrchestrator {
  final ScenePerceptionAnalyzer perception = ScenePerceptionAnalyzer();
  final MathematicalDistanceEstimator distanceEstimator =
      const MathematicalDistanceEstimator();
  final AdaptiveTaskScheduler scheduler = AdaptiveTaskScheduler();
  final DeterministicSafetyEngine safety = const DeterministicSafetyEngine();
  final AnnouncementGate announcementGate = AnnouncementGate();
  final RuntimeDiagnostics diagnostics = RuntimeDiagnostics();

  VizhiLanguage language;
  CameraIntrinsics cameraIntrinsics;
  List<Detection> _latestDetections = <Detection>[];

  AssistanceOrchestrator({
    this.language = VizhiLanguage.english,
    this.cameraIntrinsics = const CameraIntrinsics(),
  });

  void updateCapabilities(DeviceCapabilities caps) {
    scheduler.selectProfile(caps);
  }

  void notifyUserMovedOrTurned() {
    announcementGate.resetForTurn();
  }

  String _formatDetailedWarning(
    SafetyEvaluation eval,
    SceneObservation obs,
    DistanceEstimate? dist,
    VizhiStrings strings,
  ) {
    final Detection? hazard = obs.primaryHazard;
    if (hazard == null ||
        eval.messageKey == 'camera_stalled' ||
        eval.messageKey == 'observation_stale' ||
        eval.messageKey == 'no_known_object_caution' ||
        eval.messageKey == 'drop_off_ahead' ||
        eval.messageKey == 'stairs_ahead') {
      return strings.formatSafetyMessage(eval);
    }

    final String obj = strings.translateLabel(hazard.label);
    final double area = hazard.box.area;
    final String sizeEn = area >= 0.30 ? 'Large' : (area >= 0.12 ? 'Medium' : 'Small');
    final String sizeTa = area >= 0.30 ? 'பெரிய' : (area >= 0.12 ? 'நடுத்தர' : 'சிறிய');

    final String zoneEn = switch (hazard.box.zone) {
      SpatialZone.left => 'slightly to your left',
      SpatialZone.right => 'slightly to your right',
      SpatialZone.center => 'directly ahead',
    };
    final String zoneTa = switch (hazard.box.zone) {
      SpatialZone.left => 'இடதுபுறம்',
      SpatialZone.right => 'வலதுபுறம்',
      SpatialZone.center => 'நேராக முன்னால்',
    };

    final String distStr = dist == null
        ? (strings.isTamil ? 'தொலைவு உறுதியாக இல்லை' : 'distance uncertain')
        : (strings.isTamil ? dist.formatApproxTamil() : dist.formatApproxEnglish());

    // Open-side hint ONLY with mandatory non-guarantee qualifier (Section 4 & 6)
    String openHint = '';
    if (obs.leftLoad + 0.35 < obs.rightLoad) {
      openHint = strings.isTamil
          ? ' இடதுபுறம் சற்று திறந்ததாகத் தெரிகிறது, ஆனால் பாதுகாப்பானதா என்பதை உறுதி செய்ய முடியாது.'
          : ' Your left side appears more open, but I cannot guarantee it is safe.';
    } else if (obs.rightLoad + 0.35 < obs.leftLoad) {
      openHint = strings.isTamil
          ? ' வலதுபுறம் சற்று திறந்ததாகத் தெரிகிறது, ஆனால் பாதுகாப்பானதா என்பதை உறுதி செய்ய முடியாது.'
          : ' Your right side appears more open, but I cannot guarantee it is safe.';
    }

    if (strings.isTamil) {
      final String prefix = eval.severity == HazardSeverity.p0Immediate ? 'நில்லுங்கள். ' : '';
      return '$prefix$zoneTa $distStr $sizeTa $obj இருக்கலாம். வெள்ளைக் கோலால் சரிபாருங்கள்.$openHint';
    }
    final String prefix = eval.severity == HazardSeverity.p0Immediate ? 'Stop. ' : '';
    return '$prefix$sizeEn possible $obj $zoneEn, $distStr. Check with your white cane.$openHint';
  }

  OrchestratedGuidance? processDetections(
    List<Detection> raw, {
    required int frameTimestampMs,
    required int nowMs,
    int? inferenceMs,
    DepthGridEstimate? depthEstimate,
  }) {
    if (!scheduler.shouldProcessFrame(nowMs)) {
      return null;
    }
    if (inferenceMs != null) {
      diagnostics.recordLatencyMs(inferenceMs);
    }

    final SceneObservation obs = perception.analyze(raw, frameTimestampMs, depthEstimate: depthEstimate);
    _latestDetections = obs.detections;
    final SafetyEvaluation eval = safety.evaluate(obs, nowMs);
    final DistanceEstimate? dist = obs.primaryHazard == null
        ? null
        : distanceEstimator.estimate(
            detection: obs.primaryHazard!,
            intrinsics: cameraIntrinsics,
          );

    final VizhiStrings strings = VizhiStrings(language);
    final String safeMsg = safety.sanitizeSpokenText(
      _formatDetailedWarning(eval, obs, dist, strings),
    );
    final bool speakNow = announcementGate.shouldSpeak(
      eval,
      safeMsg,
      nowMs,
      trackId: obs.primaryHazard?.trackId,
    );

    return OrchestratedGuidance(
      observation: obs,
      evaluation: eval,
      primaryDistance: dist,
      spokenText: safeMsg,
      shouldSpeakNow: speakNow,
    );
  }

  OrchestratedGuidance buildStallGuidance(int nowMs) {
    final SafetyEvaluation eval = safety.evaluateStalledCamera();
    final VizhiStrings strings = VizhiStrings(language);
    final String safeMsg = safety.sanitizeSpokenText(
      strings.formatSafetyMessage(eval),
    );
    final bool speakNow = announcementGate.shouldSpeak(eval, safeMsg, nowMs);
    return OrchestratedGuidance(
      observation: const SceneObservation(
        detections: <Detection>[],
        timestampMs: 0,
        leftLoad: 0,
        rightLoad: 0,
        centerBlocked: false,
        centerProximity: RelativeProximity.unknown,
        primaryHazard: null,
      ),
      evaluation: eval,
      spokenText: safeMsg,
      shouldSpeakNow: speakNow,
    );
  }

  String describeCurrentScene() {
    final SceneZoneSummary summary = perception.summarizeZones(_latestDetections);
    final String raw = VizhiStrings(language).formatSceneDescription(summary);
    return safety.sanitizeSpokenText(raw);
  }
}
