import 'dart:async';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../models/tag_device.dart';

/// 直连模式扫描服务：持续收周边标签广播，解析身份与信号，
/// 把最新的标签快照挂在本地，供列表页刷新。
class BleScanner {
  /// RSSI 平滑系数（EMA）：新帧权重 α，旧平滑值权重 1-α
  static const double _emaAlpha = 0.35;

  final StreamController<TagDevice> _controller =
      StreamController<TagDevice>.broadcast();

  /// 每枚标签最近一次观测
  final Map<String, TagDevice> _latest = <String, TagDevice>{};

  /// remoteId -> 设备对象，供后续 GATT 直连用
  final Map<String, BluetoothDevice> _devices = <String, BluetoothDevice>{};

  StreamSubscription<List<ScanResult>>? _resultsSub;
  Timer? _keepAlive;
  String? lastError;

  bool get isRunning => _resultsSub != null;

  Stream<TagDevice> get tags => _controller.stream;

  Map<String, TagDevice> get snapshot => Map.unmodifiable(_latest);

  BluetoothDevice? deviceFor(String remoteId) => _devices[remoteId];

  Future<void> start() async {
    if (isRunning) return;

    final state = await FlutterBluePlus.adapterState.first;
    if (state != BluetoothAdapterState.on) {
      lastError = '蓝牙未开启（当前状态：${state.name}）';
      throw StateError(lastError!);
    }

    _resultsSub = FlutterBluePlus.onScanResults.listen(
      _onResults,
      onError: (Object error) {
        lastError = error.toString();
      },
    );

    await _startScan();
    _keepAlive = Timer.periodic(const Duration(seconds: 8), (_) => _startScan());
  }

  Future<void> _startScan() async {
    try {
      await FlutterBluePlus.startScan(
        timeout: const Duration(seconds: 9),
        continuousUpdates: true,
      );
    } catch (_) {
      // 已在扫描中或瞬时拒绝，下一轮重试
    }
  }

  Future<void> stop() async {
    _keepAlive?.cancel();
    _keepAlive = null;
    await _resultsSub?.cancel();
    _resultsSub = null;
    try {
      await FlutterBluePlus.stopScan();
    } catch (_) {}
  }

  void _onResults(List<ScanResult> results) {
    for (final r in results) {
      if (r.rssi >= 0) continue;

      final tag = _parse(r);
      _devices[r.device.remoteId.str] = r.device;

      final previous = _latest[tag.remoteId];
      final smoothed = previous == null
          ? tag.rssi
          : (_emaAlpha * tag.rawRssi + (1 - _emaAlpha) * previous.rssi).round();

      _latest[tag.remoteId] = previous == null
          ? tag
          : previous.copyWith(
              deviceName: tag.deviceName,
              uuid: tag.uuid,
              major: tag.major,
              minor: tag.minor,
              mac: tag.mac,
              rawRssi: tag.rawRssi,
              rssi: smoothed,
              txPower: tag.txPower,
              steps: tag.steps,
              lastSeen: tag.lastSeen,
            );

      _controller.add(_latest[tag.remoteId]!);
    }
  }

  TagDevice _parse(ScanResult r) {
    final beacon = _parseIBeacon(r.advertisementData.manufacturerData);
    // 广播中的本地名称优先，避免系统缓存名为空时漏掉 RDL 设备。
    final name = r.advertisementData.advName.isNotEmpty
        ? r.advertisementData.advName
        : r.device.platformName;

    return TagDevice(
      remoteId: r.device.remoteId.str,
      deviceName: name.isEmpty ? null : name,
      uuid: beacon?['uuid'] as String?,
      major: beacon?['major'] as int?,
      minor: beacon?['minor'] as int?,
      txPower: beacon?['txPower'] as int?,
      rawRssi: r.rssi,
      rssi: r.rssi,
      lastSeen: DateTime.now(),
    );
  }

  /// 解析 Apple 0x004C 厂商数据里的 iBeacon 帧：
  /// `02 15 <16B uuid> <2B major> <2B minor> <1B txPower>`
  Map<String, Object?>? _parseIBeacon(Map<int, List<int>> manufacturerData) {
    final apple = manufacturerData[0x004C] ?? manufacturerData[76];
    if (apple == null) return null;

    for (var i = 0; i + 21 < apple.length; i++) {
      if (apple[i] != 0x02 || apple[i + 1] != 0x15) continue;

      final uuidBytes = apple.sublist(i + 2, i + 18);
      final major = (apple[i + 18] << 8) | apple[i + 19];
      final minor = (apple[i + 20] << 8) | apple[i + 21];
      final rawTxPower = apple[i + 22];
      final txPower = rawTxPower > 127 ? rawTxPower - 256 : rawTxPower;

      return {
        'uuid': _formatUuid(uuidBytes),
        'major': major,
        'minor': minor,
        'txPower': txPower,
      };
    }
    return null;
  }

  String _formatUuid(List<int> bytes) {
    final hex = bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join()
        .toUpperCase();
    if (hex.length != 32) return hex;
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }

  Future<void> dispose() async {
    await stop();
    await _controller.close();
  }
}
