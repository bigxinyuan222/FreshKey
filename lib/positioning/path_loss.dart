import 'dart:math' as math;

/// 对数距离路径损耗模型：
/// RSSI(d) = RSSI(d0) - 10·n·log10(d/d0)，d0 = 1m
///
/// 由上式反解距离：
/// d = 10 ^ ((RSSI(d0) - RSSI) / (10·n))
///
/// biasDb 是逐信标的 RSSI 偏置校正：有效 RSSI = 实测 RSSI + biasDb。
/// 同一台手机对不同信标的读数存在系统性偏移，标定后把残差常数项写在这里。
double rssiToDistance({
  required double rssi,
  required double refRssi,
  required double n,
  double biasDb = 0,
}) {
  final effectiveRssi = rssi + biasDb;
  final safeN = n <= 0.5 ? 2.0 : n;
  return math.pow(10.0, (refRssi - effectiveRssi) / (10.0 * safeN)).toDouble();
}

/// 由距离反推预期 RSSI，用于标定后的残差核对。
double expectedRssi({
  required double distance,
  required double refRssi,
  required double n,
  double biasDb = 0,
}) {
  final safeN = n <= 0.5 ? 2.0 : n;
  final d = distance <= 0.05 ? 0.05 : distance;
  return refRssi - 10.0 * safeN * (math.log(d) / math.ln10) - biasDb;
}

/// 由 RSSI 的抖动推导距离的标准差（误差传播）。
///
/// d(RSSI) 对 RSSI 求导：dd/dRSSI = -d·ln10 / (10·n)
/// 因此 σ_d ≈ d·ln10 / (10·n)·σ_RSSI
double distanceSigma({
  required double distance,
  required double rssiSigma,
  required double n,
}) {
  final safeN = n <= 0.5 ? 2.0 : n;
  return distance * (math.ln10 / 10.0) * rssiSigma / safeN;
}

/// 两点拟合结果。
class PathLossFit {
  const PathLossFit({required this.n, required this.refRssi});

  /// 环境衰减因子
  final double n;

  /// 1 米处参考 RSSI
  final double refRssi;
}

/// 两点标定：在两个已知距离 d1、d2 处分别采到 RSSI 均值 r1、r2，
/// 联立模型同时解出 n 和 refRssi。
///
/// 两式相减消去 refRssi：
///   r1 - r2 = 10·n·(log10 d2 - log10 d1)
///   n = (r1 - r2) / (10·(log10 d2 - log10 d1))
/// 再代回原式：
///   refRssi = r1 + 10·n·log10(d1)
PathLossFit fitTwoPoints({
  required double d1,
  required double r1,
  required double d2,
  required double r2,
}) {
  if (d1 <= 0 || d2 <= 0) {
    throw ArgumentError('距离必须大于 0 米');
  }

  final l1 = math.log(d1) / math.ln10;
  final l2 = math.log(d2) / math.ln10;
  final denom = 10.0 * (l2 - l1);

  if (denom.abs() < 1e-6) {
    throw ArgumentError('两个标定距离不能相同');
  }

  final n = (r1 - r2) / denom;
  final refRssi = r1 + 10.0 * n * l1;

  return PathLossFit(n: n, refRssi: refRssi);
}
