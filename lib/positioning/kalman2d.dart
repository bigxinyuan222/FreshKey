import 'dart:math' as math;

import '../math/matrix.dart';

/// 二维匀速（constant velocity）卡尔曼滤波。
///
/// 状态向量 x = [px, py, vx, vy]^T
/// 观测   z = [px, py]^T
/// 过程噪声按离散白噪声加速度模型给出，q 为加速度方差（m^2/s^4）。
class Kalman2D {
  final Matrix _state = zeros(4, 1);
  Matrix _cov = zeros(4, 4);

  bool initialized = false;

  void init(double x, double y, {double posVar = 25.0, double velVar = 4.0}) {
    _state[0][0] = x;
    _state[1][0] = y;
    _state[2][0] = 0;
    _state[3][0] = 0;

    _cov = zeros(4, 4);
    _cov[0][0] = posVar;
    _cov[1][1] = posVar;
    _cov[2][2] = velVar;
    _cov[3][3] = velVar;

    initialized = true;
  }

  void predict(double dt, {double q = 0.45}) {
    if (!initialized) return;
    final step = dt.clamp(0.05, 2.0).toDouble();

    final f = zeros(4, 4);
    f[0][0] = 1;
    f[0][2] = step;
    f[1][1] = 1;
    f[1][3] = step;
    f[2][2] = 1;
    f[3][3] = 1;

    final predictedState = matMul(f, _state);
    for (var i = 0; i < 4; i++) {
      _state[i][0] = predictedState[i][0];
    }

    final dt2 = step * step;
    final dt3 = dt2 * step;
    final dt4 = dt2 * dt2;

    final noise = zeros(4, 4);
    noise[0][0] = q * dt4 / 4.0;
    noise[1][1] = q * dt4 / 4.0;
    noise[0][2] = q * dt3 / 2.0;
    noise[2][0] = q * dt3 / 2.0;
    noise[1][3] = q * dt3 / 2.0;
    noise[3][1] = q * dt3 / 2.0;
    noise[2][2] = q * dt2;
    noise[3][3] = q * dt2;

    _cov = matAdd(matMul(matMul(f, _cov), transpose(f)), noise);
  }

  /// 用一次平面观测更新状态。varX / varY / covXY 来自解算层的协方差。
  void update({
    required double zx,
    required double zy,
    required double varX,
    required double varY,
    required double covXY,
  }) {
    if (!initialized) {
      init(zx, zy);
      return;
    }

    final p00 = _cov[0][0];
    final p01 = _cov[0][1];
    final p11 = _cov[1][1];

    // S = H P H^T + R
    final s00 = p00 + varX;
    final s01 = p01 + covXY;
    final s11 = p11 + varY;

    final det = s00 * s11 - s01 * s01;
    if (!det.isFinite || det.abs() < 1e-9) return;

    // S^-1
    final i00 = s11 / det;
    final i01 = -s01 / det;
    final i11 = s00 / det;

    // K = P H^T S^-1  (4 x 2)
    final k = zeros(4, 2);
    for (var i = 0; i < 4; i++) {
      final pi0 = _cov[i][0];
      final pi1 = _cov[i][1];
      k[i][0] = pi0 * i00 + pi1 * i01;
      k[i][1] = pi0 * i01 + pi1 * i11;
    }

    final dx = zx - _state[0][0];
    final dy = zy - _state[1][0];
    for (var i = 0; i < 4; i++) {
      _state[i][0] += k[i][0] * dx + k[i][1] * dy;
    }

    // P = P - K (H P)
    final hp = <List<double>>[
      List<double>.from(_cov[0]),
      List<double>.from(_cov[1]),
    ];
    for (var i = 0; i < 4; i++) {
      for (var j = 0; j < 4; j++) {
        _cov[i][j] -= k[i][0] * hp[0][j] + k[i][1] * hp[1][j];
      }
    }

    // 强制对称，抑制数值误差累积
    for (var i = 0; i < 4; i++) {
      for (var j = i + 1; j < 4; j++) {
        final avg = (_cov[i][j] + _cov[j][i]) / 2.0;
        _cov[i][j] = avg;
        _cov[j][i] = avg;
      }
    }

    // 位置方差下限，避免滤波器过度自信
    if (_cov[0][0] < 0.04) _cov[0][0] = 0.04;
    if (_cov[1][1] < 0.04) _cov[1][1] = 0.04;
  }

  double get x => _state[0][0];
  double get y => _state[1][0];
  double get vx => _state[2][0];
  double get vy => _state[3][0];

  /// 1σ 不确定度
  double get accuracy =>
      math.sqrt(math.max(_cov[0][0], 0) + math.max(_cov[1][1], 0)).toDouble();

  void reset() {
    initialized = false;
    _cov = zeros(4, 4);
    for (var i = 0; i < 4; i++) {
      _state[i][0] = 0;
    }
  }
}
