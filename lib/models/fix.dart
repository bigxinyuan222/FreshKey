import 'dart:math' as math;

/// 某一时刻输出的定位结果（融合滤波之后）。
class PositionFix {
  const PositionFix({
    required this.x,
    required this.y,
    required this.vx,
    required this.vy,
    required this.accuracy,
    required this.method,
    required this.anchorCount,
    required this.timestamp,
    this.stale = false,
  });

  final double x;
  final double y;

  /// 速度估计，m/s（卡尔曼的状态量，可用于判断是否在走动）
  final double vx;
  final double vy;

  /// 1σ 不确定度，米
  final double accuracy;

  /// trilateration / centroid / none
  final String method;
  final int anchorCount;
  final DateTime timestamp;

  /// true 表示信号已经断了，显示的是最后已知位置
  final bool stale;

  /// 速度大小，m/s
  double get speed => math.sqrt(vx * vx + vy * vy).toDouble();
}
