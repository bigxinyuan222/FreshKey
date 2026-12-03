import 'dart:math' as math;

/// 每个信标的 RSSI 平滑器：滑动中值 + 指数滑动平均。
///
/// 中值先剔掉偶发的跳点（人体遮挡、多径突变），
/// EMA 再压掉剩余的零均值噪声，给解算层一个稳定的输入。
class RssiSmoother {
  RssiSmoother({this.window = 12, this.alpha = 0.25});

  final int window;
  final double alpha;

  final List<int> _samples = <int>[];
  double? _ema;

  int? lastRaw;

  void add(int rssi) {
    lastRaw = rssi;
    _samples.add(rssi);
    if (_samples.length > window) {
      _samples.removeAt(0);
    }

    final tailStart = _samples.length >= 5 ? _samples.length - 5 : 0;
    final median = _median(_samples.sublist(tailStart));

    final prev = _ema;
    _ema = prev == null ? median : alpha * median + (1 - alpha) * prev;
  }

  double? get value => _ema;

  int get count => _samples.length;

  /// 当前窗口内 RSSI 的标准差（dB），用来给测距结果定权。
  double get stdDev {
    if (_samples.length < 2) return 0;
    final mean = _samples.reduce((a, b) => a + b) / _samples.length;
    var acc = 0.0;
    for (final s in _samples) {
      final d = s - mean;
      acc += d * d;
    }
    return math.sqrt(acc / (_samples.length - 1));
  }

  void reset() {
    _samples.clear();
    _ema = null;
    lastRaw = null;
  }

  static double _median(List<int> values) {
    final sorted = List<int>.from(values)..sort();
    final mid = sorted.length ~/ 2;
    if (sorted.isEmpty) return 0;
    if (sorted.length.isOdd) return sorted[mid].toDouble();
    return (sorted[mid - 1] + sorted[mid]) / 2.0;
  }
}
