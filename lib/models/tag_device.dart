/// 扫描到的一枚仓库标签（移动节点）。
///
/// 手机直连模式下，标签本身是被查找的对象；
/// 这里不做二维坐标解算，只保留广播里能拿到的身份、信号与状态信息。
class TagDevice {
  const TagDevice({
    required this.remoteId,
    this.deviceName,
    this.uuid,
    this.major,
    this.minor,
    this.mac,
    required this.rawRssi,
    required this.rssi,
    this.batteryPercent,
    this.txPower,
    this.steps,
    required this.lastSeen,
  });

  /// 出厂固定身份（规格书默认参数）
  static const String knownUuid = 'FDA50693-A4E2-4FB1-AFCF-C6EB07647825';
  static const int knownMajor = 1;
  static const int knownMinor = 2;

  /// BLE 设备标识：Android 为 MAC，iOS 为系统随机 UUID
  final String remoteId;

  /// 广播设备名（扫描响应里的 ASCII 名）
  final String? deviceName;

  /// iBeacon 三要素，解析到厂商数据帧时填充
  final String? uuid;
  final int? major;
  final int? minor;

  /// 回应包里解析出的 MAC（若成功）
  final String? mac;

  /// 最近一帧原始 RSSI，dBm（未平滑）
  final int rawRssi;

  /// 平滑后的 RSSI，dBm；排序与分档都用这个值
  final int rssi;

  /// 电量百分比，解析不到时为 null
  final int? batteryPercent;

  /// 帧内 txPower（1m 参考 RSSI），dBm
  final int? txPower;

  /// 帧内步数（不同固件版本可能在广播里携带）
  final int? steps;

  final DateTime lastSeen;

  /// 是否为本项目已知身份的标签
  bool get isKnownTag =>
      uuid != null &&
      uuid!.toUpperCase() == knownUuid &&
      major == knownMajor &&
      minor == knownMinor;

  /// 列表优先显示的编号：回应包 MAC 优先，否则用系统设备标识
  String get displayId => mac ?? remoteId;

  /// 身份标签：已知标签加前缀，否则显示 major/minor 或编号
  String get identityLabel {
    if (isKnownTag) return '我的标签 · major $major · minor $minor';
    if (major != null && minor != null) return 'major $major · minor $minor';
    return displayId;
  }

  /// 粗信号档位（不是距离）。
  ///
  /// 有帧内参考 RSSI（txPower）时，按相对参考值的 dB 差值分档：
  /// 强 10dB 以上「很近」、持平「近」、低 10dB「中等」、更低「较远」；
  /// 拿不到参考值时回退到通用 RSSI 阈值。
  String get signalTier {
    final ref = txPower;
    if (ref != null) {
      if (rssi >= ref + 10) return '很近';
      if (rssi >= ref) return '近';
      if (rssi >= ref - 10) return '中等';
      return '较远';
    }
    if (rssi >= -55) return '很近';
    if (rssi >= -65) return '近';
    if (rssi >= -75) return '中等';
    return '较远';
  }

  TagDevice copyWith({
    String? deviceName,
    String? uuid,
    int? major,
    int? minor,
    String? mac,
    int? rawRssi,
    int? rssi,
    int? batteryPercent,
    int? txPower,
    int? steps,
    DateTime? lastSeen,
  }) {
    return TagDevice(
      remoteId: remoteId,
      deviceName: deviceName ?? this.deviceName,
      uuid: uuid ?? this.uuid,
      major: major ?? this.major,
      minor: minor ?? this.minor,
      mac: mac ?? this.mac,
      rawRssi: rawRssi ?? this.rawRssi,
      rssi: rssi ?? this.rssi,
      batteryPercent: batteryPercent ?? this.batteryPercent,
      txPower: txPower ?? this.txPower,
      steps: steps ?? this.steps,
      lastSeen: lastSeen ?? this.lastSeen,
    );
  }
}
