import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:contracts/contracts.dart';
import 'package:flutter/services.dart';

typedef Brain2Map = Map<String, dynamic>;

class TrackedSceneObject {
  final int id;
  String label;
  double cx;
  double cy;
  double height;
  double distanceM;
  double closingSpeedMps;
  double vx;
  int lastSeenMs;
  int framesSeen;

  TrackedSceneObject({
    required this.id,
    required this.label,
    required this.cx,
    required this.cy,
    required this.height,
    required this.distanceM,
    required this.lastSeenMs,
    this.closingSpeedMps = 0.0,
    this.vx = 0.0,
    this.framesSeen = 1,
  });

  String get zone {
    if (cx < 0.35) return 'left';
    if (cx > 0.65) return 'right';
    return 'ahead';
  }

  String get motionLabel {
    if (framesSeen < 2) return 'stationary';
    if (closingSpeedMps > 0.35) return 'approaching';
    if (closingSpeedMps < -0.35) return 'moving away';
    if (vx.abs() > 0.06) return vx > 0 ? 'crossing right' : 'crossing left';
    return 'stationary';
  }

  int? get etaSeconds {
    if (closingSpeedMps <= 0.35) return null;
    final double secs = distanceM / closingSpeedMps;
    if (secs < 1.0 || secs > 20.0) return null;
    return secs.round();
  }
}

class SceneMotionTracker {
  final List<TrackedSceneObject> _tracks = <TrackedSceneObject>[];
  int _nextId = 1;

  double _estimateDistanceMeters(String label, double boxHeight) {
    final double h = boxHeight.clamp(0.06, 0.95);
    final String low = label.toLowerCase();
    double scale = 1.45;
    if (low.contains('person')) scale = 1.65;
    if (low.contains('car') || low.contains('bus') || low.contains('truck')) scale = 2.2;
    if (low.contains('motorcycle') || low.contains('bicycle')) scale = 1.5;
    return (scale / h).clamp(0.7, 25.0);
  }

  void update(List<Detection> detections, int nowMs) {
    final Set<int> matchedIds = <int>{};
    for (final Detection d in detections) {
      if (d.confidence < 0.45) continue;
      final double cx = (d.box.left + d.box.right) * 0.5;
      final double cy = (d.box.top + d.box.bottom) * 0.5;
      final double h = (d.box.bottom - d.box.top).abs().clamp(0.05, 1.0);
      final double estDist = _estimateDistanceMeters(d.label, h);

      TrackedSceneObject? best;
      double bestScore = 0.28;
      for (final TrackedSceneObject t in _tracks) {
        if (matchedIds.contains(t.id) || t.label != d.label) continue;
        final double dist2d = math.sqrt(math.pow(t.cx - cx, 2) + math.pow(t.cy - cy, 2));
        if (dist2d < bestScore) {
          bestScore = dist2d;
          best = t;
        }
      }

      if (best != null) {
        final double dt = ((nowMs - best.lastSeenMs) / 1000.0).clamp(0.08, 3.0);
        final double rawClosing = (best.distanceM - estDist) / dt;
        final double rawVx = (cx - best.cx) / dt;
        best.closingSpeedMps = (best.closingSpeedMps * 0.55) + (rawClosing * 0.45);
        best.vx = (best.vx * 0.55) + (rawVx * 0.45);
        best.cx = cx;
        best.cy = cy;
        best.height = h;
        best.distanceM = (best.distanceM * 0.4) + (estDist * 0.6);
        best.lastSeenMs = nowMs;
        best.framesSeen += 1;
        matchedIds.add(best.id);
      } else {
        final TrackedSceneObject created = TrackedSceneObject(
          id: _nextId++,
          label: d.label,
          cx: cx,
          cy: cy,
          height: h,
          distanceM: estDist,
          lastSeenMs: nowMs,
        );
        _tracks.add(created);
        matchedIds.add(created.id);
      }
    }
    _tracks.removeWhere((TrackedSceneObject t) => (nowMs - t.lastSeenMs) > 2200);
  }

  String buildMotionSummary() {
    if (_tracks.isEmpty) return 'Path ahead looks open; no moving objects tracked.';
    final List<TrackedSceneObject> sorted = List<TrackedSceneObject>.from(_tracks)
      ..sort((TrackedSceneObject a, TrackedSceneObject b) => a.distanceM.compareTo(b.distanceM));
    final List<String> parts = <String>[];
    bool leftBlocked = false;
    bool centerBlocked = false;
    bool rightBlocked = false;

    for (final TrackedSceneObject t in sorted.take(4)) {
      if (t.distanceM < 4.5) {
        if (t.zone == 'left') leftBlocked = true;
        if (t.zone == 'ahead') centerBlocked = true;
        if (t.zone == 'right') rightBlocked = true;
      }
      final int? eta = t.etaSeconds;
      final String etaStr = eta != null ? ', ETA ~${eta}s' : '';
      parts.add('${t.label} ${t.zone} ${t.distanceM.toStringAsFixed(1)}m (${t.motionLabel}$etaStr)');
    }

    String clearHint = 'center looks open';
    if (centerBlocked && !rightBlocked) {
      clearHint = 'right side looks clearer';
    } else if (centerBlocked && !leftBlocked) {
      clearHint = 'left side looks clearer';
    } else if (centerBlocked && leftBlocked && rightBlocked) {
      clearHint = 'tight space ahead, slow down';
    }
    return '${parts.join("; ")}. Clearance: $clearHint.';
  }

  String buildOfflineHumanFallback(bool isTamil) {
    if (_tracks.isEmpty) {
      return isTamil
          ? '\u0BAE\u0BC1\u0BA9\u0BCD\u0BA9\u0BBE\u0BB2\u0BCD \u0BA4\u0BC6\u0BB3\u0BBF\u0BB5\u0BBE\u0B95 \u0B89\u0BB3\u0BCD\u0BB3\u0BA4\u0BC1. \u0BA8\u0BBF\u0BA4\u0BBE\u0BA9\u0BAE\u0BBE\u0B95 \u0BA8\u0B9F\u0B95\u0BCD\u0B95\u0BB2\u0BBE\u0BAE\u0BCD.'
          : 'Path ahead looks clear right now. Walk steadily with your cane.';
    }
    final TrackedSceneObject closest = _tracks.reduce(
      (TrackedSceneObject a, TrackedSceneObject b) => a.distanceM <= b.distanceM ? a : b,
    );
    final int? eta = closest.etaSeconds;
    if (eta != null) {
      return isTamil
          ? '${closest.label} \u0B89\u0B99\u0BCD\u0B95\u0BB3\u0BC8 \u0BA8\u0BCB\u0B95\u0BCD\u0B95\u0BBF \u0BB5\u0BB0\u0BC1\u0B95\u0BBF\u0BB1\u0BA4\u0BC1, \u0B9A\u0BC1\u0BAE\u0BBE\u0BB0\u0BCD $eta \u0BB5\u0BBF\u0BA8\u0BBE\u0B9F\u0BBF\u0BAF\u0BBF\u0BB2\u0BCD \u0B95\u0B9F\u0BA8\u0BCD\u0BA4\u0BC1 \u0B9A\u0BC6\u0BB2\u0BCD\u0BB2\u0BC1\u0BAE\u0BCD.'
          : '${closest.label} is coming toward you on the ${closest.zone}, about $eta seconds away. Hold steady for a moment.';
    }
    return isTamil
        ? '${closest.label} ${closest.distanceM.toStringAsFixed(1)} \u0BAE\u0BC0\u0B9F\u0BCD\u0B9F\u0BB0\u0BCD \u0BA4\u0BC2\u0BB0\u0BA4\u0BCD\u0BA4\u0BBF\u0BB2\u0BCD \u0B89\u0BB3\u0BCD\u0BB3\u0BA4\u0BC1.'
        : '${closest.label} is ${closest.zone}, about ${closest.distanceM.toStringAsFixed(1)} meters away.';
  }
}

class CompanionGuideController {
  static const MethodChannel _deviceChannel = MethodChannel('com.vizhi.app/device');
  Timer? _proactiveTimer;
  bool active = false;
  bool _inFlight = false;

  Future<void> reset() async {
    try {
      await _deviceChannel.invokeMethod('resetCompanionGuide');
    } catch (_) {}
  }

  void startLoop({
    required Future<void> Function() onProactiveTick,
    Duration interval = const Duration(milliseconds: 4500),
  }) {
    active = true;
    _proactiveTimer?.cancel();
    _proactiveTimer = Timer.periodic(interval, (_) {
      if (!active || _inFlight) return;
      onProactiveTick();
    });
  }

  void stopLoop() {
    active = false;
    _proactiveTimer?.cancel();
    _proactiveTimer = null;
  }

  Future<Brain2Map> queryBrain2({
    required Uint8List imageBytes,
    required String userMessage,
    required String motionSummary,
    required String languageCode,
    required bool isProactiveTick,
  }) async {
    if (_inFlight) {
      return <String, dynamic>{'ok': true, 'silent': true, 'reply': ''};
    }
    _inFlight = true;
    try {
      final dynamic raw = await _deviceChannel.invokeMethod('askCompanionGuide', <String, dynamic>{
        'imageBytes': imageBytes,
        'userMessage': userMessage,
        'motionSummary': motionSummary,
        'languageCode': languageCode,
        'isProactiveTick': isProactiveTick,
      });
      if (raw is Map) {
        return Map<String, dynamic>.from(raw);
      }
      return <String, dynamic>{'ok': false, 'reason': 'bad_response', 'reply': ''};
    } catch (e) {
      return <String, dynamic>{'ok': false, 'reason': e.toString(), 'reply': ''};
    } finally {
      _inFlight = false;
    }
  }

  void dispose() {
    stopLoop();
  }
}