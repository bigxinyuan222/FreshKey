import 'dart:async';

import 'package:flutter/foundation.dart';

/// 按标签记录报警冷却；独立于详情页和 GATT 连接的生命周期。
class AlarmCooldown extends ChangeNotifier {
  AlarmCooldown({Duration Function()? elapsed})
      : _elapsed = elapsed ?? _readElapsed;

  static final AlarmCooldown shared = AlarmCooldown();
  static const Duration duration = Duration(seconds: 20);
  // 单调计时，不受用户修改系统日期或网络校时影响。
  static final Stopwatch _clock = Stopwatch()..start();
  static Duration _readElapsed() => _clock.elapsed;

  final Duration Function() _elapsed;
  final Map<String, Duration> _deadlines = {};
  final Set<String> _pending = {};
  Timer? _timer;
  bool _disposed = false;

  bool isPending(String deviceId) => _pending.contains(deviceId);

  int remainingSeconds(String deviceId) {
    final deadline = _deadlines[deviceId];
    if (deadline == null) return 0;
    final micros = (deadline - _elapsed()).inMicroseconds;
    if (micros <= 0) return 0;
    // 向上取整，最后不足一秒时仍禁止点击。
    return (micros + Duration.microsecondsPerSecond - 1) ~/
        Duration.microsecondsPerSecond;
  }

  bool isBlocked(String deviceId) =>
      isPending(deviceId) || remainingSeconds(deviceId) > 0;

  Future<void> trigger(
    String deviceId,
    Future<void> Function() send,
  ) async {
    if (isBlocked(deviceId)) {
      throw StateError('报警正在发送或冷却中，请稍后再试');
    }
    _pending.add(deviceId);
    notifyListeners();
    try {
      await send();
      // 写入成功后才开始完整的 20 秒冷却；页面离开也不会丢失。
      if (!_disposed) {
        _deadlines[deviceId] = _elapsed() + duration;
        _timer ??= Timer.periodic(
          const Duration(milliseconds: 200),
          (_) => _tick(),
        );
      }
    } finally {
      _pending.remove(deviceId);
      if (!_disposed) notifyListeners();
    }
  }

  void _tick() {
    final elapsed = _elapsed();
    _deadlines.removeWhere((_, deadline) => deadline <= elapsed);
    if (_deadlines.isEmpty) {
      _timer?.cancel();
      _timer = null;
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }
}
