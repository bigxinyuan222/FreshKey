import 'dart:math' as math;

import '../models/anchor.dart';

/// 一个锚点的测距结果。
class AnchorRange {
  const AnchorRange({
    required this.anchor,
    required this.distance,
    required this.sigma,
  });

  final Anchor anchor;
  final double distance;

  /// 距离的标准差（米），用来定权
  final double sigma;
}

/// 平面解算结果。
class PlanarSolution {
  const PlanarSolution({
    required this.x,
    required this.y,
    required this.covX,
    required this.covY,
    required this.covXY,
    required this.residual,
    required this.count,
  });

  final double x;
  final double y;
  final double covX;
  final double covY;
  final double covXY;

  /// 解算出的点到各圆的平均距离偏差（米），反映拟合质量
  final double residual;

  /// 参与解算的锚点数量
  final int count;
}

class Trilateration {
  /// 加权最小二乘三边定位。
  ///
  /// 以 (x - x_i)^2 + (y - y_i)^2 = d_i^2 为基础，
  /// 逐条与参考锚点 r 的方程相减，消掉二次项，得到线性方程：
  ///   2(x_i - x_r) x + 2(y_i - y_r) y
  ///     = (x_i^2 - x_r^2) + (y_i^2 - y_r^2) + (d_r^2 - d_i^2)
  /// 再用权重 w_i = 1 / (σ_i^2 + σ_r^2) 做加权最小二乘。
  static PlanarSolution? solve(List<AnchorRange> ranges) {
    if (ranges.length < 3) return null;

    // 参考锚点取权重最大的那一个，减少右端项的误差放大
    final ref = _maxWeight(ranges);

    var a11 = 0.0, a12 = 0.0, a22 = 0.0, b1 = 0.0, b2 = 0.0;
    var used = 0;

    for (final r in ranges) {
      if (identical(r, ref)) continue;

      final dx = r.anchor.x - ref.anchor.x;
      final dy = r.anchor.y - ref.anchor.y;
      if (dx.abs() < 1e-9 && dy.abs() < 1e-9) continue;

      final rhs = (r.anchor.x * r.anchor.x - ref.anchor.x * ref.anchor.x) +
          (r.anchor.y * r.anchor.y - ref.anchor.y * ref.anchor.y) +
          (ref.distance * ref.distance - r.distance * r.distance);

      final variance = r.sigma * r.sigma + ref.sigma * ref.sigma;
      final w = variance <= 1e-6 ? 1e6 : 1.0 / variance;

      a11 += 4.0 * w * dx * dx;
      a12 += 4.0 * w * dx * dy;
      a22 += 4.0 * w * dy * dy;
      b1 += 2.0 * w * dx * rhs;
      b2 += 2.0 * w * dy * rhs;
      used++;
    }

    if (used < 2) return null;

    final det = a11 * a22 - a12 * a12;
    // 三个锚点近似共线时，法方程接近奇异，解不可信
    if (det.abs() < 1e-6) return null;

    final x = (a22 * b1 - a12 * b2) / det;
    final y = (a11 * b2 - a12 * b1) / det;
    if (!x.isFinite || !y.isFinite) return null;

    final covX = a22 / det;
    final covY = a11 / det;
    final covXY = -a12 / det;

    var residualAcc = 0.0;
    for (final r in ranges) {
      final d = math.sqrt(math.pow(x - r.anchor.x, 2) + math.pow(y - r.anchor.y, 2));
      residualAcc += (d - r.distance).abs();
    }
    final residual = residualAcc / ranges.length;

    return PlanarSolution(
      x: x,
      y: y,
      covX: covX.isFinite ? covX : 25.0,
      covY: covY.isFinite ? covY : 25.0,
      covXY: covXY.isFinite ? covXY : 0.0,
      residual: residual,
      count: used + 1,
    );
  }

  /// 少于 3 个锚点时的降级方案：按 1/d^2 加权的质心。
  static PlanarSolution centroid(List<AnchorRange> ranges) {
    var sumW = 0.0, sx = 0.0, sy = 0.0;
    for (final r in ranges) {
      final d = r.distance < 0.3 ? 0.3 : r.distance;
      final w = 1.0 / (d * d);
      sumW += w;
      sx += w * r.anchor.x;
      sy += w * r.anchor.y;
    }
    if (sumW <= 0) {
      return PlanarSolution(
        x: ranges.first.anchor.x,
        y: ranges.first.anchor.y,
        covX: 25,
        covY: 25,
        covXY: 0,
        residual: 0,
        count: ranges.length,
      );
    }
    final x = sx / sumW;
    final y = sy / sumW;

    var vx = 0.0, vy = 0.0;
    for (final r in ranges) {
      final d = r.distance < 0.3 ? 0.3 : r.distance;
      final w = 1.0 / (d * d);
      vx += w * math.pow(x - r.anchor.x, 2) / sumW;
      vy += w * math.pow(y - r.anchor.y, 2) / sumW;
    }

    return PlanarSolution(
      x: x,
      y: y,
      covX: math.max(vx, 2.0),
      covY: math.max(vy, 2.0),
      covXY: 0,
      residual: 0,
      count: ranges.length,
    );
  }

  static AnchorRange _maxWeight(List<AnchorRange> ranges) {
    var best = ranges.first;
    for (final r in ranges) {
      if (r.sigma < best.sigma) best = r;
    }
    return best;
  }
}
