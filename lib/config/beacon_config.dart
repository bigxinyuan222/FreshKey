import '../models/anchor.dart';

/// 平面尺寸（米）。
class PlanSize {
  const PlanSize({required this.width, required this.height});

  final double width;
  final double height;
}

/// RSSI 平滑参数。
class SmoothingConfig {
  const SmoothingConfig({
    this.window = 12,
    this.emaAlpha = 0.25,
    this.maxAgeSeconds = 3.0,
  });

  /// 滑动窗口长度（原始样本数）
  final int window;

  /// 指数滑动平均系数
  final double emaAlpha;

  /// 超过这个时间没收到该信标的广播，就认为它失效
  final double maxAgeSeconds;
}

/// 整个定位现场的配置：平面尺寸 + 锚点坐标 + 平滑参数。
class BeaconConfig {
  const BeaconConfig({
    required this.plan,
    required this.anchors,
    required this.smoothing,
    required this.maxRangeMeters,
  });

  final PlanSize plan;
  final List<Anchor> anchors;
  final SmoothingConfig smoothing;
  final double maxRangeMeters;

  Anchor? anchorByIdentity(String identity) {
    for (final a in anchors) {
      if (a.identity == identity) return a;
    }
    return null;
  }

  factory BeaconConfig.fromJson(Map<String, dynamic> json) {
    final planJson = (json['plan'] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{};
    final smoothingJson =
        (json['smoothing'] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{};
    final defaults =
        (json['defaults'] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{};

    final defaultRefRssi = (defaults['refRssi'] as num?)?.toDouble() ?? -59.0;
    final defaultN = (defaults['pathLossExponent'] as num?)?.toDouble() ?? 2.6;

    final anchorList = (json['anchors'] as List?) ?? const <dynamic>[];
    final anchors = <Anchor>[
      for (final item in anchorList)
        if (item is Map)
          Anchor.fromJson(
            item.cast<String, dynamic>(),
            refRssi: defaultRefRssi,
            pathLossExponent: defaultN,
          ),
    ];

    return BeaconConfig(
      plan: PlanSize(
        width: (planJson['width'] as num?)?.toDouble() ?? 10.0,
        height: (planJson['height'] as num?)?.toDouble() ?? 10.0,
      ),
      anchors: anchors,
      smoothing: SmoothingConfig(
        window: (smoothingJson['window'] as num?)?.toInt() ?? 12,
        emaAlpha: (smoothingJson['emaAlpha'] as num?)?.toDouble() ?? 0.25,
        maxAgeSeconds: (smoothingJson['maxAgeSeconds'] as num?)?.toDouble() ?? 3.0,
      ),
      maxRangeMeters: (json['maxRangeMeters'] as num?)?.toDouble() ?? 15.0,
    );
  }
}
