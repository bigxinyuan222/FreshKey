import 'dart:math' as math;

import '../config/beacon_config.dart';
import '../models/anchor.dart';
import '../models/fix.dart';
import '../models/observation.dart';
import 'kalman2d.dart';
import 'path_loss.dart';
import 'rssi_smoother.dart';
import 'trilateration.dart';

/// 单个锚点在当前时刻的状态，供 UI 展示。
class AnchorState {
  const AnchorState({
    required this.anchor,
    required this.rawRssi,
    required this.smoothedRssi,
    required this.distance,
    required this.sigma,
    required this.ageSeconds,
    required this.used,
  });

  final Anchor anchor;
  final int? rawRssi;
  final double? smoothedRssi;
  final double? distance;
  final double? sigma;

  /// 距上次收到该信标广播的秒数
  final double ageSeconds;

  /// 是否参与了本次解算
  final bool used;

  bool get alive => distance != null;
}

class EngineSnapshot {
  const EngineSnapshot({
    required this.fix,
    required this.states,
    required this.method,
    required this.time,
  });

  final PositionFix? fix;
  final List<AnchorState> states;
  final String method;
  final DateTime time;
}

/// 定位引擎：吃进原始观测，吐出滤波后的坐标。
///
/// 观测 -> 平滑 -> 测距 -> 加权最小二乘 -> 卡尔曼 -> PositionFix
class PositioningEngine {
  PositioningEngine({required this.config});

  final BeaconConfig config;

  final Map<String, RssiSmoother> _smoothers = <String, RssiSmoother>{};
  final Map<String, DateTime> _lastSeen = <String, DateTime>{};
  final Set<String> _usedIdentities = <String>{};

  Kalman2D? _kalman;
  DateTime? _lastStep;
  PositionFix? _fix;
  String _method = 'idle';

  void onObservation(BeaconObservation obs) {
    final smoother = _smoothers.putIfAbsent(
      obs.identity,
      () => RssiSmoother(
        window: config.smoothing.window,
        alpha: config.smoothing.emaAlpha,
      ),
    );
    smoother.add(obs.rssi);
    _lastSeen[obs.identity] = obs.timestamp;
  }

  EngineSnapshot step(DateTime now) {
    final dt = _lastStep == null
        ? 0.4
        : now.difference(_lastStep!).inMilliseconds / 1000.0;
    _lastStep = now;

    final ranges = <AnchorRange>[];
    final pending = <_PendingState>[];
    _usedIdentities.clear();

    for (final anchor in config.anchors) {
      final smoother = _smoothers[anchor.identity];
      final seen = _lastSeen[anchor.identity];
      final age = seen == null
          ? double.infinity
          : now.difference(seen).inMilliseconds / 1000.0;
      final smoothed = smoother?.value;

      double? distance;
      double? sigma;

      if (smoothed != null && age <= config.smoothing.maxAgeSeconds) {
        distance = rssiToDistance(
          rssi: smoothed,
          refRssi: anchor.refRssi,
          n: anchor.pathLossExponent,
          biasDb: anchor.biasDb,
        ).clamp(0.2, config.maxRangeMeters).toDouble();

        final rssiSigma = math.max(smoother!.stdDev, 1.5).toDouble();
        sigma = distanceSigma(
          distance: distance,
          rssiSigma: rssiSigma,
          n: anchor.pathLossExponent,
        ).clamp(0.2, 30.0).toDouble();

        // 1 米以内属于近场，对数模型偏差更大：距离越近，不确定度放大越多，
        // 在加权最小二乘里自动压低这条观测的话语权。
        if (distance < 1.0) {
          sigma *= 1.0 + (1.0 - distance);
        }

        ranges.add(AnchorRange(anchor: anchor, distance: distance, sigma: sigma));
      }

      pending.add(_PendingState(
        anchor: anchor,
        rawRssi: smoother?.lastRaw,
        smoothedRssi: smoothed,
        distance: distance,
        sigma: sigma,
        ageSeconds: age,
      ));
    }

    double? mx;
    double? my;
    var varX = 4.0;
    var varY = 4.0;
    var covXY = 0.0;
    var method = ranges.isEmpty ? 'no-signal' : 'idle';

    if (ranges.length >= 3) {
      final solution = Trilateration.solve(ranges);
      if (solution != null) {
        mx = solution.x;
        my = solution.y;
        // 拟合残差越大，说明距离模型和实际偏差越大，按平方放大协方差
        final inflation = math.max(1.0, solution.residual * solution.residual);
        varX = math.max(solution.covX * inflation, 0.05);
        varY = math.max(solution.covY * inflation, 0.05);
        covXY = solution.covXY * inflation;
        method = 'trilateration';
        _usedIdentities.addAll(ranges.map((r) => r.anchor.identity));
      }
    }

    if (mx == null && ranges.isNotEmpty) {
      final solution = Trilateration.centroid(ranges);
      mx = solution.x;
      my = solution.y;
      varX = solution.covX;
      varY = solution.covY;
      covXY = 0;
      method = ranges.length == 1 ? 'single-anchor' : 'centroid';
      _usedIdentities.addAll(ranges.map((r) => r.anchor.identity));
    }

    if (mx != null && my != null) {
      final kalman = _ensureKalman();
      if (!kalman.initialized) {
        kalman.init(mx, my);
      } else {
        final jump = math
            .sqrt(math.pow(kalman.x - mx, 2) + math.pow(kalman.y - my, 2))
            .toDouble();

        if (jump > 15.0) {
          // 观测与滤波状态差得太远，重新初始化优于硬拉
          kalman.init(mx, my);
        } else {
          kalman.predict(dt);
          if (jump > 8.0) {
            varX *= 4.0;
            varY *= 4.0;
          }
          kalman.update(
            zx: mx,
            zy: my,
            varX: varX.clamp(0.04, 400.0).toDouble(),
            varY: varY.clamp(0.04, 400.0).toDouble(),
            covXY: covXY.clamp(-100.0, 100.0).toDouble(),
          );
        }
      }

      _fix = PositionFix(
        x: kalman.x,
        y: kalman.y,
        vx: kalman.vx,
        vy: kalman.vy,
        accuracy: kalman.accuracy,
        method: method,
        anchorCount: ranges.length,
        timestamp: now,
      );
    } else if (_fix != null) {
      _fix = PositionFix(
        x: _fix!.x,
        y: _fix!.y,
        vx: 0,
        vy: 0,
        accuracy: _fix!.accuracy,
        method: _fix!.method,
        anchorCount: 0,
        timestamp: now,
        stale: true,
      );
    }

    _method = method;

    final states = <AnchorState>[
      for (final p in pending)
        AnchorState(
          anchor: p.anchor,
          rawRssi: p.rawRssi,
          smoothedRssi: p.smoothedRssi,
          distance: p.distance,
          sigma: p.sigma,
          ageSeconds: p.ageSeconds,
          used: _usedIdentities.contains(p.anchor.identity),
        ),
    ];

    return EngineSnapshot(
      fix: _fix,
      states: states,
      method: _method,
      time: now,
    );
  }

  Kalman2D _ensureKalman() {
    var kalman = _kalman;
    if (kalman == null) {
      kalman = Kalman2D();
      _kalman = kalman;
    }
    return kalman;
  }

  void reset() {
    for (final s in _smoothers.values) {
      s.reset();
    }
    _lastSeen.clear();
    _usedIdentities.clear();
    _kalman?.reset();
    _fix = null;
    _lastStep = null;
    _method = 'idle';
  }
}

class _PendingState {
  const _PendingState({
    required this.anchor,
    required this.rawRssi,
    required this.smoothedRssi,
    required this.distance,
    required this.sigma,
    required this.ageSeconds,
  });

  final Anchor anchor;
  final int? rawRssi;
  final double? smoothedRssi;
  final double? distance;
  final double? sigma;
  final double ageSeconds;
}
