import 'dart:async';

import 'package:flutter/foundation.dart';

import '../positioning/rssi_distance_estimator.dart';
import 'distance_profile_store.dart';

/// 仅消费当前连接的 RSSI；不使用列表缓存，也不管理/抢占 GATT 连接。
class DistanceMeasurementController extends ChangeNotifier {
  DistanceMeasurementController({
    required this.deviceId,
    required Future<int> Function() readRssi,
    required bool Function() isConnected,
    DistanceProfileStore? profileStore,
    Duration Function()? elapsed,
  })  : _readRssi = readRssi,
        _isConnected = isConnected,
        _store = profileStore ?? DistanceProfileStore(),
        _elapsedOverride = elapsed;

  final String deviceId;
  final Future<int> Function() _readRssi;
  final bool Function() _isConnected;
  final DistanceProfileStore _store;
  final Duration Function()? _elapsedOverride;
  final Stopwatch _clock = Stopwatch()..start();
  final RssiDistanceEstimator _estimator = RssiDistanceEstimator();
  final List<int> _history = [];
  Timer? _timer;
  bool _started = false;
  bool _disposed = false;
  bool _inFlight = false;
  bool _paused = false;
  int _generation = 0;
  Duration? _lastValidAt;
  List<int>? _nearSamples;
  List<int>? _capture;
  bool _capturingNear = true;
  Duration? _captureStarted;

  bool loading = true;
  bool saving = false;
  String? error;
  String? storageWarning;
  String? calibrationMessage;
  static const int calibrationSampleCount = 20;
  static const Duration staleAfter = Duration(seconds: 5);
  static const Duration settlingTime = Duration(seconds: 3);
  static const Duration captureTimeout = Duration(seconds: 45);

  Duration get _now => _elapsedOverride?.call() ?? _clock.elapsed;
  bool get connected => _isConnected();
  bool get paused => _paused;
  bool get capturing => _capture != null;
  bool get capturingNear => _capturingNear;
  bool get hasNearPoint => _nearSamples != null;
  int get capturedSamples => _capture?.length ?? 0;
  bool get settling => capturing && _now - _captureStarted! < settlingTime;
  int? get ageSeconds => _lastValidAt == null
      ? null
      : (_now - _lastValidAt!).inSeconds;
  bool get stale => _lastValidAt == null || _now - _lastValidAt! >= staleAfter;
  DistanceCalibration get calibration => _estimator.calibration;
  DistanceEstimate? get estimate =>
      connected && !paused && !stale && error == null ? _estimator.estimate : null;
  List<int> get history => List.unmodifiable(_history);

  void _emit() {
    if (!_disposed) notifyListeners();
  }

  Future<void> start() async {
    if (_started || _disposed) return;
    _started = true;
    try {
      final saved = await _store.load(deviceId);
      if (_disposed) return;
      if (saved != null) _estimator.updateCalibration(saved);
    } catch (_) {
      storageWarning = '本机标定参数读取失败，请重新标定；不会使用广播功率冒充标定值。';
    }
    if (_disposed) return;
    loading = false;
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!connected) {
        _invalidate('连接已断开，请返回设备详情重新连接');
        _nearSamples = null;
      } else if (capturing && _now - _captureStarted! >= captureTimeout) {
        cancelCalibration('采样超时，请保持连接和姿态后重试');
      }
      _emit();
      unawaited(sampleNow());
    });
    _emit();
    await sampleNow();
  }

  /// 轮询有单飞锁；不在外部 Future.timeout 后启动第二次重叠读取。
  Future<void> sampleNow() async {
    if (_disposed || loading || paused || _inFlight || !connected) return;
    _inFlight = true;
    final generation = _generation;
    final requestedAt = _now;
    try {
      final rssi = await _readRssi();
      if (_disposed || generation != _generation || paused) return;
      if (!connected) {
        _invalidate('连接已断开');
        return;
      }
      if (rssi < -110 || rssi > -15) {
        throw StateError('RSSI 无效或超出有效估算范围：$rssi dBm');
      }
      // 长时间无新值后重新预热，不能把旧位置的滤波结果带到新位置。
      if (stale) {
        _estimator.reset();
        _history.clear();
      }
      if (!_estimator.addSample(rssi)) throw StateError('RSSI 样本无效');
      _lastValidAt = _now;
      error = null;
      _history.add(rssi);
      if (_history.length > 30) _history.removeAt(0);
      // 不能把静置结束前已发起、延迟返回的读数算入标定点。
      if (capturing && requestedAt - _captureStarted! >= settlingTime) {
        _capture!.add(rssi);
        if (_capture!.length >= calibrationSampleCount) {
          await _finishCalibrationPoint();
        }
      }
    } catch (exception) {
      if (!_disposed && generation == _generation) {
        error = '读取失败：$exception';
        if (capturing) cancelCalibration('读取中断，本轮标定已取消，请重试');
      }
    } finally {
      _inFlight = false;
      _emit();
    }
  }

  void _invalidate(String reason) {
    if (_lastValidAt != null || _capture != null || error != reason) {
      _generation++;
      _estimator.reset();
      _history.clear();
      _lastValidAt = null;
      if (capturing) cancelCalibration('连接中断，本轮标定已取消');
      error = reason;
    }
  }

  void setPaused(bool value) {
    if (_disposed || value == _paused) return;
    _paused = value;
    _generation++;
    _estimator.reset();
    _history.clear();
    _lastValidAt = null;
    if (capturing) cancelCalibration('测量已暂停，本轮标定已取消');
    _nearSamples = null;
    _emit();
    if (!value) unawaited(sampleNow());
  }

  void startCalibrationPoint({required bool near}) {
    if (_disposed || loading || saving || paused || !connected || capturing) return;
    if (!near && !hasNearPoint) {
      calibrationMessage = '请先完成 1 米标定';
      _emit();
      return;
    }
    if (near) _nearSamples = null;
    _capturingNear = near;
    _capture = [];
    _captureStarted = _now;
    calibrationMessage = '请保持 ${near ? 1 : 3} 米距离与姿态，先静置 3 秒，再采集 20 个有效样本。';
    _emit();
  }

  void cancelCalibration([String message = '已取消本轮采样']) {
    _capture = null;
    _captureStarted = null;
    calibrationMessage = message;
    _emit();
  }

  Future<void> _finishCalibrationPoint() async {
    final samples = List<int>.of(_capture!);
    _capture = null;
    _captureStarted = null;
    if (_capturingNear) {
      _nearSamples = samples;
      calibrationMessage = '1 米采样完成。请移动到 3 米并保持相同朝向，再点击 3 米采样。';
      return;
    }
    try {
      final fitted = DistanceCalibration.fit(
        nearSamples: _nearSamples!,
        farSamples: samples,
      );
      _estimator.updateCalibration(fitted);
      _lastValidAt = null;
      _history.clear();
      _nearSamples = null;
      saving = true;
      _emit();
      try {
        await _store.save(deviceId, fitted);
        storageWarning = null;
        calibrationMessage = '两点标定已完成并保存到本机；保持环境一致，再到 2 米、5 米核对误差。';
      } catch (_) {
        storageWarning = '标定已应用，但本机保存失败；退出本页后可能需要重新标定。';
        calibrationMessage = '两点标定已应用，请继续核对实际距离。';
      } finally {
        saving = false;
      }
    } on ArgumentError catch (exception) {
      calibrationMessage = '标定未通过：${exception.message}。建议重新采集两点，避免遮挡或移动。';
      _nearSamples = null;
    }
  }

  Future<void> clearCalibration() async {
    if (_disposed || loading || saving || capturing) return;
    saving = true;
    _nearSamples = null;
    _estimator.updateCalibration(const DistanceCalibration());
    _lastValidAt = null;
    _history.clear();
    calibrationMessage = '已恢复未标定状态，请重新采集 1 米与 3 米数据。';
    _emit();
    try {
      await _store.remove(deviceId);
      storageWarning = null;
    } catch (_) {
      storageWarning = '当前页已清除标定，但本机存储清除失败；下次进入请检查标定状态。';
    } finally {
      saving = false;
      _emit();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _timer?.cancel();
    _clock.stop();
    super.dispose();
  }
}
