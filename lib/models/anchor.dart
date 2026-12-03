/// 一个固定在已知坐标上的信标（锚点）。
class Anchor {
  const Anchor({
    required this.id,
    required this.name,
    required this.protocol,
    required this.x,
    required this.y,
    required this.refRssi,
    required this.pathLossExponent,
    this.biasDb = 0,
    this.uuid,
    this.major,
    this.minor,
    this.namespace,
    this.instance,
    this.mac,
  });

  final String id;
  final String name;

  /// ibeacon / eddystone / mac
  final String protocol;

  /// 平面坐标，单位米
  final double x;
  final double y;

  /// 1 米处的参考 RSSI，必须现场标定
  final double refRssi;

  /// 环境衰减因子 n
  final double pathLossExponent;

  /// 逐信标 RSSI 偏置校正（dB）：有效 RSSI = 实测 RSSI + biasDb
  final double biasDb;

  final String? uuid;
  final int? major;
  final int? minor;
  final String? namespace;
  final String? instance;
  final String? mac;

  /// 与扫描层产出的 identity 严格一致，用于把广播包映射到锚点。
  String get identity {
    switch (protocol) {
      case 'ibeacon':
        return 'ibeacon:${(uuid ?? '').toUpperCase()}:${major ?? 0}:${minor ?? 0}';
      case 'eddystone':
        return 'eddystone:${namespace ?? ''}:${instance ?? ''}';
      default:
        return 'mac:${(mac ?? '').toUpperCase()}';
    }
  }

  factory Anchor.fromJson(
    Map<String, dynamic> json, {
    required double refRssi,
    required double pathLossExponent,
  }) {
    double numOf(String key, double fallback) {
      final v = json[key];
      if (v is num) return v.toDouble();
      return fallback;
    }

    int? intOf(String key) {
      final v = json[key];
      if (v is num) return v.toInt();
      if (v is String) return int.tryParse(v);
      return null;
    }

    return Anchor(
      id: (json['id'] as String?) ?? 'B${json['major'] ?? 0}',
      name: (json['name'] as String?) ?? (json['id'] as String?) ?? '未命名信标',
      protocol: ((json['protocol'] as String?) ?? 'ibeacon').toLowerCase(),
      x: numOf('x', 0),
      y: numOf('y', 0),
      refRssi: numOf('refRssi', refRssi),
      pathLossExponent: numOf('pathLossExponent', pathLossExponent),
      biasDb: numOf('biasDb', 0.0),
      uuid: json['uuid'] as String?,
      major: intOf('major'),
      minor: intOf('minor'),
      namespace: json['namespace'] as String?,
      instance: json['instance'] as String?,
      mac: json['mac'] as String?,
    );
  }
}
