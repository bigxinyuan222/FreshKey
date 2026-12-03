import 'dart:async';

import 'package:flutter/material.dart';

import '../models/tag_device.dart';
import '../services/alarm_cooldown.dart';
import '../services/ble_scanner.dart';
import '../services/distance_measurement_controller.dart';
import '../services/tag_gatt.dart';
import 'distance_measurement_page.dart';

/// 标签详情与直连控制页。
class TagDetailPage extends StatefulWidget {
  const TagDetailPage({
    super.key,
    required this.scanner,
    required this.tag,
  });

  final BleScanner scanner;
  final TagDevice tag;

  @override
  State<TagDetailPage> createState() => _TagDetailPageState();
}

class _TagDetailPageState extends State<TagDetailPage> {
  late TagDevice _tag;
  TagGattService? _gatt;
  bool _connecting = false;
  // 仅记录本页是否成功写入过触发命令，不代表设备当前仍在报警。
  bool _alarmTriggered = false;
  bool _commandBusy = false;
  bool _distanceOpen = false;
  String? _error;

  bool get _connected => _gatt?.connected ?? false;
  bool get _authed => _gatt?.authed ?? false;

  @override
  void initState() {
    super.initState();
    final latest = widget.scanner.snapshot[widget.tag.remoteId];
    _tag = latest ?? widget.tag;
  }

  @override
  void dispose() {
    final gatt = _gatt;
    _gatt = null;
    if (gatt != null) gatt.onDisconnected = null;
    unawaited(_releaseAndResume(gatt));
    super.dispose();
  }

  Future<void> _releaseAndResume(TagGattService? gatt) async {
    await gatt?.disconnect();
    await _resumeScanner();
  }

  Future<void> _resumeScanner() async {
    try {
      await widget.scanner.start();
    } catch (_) {
      // 扫描可能已在运行或蓝牙未开，忽略
    }
  }

  Future<void> _connect() async {
    if (_connecting) return;
    final device = widget.scanner.deviceFor(widget.tag.remoteId);
    if (device == null) {
      setState(() => _error = '设备已离开扫描范围，请返回列表重新扫描');
      return;
    }

    setState(() {
      _connecting = true;
      _error = null;
    });

    final gatt = TagGattService();
    // 初始化期间也由本页持有，退出页面时可以取消未完成的连接。
    _gatt = gatt;
    gatt.onDisconnected = () {
      if (!mounted || !identical(_gatt, gatt)) return;
      _alarmTriggered = false;
      unawaited(_resumeScanner());
      setState(() {});
    };

    try {
      // 先停扫描再连接，测距使用连接 RSSI，不依赖后台广播扫描。
      await widget.scanner.stop();
      if (!mounted || !identical(_gatt, gatt)) {
        await gatt.disconnect();
        await _resumeScanner();
        return;
      }
      await gatt.connect(device);
      if (!mounted || !identical(_gatt, gatt)) {
        await gatt.disconnect();
        return;
      }
      _alarmTriggered = false;
    } catch (error) {
      await gatt.disconnect();
      if (mounted && identical(_gatt, gatt)) {
        _gatt = null;
        _error = '连接失败：$error';
        await _resumeScanner();
      }
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  Future<void> _disconnect() async {
    await _gatt?.disconnect();
    _gatt = null;
    _alarmTriggered = false;
    await _resumeScanner();
    if (mounted) setState(() {});
  }

  Future<void> _runCommand(
    Future<void> Function(TagGattService gatt) action, {
    void Function()? onSuccess,
  }) async {
    final gatt = _gatt;
    if (gatt == null || _commandBusy) return;
    setState(() {
      _error = null;
      _commandBusy = true;
    });
    try {
      await action(gatt);
      if (mounted) onSuccess?.call();
    } catch (error) {
      if (mounted) _error = '操作失败：$error';
    } finally {
      if (mounted) setState(() => _commandBusy = false);
    }
  }

  Future<void> _triggerAlarm() async {
    await _runCommand(
      (g) => AlarmCooldown.shared.trigger(
        widget.tag.remoteId,
        g.triggerAlarm,
      ),
      onSuccess: () => _alarmTriggered = true,
    );
  }

  Future<void> _openDistanceMeasurement() async {
    final gatt = _gatt;
    if (gatt == null || !gatt.connected || _connecting || _distanceOpen) return;
    _distanceOpen = true;
    final measurement = DistanceMeasurementController(
      deviceId: _tag.remoteId,
      readRssi: gatt.readRssi,
      isConnected: () => gatt.connected,
    );
    try {
      await Navigator.of(context).push<void>(MaterialPageRoute(
        builder: (_) => DistanceMeasurementPage(
          tag: _tag,
          controller: measurement,
        ),
      ));
    } finally {
      _distanceOpen = false;
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(_tag.deviceName ?? '标签详情')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            _InfoCard(tag: _tag, gatt: _gatt),
            const SizedBox(height: 12),
            _ConnectionRow(
              connected: _connected,
              connecting: _connecting,
              onConnect: _connect,
              onDisconnect: _disconnect,
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _connected && !_connecting && !_commandBusy
                  ? _openDistanceMeasurement
                  : null,
              icon: const Icon(Icons.radar),
              label: const Text('距离测算 · 实时 RSSI / 两点标定'),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: ListenableBuilder(
                    listenable: AlarmCooldown.shared,
                    builder: (context, child) {
                      final cooldown = AlarmCooldown.shared;
                      final id = widget.tag.remoteId;
                      final seconds = cooldown.remainingSeconds(id);
                      return FilledButton.icon(
                        onPressed: _connected &&
                                _authed &&
                                !_commandBusy &&
                                !cooldown.isBlocked(id)
                            ? _triggerAlarm
                            : null,
                        icon: const Icon(Icons.notification_important),
                        label: Text(
                          seconds > 0
                              ? '可再次触发（${seconds}秒）'
                              : cooldown.isPending(id)
                                  ? '发送中…'
                                  : '触发声光报警',
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _connected && _authed && !_commandBusy
                        ? () => _runCommand((g) => g.readParams())
                        : null,
                    icon: const Icon(Icons.read_more),
                    label: const Text('读取参数'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            const Text(
              '单次报警约 20 秒自动结束。触发成功后按钮冷却 20 秒，'
              '倒计时结束可再次触发；倒计时仅表示操作冷却，不是设备状态回执。',
              style: TextStyle(color: Color(0xFFFFD48A), fontSize: 12),
            ),
            if (_alarmTriggered) ...[
              const SizedBox(height: 8),
              const Text(
                '触发命令已写入；设备无执行回执，请观察标签实际声光状态。',
                style: TextStyle(color: Color(0xFF8A94A6), fontSize: 12),
              ),
            ],
            if (_connected && !_authed) ...[
              const SizedBox(height: 8),
              Text(
                '设备要求密码鉴权，当前未通过；鉴权成功前报警与读参不可用，详见连接日志。',
                style: const TextStyle(color: Color(0xFFFFD48A), fontSize: 12),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                style: const TextStyle(color: Color(0xFFFFB4B4), fontSize: 12),
              ),
            ],
            const SizedBox(height: 16),
            _LogCard(log: _gatt?.log ?? const []),
          ],
        ),
      ),
    );
  }
}

class _InfoCard extends StatelessWidget {
  const _InfoCard({required this.tag, required this.gatt});

  final TagDevice tag;
  final TagGattService? gatt;

  @override
  Widget build(BuildContext context) {
    final rows = <(String, String)>[
      ('设备名', tag.deviceName ?? '--'),
      ('编号', tag.displayId),
      ('身份', tag.identityLabel),
      ('UUID', tag.uuid ?? '--'),
      ('RSSI', '${tag.rssi} dBm（${tag.signalTier}）'),
      ('1m 参考 RSSI', tag.txPower == null ? '--' : '${tag.txPower} dBm'),
      ('电量', tag.batteryPercent == null ? '--' : '${tag.batteryPercent}%'),
      ('鉴权状态', gatt?.authNote ?? '--'),
      ('写入特征', gatt?.writeCharUuid ?? '--'),
      ('通知特征', gatt?.notifyCharUuid ?? '--'),
      ('MTU', gatt == null ? '--' : '${gatt!.mtu} 字节'),
    ];

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF151E27),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        children: [
          for (final (label, value) in rows)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 110,
                    child: Text(
                      label,
                      style: const TextStyle(
                        fontSize: 12,
                        color: Color(0xFF8A94A6),
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      value,
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _ConnectionRow extends StatelessWidget {
  const _ConnectionRow({
    required this.connected,
    required this.connecting,
    required this.onConnect,
    required this.onDisconnect,
  });

  final bool connected;
  final bool connecting;
  final VoidCallback onConnect;
  final VoidCallback onDisconnect;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF151E27),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(
            connected ? Icons.bluetooth_connected : Icons.bluetooth_disabled,
            color: connected ? const Color(0xFF37D6A6) : const Color(0xFF5C6672),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              connected ? '已连接' : (connecting ? '连接中…' : '未连接'),
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          if (connected)
            OutlinedButton(onPressed: onDisconnect, child: const Text('断开'))
          else
            FilledButton(
              onPressed: connecting ? null : onConnect,
              child: Text(connecting ? '连接中' : '连接'),
            ),
        ],
      ),
    );
  }
}

class _LogCard extends StatelessWidget {
  const _LogCard({required this.log});

  final List<String> log;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF101820),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '连接日志',
            style: TextStyle(fontSize: 12, color: Color(0xFF8A94A6)),
          ),
          const SizedBox(height: 8),
          if (log.isEmpty)
            const Text(
              '暂无日志',
              style: TextStyle(fontSize: 12, color: Color(0xFF5C6672)),
            )
          else
            ...log.reversed.map(
              (line) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Text(
                  line,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 11,
                    color: Color(0xFFB7C0CC),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
