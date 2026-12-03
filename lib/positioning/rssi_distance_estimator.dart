import 'dart:math' as math;

import 'path_loss.dart' show fitTwoPoints;

enum DistanceTrend { approaching, receding, steady, unknown }

enum MeasurementQuality { warmingUp, stable, unstable }

/// 对数路径损耗模型参数；默认值只是通用示意，并非设备精度承诺。
class DistanceCalibration {
  const DistanceCalibration({
    this.refRssi = -60,
    this.pathLossExponent = 2,
    this.isCalibrated = false,
  });

  final double refRssi;
  final double pathLossExponent;
  final bool isCalibrated;

  /// 为室内 BLE 测距设置保守的模型适用范围，不表示环境必然符合模型。
  bool get isValid =>
      refRssi.isFinite &&
      refRssi >= -110 &&
      refRssi <= -15 &&
      pathLossExponent.isFinite &&
      pathLossExponent >= 0.8 &&
      pathLossExponent <= 6;

  /// 两点静止采样标定。每点至少 20 个有效 RSSI；无效读数不计数。
  ///
  /// 先检查未经修剪的原始波动和首尾漂移，再取 20% 双侧修剪均值。
  /// 因此少量中等异常不会主导拟合，但不能借修剪掩盖不稳定采样。
  static DistanceCalibration fit({
    required List<int> nearSamples,
    required List<int> farSamples,
    double nearDistance = 1,
    double farDistance = 3,
  }) {
    if (!nearDistance.isFinite ||
        !farDistance.isFinite ||
        nearDistance <= 0 ||
        farDistance <= nearDistance) {
      throw ArgumentError('标定距离必须有限且大于零，远点必须比近点更远，不能相同');
    }
    final logSeparation = math.log(farDistance) - math.log(nearDistance);
    if (!logSeparation.isFinite || logSeparation <= 1e-6) {
      throw ArgumentError('两个标定距离太接近，请拉开距离后重新采样');
    }
    final nearRssi = _calibrationRepresentative(nearSamples, '近点');
    final farRssi = _calibrationRepresentative(farSamples, '远点');
    if (nearRssi - farRssi < 3) {
      throw ArgumentError('远点 RSSI 应明显衰减（至少 3 dB），当前无衰减或反向衰减');
    }
    final fit = fitTwoPoints(
      d1: nearDistance,
      r1: nearRssi,
      d2: farDistance,
      r2: farRssi,
    );
    final result = DistanceCalibration(
      refRssi: fit.refRssi,
      pathLossExponent: fit.n,
      isCalibrated: true,
    );
    if (!result.isValid) {
      throw ArgumentError('标定结果超出合理范围：参考 RSSI 应为 -110 至 -15 dBm，路径损耗指数应为 0.8 至 6');
    }
    return result;
  }
}

class DistanceEstimate {
  const DistanceEstimate({
    required this.rawRssi,
    required this.sampleCount,
    required this.filteredRssi,
    required this.distanceMeters,
    required this.lowerMeters,
    required this.upperMeters,
    required this.rssiStdDev,
    required this.trend,
    required this.quality,
  });

  final int rawRssi;

  /// reset 或更新标定以来接受的有效样本总数，不是窗口长度。
  final int sampleCount;
  final double filteredRssi;
  final double distanceMeters;

  /// 滤波 RSSI ± max(2 dB, 原始窗口标准差) 映射的范围。
  /// 不是置信区间或总误差界限，不包含遮挡、多径和模型偏差。
  final double lowerMeters;
  final double upperMeters;
  final double rssiStdDev;
  final DistanceTrend trend;
  final MeasurementQuality quality;
}

/// 面向约 1 Hz BLE RSSI 的短窗口估计，不适用于 UWB 级精度要求。
///
/// 仅保留最近 15 个有效样本。先 5 点中值，再自适应 EMA；大幅持续
/// 变化提高 EMA 权重，不采用会让持续移动永久冻结的离群拒绝规则。
class RssiDistanceEstimator {
  RssiDistanceEstimator({
    DistanceCalibration calibration = const DistanceCalibration(),
  }) : _calibration = calibration {
    _validateCalibration(calibration);
  }

  static const int _windowSize = 15;
  final List<int> _samples = <int>[];
  DistanceCalibration _calibration;
  DistanceEstimate? _estimate;
  double? _filtered;
  int _sampleCount = 0;

  DistanceCalibration get calibration => _calibration;
  DistanceEstimate? get estimate => _estimate;

  /// 无效 RSSI 返回 false，完全不改变状态；前四个有效样本尚无估计。
  bool addSample(int rssi) {
    if (!_isValidRssi(rssi)) return false;
    _sampleCount++;
    _samples.add(rssi);
    if (_samples.length > _windowSize) _samples.removeAt(0);
    if (_samples.length < 5) return true;

    final median = _median(_samples.sublist(_samples.length - 5));
    final previous = _filtered;
    if (previous == null) {
      _filtered = median;
    } else {
      final alpha = (median - previous).abs() >= 6 ? 0.65 : 0.3;
      _filtered = previous + alpha * (median - previous);
    }
    final filtered = _filtered!;
    final sigma = _standardDeviation(_samples);
    final noise = math.max(2.0, sigma);
    _estimate = DistanceEstimate(
      rawRssi: rssi,
      sampleCount: _sampleCount,
      filteredRssi: filtered,
      distanceMeters: _distance(filtered),
      lowerMeters: _distance(filtered + noise),
      upperMeters: _distance(filtered - noise),
      rssiStdDev: sigma,
      trend: _trend(),
      // 不用滤波后的平滑外观掩盖实际信号波动。
      quality: sigma > 4.5
          ? MeasurementQuality.unstable
          : (_sampleCount < 10
              ? MeasurementQuality.warmingUp
              : MeasurementQuality.stable),
    );
    return true;
  }

  void reset() {
    _samples.clear();
    _sampleCount = 0;
    _filtered = null;
    _estimate = null;
  }

  /// 先验证再替换；清空旧窗口，避免混用新旧标定的历史结果。
  void updateCalibration(DistanceCalibration value) {
    _validateCalibration(value);
    _calibration = value;
    reset();
  }

  DistanceTrend _trend() {
    if (_samples.length < 10) return DistanceTrend.unknown;
    final first = _median(_samples.sublist(0, 5));
    final last = _median(_samples.sublist(_samples.length - 5));
    final delta = last - first;
    if (delta >= 2.5) return DistanceTrend.approaching;
    if (delta <= -2.5) return DistanceTrend.receding;
    return DistanceTrend.steady;
  }

  double _distance(double rssi) {
    final exponent =
        ((_calibration.refRssi - rssi) / (10 * _calibration.pathLossExponent))
            .clamp(-3.0, 6.0)
            .toDouble();
    // 仅作数值保护：0.001 至 1,000,000 米，极大值不是可信测距。
    return math.pow(10.0, exponent).toDouble();
  }
}

bool _isValidRssi(int rssi) => rssi >= -110 && rssi <= -15;

void _validateCalibration(DistanceCalibration value) {
  if (!value.isValid) {
    throw ArgumentError('无效标定：参数必须有限，参考 RSSI 为 -110 至 -15 dBm，路径损耗指数为 0.8 至 6');
  }
}

double _median(List<int> values) {
  final sorted = List<int>.of(values)..sort();
  final middle = sorted.length ~/ 2;
  return sorted.length.isOdd
      ? sorted[middle].toDouble()
      : (sorted[middle - 1] + sorted[middle]) / 2;
}

double _standardDeviation(List<int> values) {
  final mean =
      values.fold<double>(0, (sum, value) => sum + value) / values.length;
  final variance = values.fold<double>(
        0,
        (sum, value) => sum + (value - mean) * (value - mean),
      ) /
      values.length;
  return math.sqrt(variance);
}

double _calibrationRepresentative(List<int> samples, String label) {
  final valid = samples.where(_isValidRssi).toList();
  if (valid.length < 20) {
    throw ArgumentError('$label 至少需要 20 个有效 RSSI 样本（-110 至 -15 dBm）');
  }
  final sorted = List<int>.of(valid)..sort();
  final tail = valid.length ~/ 3;
  final drift = (_median(valid.sublist(0, tail)) -
          _median(valid.sublist(valid.length - tail)))
      .abs();
  final centralSpread = sorted[((sorted.length - 1) * 0.9).floor()] -
      sorted[((sorted.length - 1) * 0.1).floor()];
  if (_standardDeviation(valid) > 4.5 || centralSpread > 10 || drift > 5) {
    throw ArgumentError('$label 原始 RSSI 波动过大或持续漂移，请保持静止并重新采样');
  }
  final trim = sorted.length ~/ 5;
  final kept = sorted.sublist(trim, sorted.length - trim);
  return kept.fold<double>(0, (sum, value) => sum + value) / kept.length;
}
