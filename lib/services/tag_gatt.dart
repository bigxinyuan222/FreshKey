import 'dart:async';
import 'dart:convert';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';

/// 标签 GATT 直连控制层。
///
/// 规格书「五、接口说明」给出的服务/特征 UUID；连接后优先按这些 UUID
/// 匹配，匹配不到再回退到「可写 / 可通知」特征自动挑选，兼容固件差异。
///
/// 命令字（规格书接口说明）：
/// - 0x30 触发声光报警
/// - 0x15 读取 Major/Minor/电池功率
/// - 0x14 修改 Major/Minor/电池功率
/// - 0x16 修改广播间隔（ms 单位的 adv 倍数）
/// - 0x17 修改发射功率档位 1–8
/// - 0x18 + 6B 密码：修改密码
///
/// 连接鉴权：固件连上后先 notify `password` 挑战，需在超时前向 TX 特征
/// 写入**明文密码 TEXT**（ASCII 6 位数字），不带命令字前缀；鉴权成功
/// notify 回 `success`，失败回 `fail`。依据厂商手册 nRF Connect 流程：
/// 点 TX 特征 → 密码框选 TEXT → 输入密码 SEND。0x18 仅用于改密命令。
class TagGattService {
  /// 规格书 Service UUID
  static const String serviceUuidSpec =
      '00001803-494c-4f47-4943-544543480000';

  /// 规格书 mobile -> ibeacon 写入特征
  static const String writeCharUuidSpec =
      '00001805-494c-4f47-4943-544543480000';

  /// 规格书 ibeacon -> mobile 通知特征
  static const String notifyCharUuidSpec =
      '00001804-494c-4f47-4943-544543480000';

  /// 出厂连接密码（6 位数字，按 ASCII 字节发送）
  static const String passcode = '123456';

  /// 报警触发帧：规格书序号 10，0x30，返回 NULL
  static const List<int> alarmOn = [0x30];

  BluetoothDevice? _device;
  BluetoothCharacteristic? _writeChar;
  BluetoothCharacteristic? _notifyChar;
  StreamSubscription<List<int>>? _notifySub;
  StreamSubscription<BluetoothConnectionState>? _stateSub;

  final List<String> _log = <String>[];
  bool _connected = false;
  bool _authed = false;
  String _authNote = '未鉴权';
  String? _writeCharUuid;
  String? _notifyCharUuid;
  int _mtu = 23;
  String? _disconnectReason;
  int _connectionGeneration = 0;

  /// 等待鉴权回包的 Completer；notify 收到 success/fail 时完成。
  Completer<bool>? _authCompleter;

  bool get connected => _connected;
  bool get authed => _authed;
  String get authNote => _authNote;
  List<String> get log => List.unmodifiable(_log);
  String? get writeCharUuid => _writeCharUuid;
  String? get notifyCharUuid => _notifyCharUuid;
  int get mtu => _mtu;
  String? get disconnectReason => _disconnectReason;

  /// 链路意外断开时回调，供界面刷新状态。
  void Function()? onDisconnected;

  Future<void> connect(BluetoothDevice device) async {
    final generation = ++_connectionGeneration;
    _device = device;
    _disconnectReason = null;
    try {
      await device.connect(timeout: const Duration(seconds: 8));
      if (generation != _connectionGeneration) {
        await device.disconnect();
        throw StateError('连接已取消');
      }
      _connected = true;
      _stateSub = device.connectionState.listen((state) {
        if (generation == _connectionGeneration &&
            state == BluetoothConnectionState.disconnected) {
          _handleDisconnected();
        }
      });

      final services = await device.discoverServices();
      _ensureConnection(generation);
      final characteristics = services.expand((s) => s.characteristics).toList();
      _writeChar = _pickWrite(characteristics);
      _notifyChar = _pickNotify(characteristics);
      _writeCharUuid = _writeChar?.characteristicUuid.str;
      _notifyCharUuid = _notifyChar?.characteristicUuid.str;
      _mtu = device.mtuNow;

      if (_notifyChar != null) {
        _notifySub = _notifyChar!.onValueReceived.listen(_onNotify);
        await _notifyChar!.setNotifyValue(true);
        _ensureConnection(generation);
      }
      _addLog('已连接：${device.remoteId.str}，MTU $_mtu');
      _addLog('写入特征：${_writeCharUuid ?? '未找到'}');
      _addLog('通知特征：${_notifyCharUuid ?? '未找到'}');
      await _authenticate();
      _ensureConnection(generation);
    } catch (_) {
      if (generation == _connectionGeneration) await disconnect();
      rethrow;
    }
  }

  void _ensureConnection(int generation) {
    if (generation != _connectionGeneration || !_connected) {
      throw StateError('设备已断开或连接已取消');
    }
  }

  /// 连接 RSSI 与广播 RSSI 不混用；由插件的读取超时结束操作。
  Future<int> readRssi() async {
    final device = _device;
    final generation = _connectionGeneration;
    if (device == null || !_connected) throw StateError('请先连接标签');
    final value = await device.readRssi(timeout: 3);
    _ensureConnection(generation);
    return value;
  }

  BluetoothCharacteristic? _pickWrite(List<BluetoothCharacteristic> list) {
    final exact = list
        .where((c) => c.characteristicUuid.str == writeCharUuidSpec)
        .toList();
    final pool = exact.isNotEmpty
        ? exact
        : list.where(
            (c) => c.properties.write || c.properties.writeWithoutResponse);
    return pool.firstOrNull;
  }

  BluetoothCharacteristic? _pickNotify(List<BluetoothCharacteristic> list) {
    final exact = list
        .where((c) => c.characteristicUuid.str == notifyCharUuidSpec)
        .toList();
    final pool = exact.isNotEmpty
        ? exact
        : list.where((c) => c.properties.notify || c.properties.indicate);
    return pool.firstOrNull;
  }

  /// 连接后先过密码鉴权：向 TX 特征写入明文 ASCII 密码（不带命令前缀）；
  /// 鉴权结果由 notify 文本（success / fail）判定，超时按未通过处理。
  Future<void> _authenticate() async {
    _authed = false;
    _authNote = '鉴权中…';

    // 等设备先下发 password 挑战帧；固件有超时窗口，不宜久等。
    await Future.delayed(const Duration(milliseconds: 100));
    if (!_connected) return;

    final frame = utf8.encode(passcode);
    _authCompleter = Completer<bool>();
    try {
      await _writeChar?.write(frame);
      _addLog('鉴权写入：${_hex(frame)}（明文 $passcode）');
      final ok = await _authCompleter!.future
          .timeout(const Duration(milliseconds: 1200), onTimeout: () => false);
      _authed = ok;
      _authNote = ok ? '已通过' : '鉴权未通过';
    } catch (error) {
      _authed = false;
      _authNote = '鉴权异常';
      _addLog('鉴权写入异常：$error');
    } finally {
      _authCompleter = null;
    }
  }

  Future<void> writeCommand(List<int> payload) async {
    final char = _writeChar;
    if (char == null) throw StateError('设备上没有可写特征');
    if (!_connected) throw StateError('设备已断开，请重新连接');
    if (!_authed) throw StateError('未通过密码鉴权，请等待鉴权成功后再操作');
    await char.write(payload);
    _addLog('写入：${_hex(payload)}');
  }

  /// 触发声光报警（蜂鸣器 + LED）
  Future<void> triggerAlarm() => writeCommand(alarmOn);

  /// 0x15：读取 Major / Minor / 电池功率，回包走 notify
  Future<void> readParams() => writeCommand([0x15]);

  Future<void> disconnect() async {
    _connectionGeneration++;
    final device = _device;
    final notifySub = _notifySub;
    final stateSub = _stateSub;
    _device = null;
    _connected = false;
    _authed = false;
    _authNote = '未鉴权';
    _notifySub = null;
    _stateSub = null;
    _notifyChar = null;
    _writeChar = null;
    final auth = _authCompleter;
    if (auth != null && !auth.isCompleted) auth.complete(false);
    await notifySub?.cancel();
    await stateSub?.cancel();
    try {
      await device?.disconnect();
    } catch (_) {}
    _addLog('已断开');
  }

  void _handleDisconnected() {
    if (!_connected) return;
    _connectionGeneration++;
    final auth = _authCompleter;
    if (auth != null && !auth.isCompleted) auth.complete(false);
    _stateSub?.cancel();
    _stateSub = null;
    _connected = false;
    _authed = false;
    _authNote = '未鉴权';
    final reason = _device?.disconnectReason;
    _disconnectReason = reason?.description ?? reason?.code?.toString();
    _notifySub?.cancel();
    _notifySub = null;
    _notifyChar = null;
    _writeChar = null;
    _addLog('链路断开${_disconnectReason == null ? '' : '：$_disconnectReason'}');
    onDisconnected?.call();
  }

  void _onNotify(List<int> data) {
    _addLog('notify：${_hex(data)}');
    final text = _decodeAscii(data);
    if (text.isNotEmpty) _addLog('notify 文本：$text');

    if (_authCompleter != null && !_authCompleter!.isCompleted) {
      final lower = text.toLowerCase();
      if (lower.contains('fail') || lower.contains('error')) {
        _authCompleter!.complete(false);
      } else if (lower.contains('success')) {
        _authCompleter!.complete(true);
      }
      // 其余文本（如 password 挑战帧）继续等待回包
    }
  }

  String _decodeAscii(List<int> data) {
    final printable = data
        .where((b) => b >= 0x20 && b <= 0x7E)
        .map((b) => utf8.decode([b], allowMalformed: true))
        .join();
    return printable.trim();
  }

  void _addLog(String line) {
    _log.add('${DateTime.now().toString().substring(11, 19)}  $line');
    if (_log.length > 50) _log.removeAt(0);
  }

  String _hex(List<int> b) =>
      b.map((e) => e.toRadixString(16).padLeft(2, '0')).join(' ');
}
