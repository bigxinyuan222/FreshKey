/// 一次扫描到某信标广播的记录。
class BeaconObservation {
  const BeaconObservation({
    required this.identity,
    required this.rssi,
    required this.timestamp,
    this.deviceName,
  });

  final String identity;

  /// dBm，负数
  final int rssi;
  final DateTime timestamp;
  final String? deviceName;

  @override
  String toString() => '$identity  rssi=$rssi  at ${timestamp.toIso8601String()}';
}
