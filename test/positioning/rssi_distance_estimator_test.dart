import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';

import '../../lib/positioning/rssi_distance_estimator.dart';

void main() {
  List<int> constant(int rssi, [int count = 30]) => List<int>.filled(count, rssi);

  void feed(RssiDistanceEstimator estimator, Iterable<int> samples) {
    for (final sample in samples) {
      expect(estimator.addSample(sample), isTrue);
    }
  }

  Matcher chineseArgumentError() => isA<ArgumentError>().having(
        (error) => error.message.toString(),
        '中文错误说明',
        matches(RegExp(r'[\u4e00-\u9fff]')),
      );

  group('RSSI 测距', () {
    test('无样本、前四点无 estimate，五至九点预热，十点稳定', () {
      final estimator = RssiDistanceEstimator();
      expect(estimator.estimate, isNull);
      feed(estimator, constant(-60, 4));
      expect(estimator.estimate, isNull);
      estimator.addSample(-60);
      expect(estimator.estimate!.sampleCount, 5);
      expect(estimator.estimate!.quality, MeasurementQuality.warmingUp);
      expect(estimator.estimate!.trend, DistanceTrend.unknown);
      feed(estimator, constant(-60, 4));
      expect(estimator.estimate!.quality, MeasurementQuality.warmingUp);
      estimator.addSample(-60);
      expect(estimator.estimate!.quality, MeasurementQuality.stable);
      expect(estimator.estimate!.trend, DistanceTrend.steady);
    });

    test('仅接受闭区间 [-110, -15]，无效样本不改变已有状态', () {
      final estimator = RssiDistanceEstimator();
      for (final value in <int>[-111, -14, 0, 127, -1000]) {
        expect(estimator.addSample(value), isFalse);
      }
      expect(estimator.estimate, isNull);
      expect(estimator.addSample(-110), isTrue);
      expect(estimator.addSample(-15), isTrue);
      feed(estimator, constant(-60, 3));
      final before = estimator.estimate;
      expect(before!.sampleCount, 5);
      expect(estimator.addSample(0), isFalse);
      expect(estimator.estimate, same(before));
    });

    test('恒定参考 RSSI 对应 1m；范围有至少 2dB 噪声底', () {
      final estimator = RssiDistanceEstimator();
      feed(estimator, constant(-60));
      final estimate = estimator.estimate!;
      expect(estimate.rawRssi, -60);
      expect(estimate.sampleCount, 30);
      expect(estimate.filteredRssi, -60);
      expect(estimate.distanceMeters, closeTo(1, 1e-12));
      expect(estimate.rssiStdDev, 0);
      expect(estimate.lowerMeters, closeTo(math.pow(10, -0.1), 1e-12));
      expect(estimate.upperMeters, closeTo(math.pow(10, 0.1), 1e-12));
      expect(estimator.calibration.isCalibrated, isFalse);
    });

    test('孤立尖峰被五点中值抑制，但仍反映在原始波动质量中', () {
      final estimator = RssiDistanceEstimator();
      feed(estimator, constant(-60, 15));
      estimator.addSample(-20);
      final estimate = estimator.estimate!;
      expect(estimate.rawRssi, -20);
      expect(estimate.filteredRssi, -60);
      expect(estimate.distanceMeters, closeTo(1, 1e-12));
      expect(estimate.rssiStdDev, greaterThan(4.5));
      expect(estimate.quality, MeasurementQuality.unstable);
      feed(estimator, constant(-60, 15));
      expect(estimator.estimate!.quality, MeasurementQuality.stable);
    });

    test('持续阶跃在数个样本内响应而非永远当成异常冻结', () {
      final estimator = RssiDistanceEstimator();
      feed(estimator, constant(-60, 15));
      feed(estimator, constant(-80, 5));
      expect(estimator.estimate!.filteredRssi, lessThan(-75));
      expect(estimator.estimate!.distanceMeters, greaterThan(5));
      expect(estimator.estimate!.trend, DistanceTrend.receding);
      feed(estimator, constant(-80, 25));
      expect(estimator.estimate!.filteredRssi, closeTo(-80, 0.01));
      expect(estimator.estimate!.quality, MeasurementQuality.stable);
      expect(estimator.estimate!.trend, DistanceTrend.steady);
    });

    test('持续靠近也能跟踪，短窗口不被长期历史冻结', () {
      final estimator = RssiDistanceEstimator();
      feed(estimator, constant(-85, 15));
      feed(estimator, <int>[-82, -79, -76, -73, -70, -67, -64, -61, -58]);
      expect(estimator.estimate!.filteredRssi, greaterThan(-72));
      expect(estimator.estimate!.trend, DistanceTrend.approaching);
    });

    test('质量取原始窗口标准差而不是中值或 EMA 的波动', () {
      final estimator = RssiDistanceEstimator();
      feed(estimator, List<int>.generate(30, (i) => i.isEven ? -55 : -65));
      final estimate = estimator.estimate!;
      expect(estimate.rssiStdDev, greaterThan(4.9));
      expect(estimate.quality, MeasurementQuality.unstable);
      expect(estimate.filteredRssi, inInclusiveRange(-65, -55));
      final expectedUpper = math.pow(
        10,
        (-60 - estimate.filteredRssi + estimate.rssiStdDev) / 20,
      );
      expect(estimate.upperMeters, closeTo(expectedUpper, 1e-10));
    });

    test('趋势首尾中值和阈值避免小抖动及单个尖峰误判', () {
      final estimator = RssiDistanceEstimator();
      feed(estimator, List<int>.generate(15, (i) => i.isEven ? -60 : -61));
      expect(estimator.estimate!.trend, DistanceTrend.steady);
      estimator.addSample(-20);
      expect(estimator.estimate!.trend, DistanceTrend.steady);
      feed(estimator, constant(-55, 5));
      expect(estimator.estimate!.trend, DistanceTrend.approaching);
    });

    test('极端但有效模型的巨大距离有限有界且不发生 NaN', () {
      final estimator = RssiDistanceEstimator(
        calibration: const DistanceCalibration(
          refRssi: -15,
          pathLossExponent: 0.8,
          isCalibrated: true,
        ),
      );
      feed(estimator, constant(-110));
      final estimate = estimator.estimate!;
      for (final distance in <double>[
        estimate.distanceMeters,
        estimate.lowerMeters,
        estimate.upperMeters,
      ]) {
        expect(distance.isFinite, isTrue);
        expect(distance, inInclusiveRange(0.001, 1000000));
      }
      expect(estimate.distanceMeters, 1000000);
      expect(estimate.lowerMeters, lessThanOrEqualTo(estimate.distanceMeters));
      expect(estimate.upperMeters, greaterThanOrEqualTo(estimate.distanceMeters));
    });
  });

  group('两点标定', () {
    test('默认参数有效但不冒充已标定；非法物理参数无效', () {
      expect(const DistanceCalibration().isValid, isTrue);
      expect(const DistanceCalibration().isCalibrated, isFalse);
      for (final calibration in <DistanceCalibration>[
        const DistanceCalibration(refRssi: double.nan),
        const DistanceCalibration(refRssi: double.infinity),
        const DistanceCalibration(refRssi: -111),
        const DistanceCalibration(refRssi: -14),
        const DistanceCalibration(pathLossExponent: double.nan),
        const DistanceCalibration(pathLossExponent: double.infinity),
        const DistanceCalibration(pathLossExponent: 0),
        const DistanceCalibration(pathLossExponent: 0.79),
        const DistanceCalibration(pathLossExponent: 6.01),
      ]) {
        expect(calibration.isValid, isFalse);
        expect(
          () => RssiDistanceEstimator(calibration: calibration),
          throwsA(chineseArgumentError()),
        );
      }
    });

    test('每点至少 20 个有效样本，无效值不能凑数', () {
      for (final near in <List<int>>[
        <int>[],
        constant(-60, 19),
        <int>[...constant(-60, 19), 0, -111, -14],
      ]) {
        expect(
          () => DistanceCalibration.fit(
            nearSamples: near,
            farSamples: constant(-70),
          ),
          throwsA(chineseArgumentError()),
        );
      }
      expect(
        () => DistanceCalibration.fit(
          nearSamples: constant(-60),
          farSamples: constant(-70, 19),
        ),
        throwsA(chineseArgumentError()),
      );
    });

    test('1m / 3m 理论模型拟合接近 n=2 并正确转换距离', () {
      final calibration = DistanceCalibration.fit(
        nearSamples: constant(-60, 40),
        farSamples: List<int>.generate(40, (i) => i.isEven ? -69 : -70),
      );
      expect(calibration.isValid, isTrue);
      expect(calibration.isCalibrated, isTrue);
      expect(calibration.refRssi, closeTo(-60, 1e-12));
      expect(calibration.pathLossExponent, closeTo(2, 0.02));
      final estimator = RssiDistanceEstimator(calibration: calibration);
      feed(estimator, constant(-60));
      expect(estimator.estimate!.distanceMeters, closeTo(1, 1e-12));
      estimator.reset();
      feed(estimator, constant(-70));
      expect(estimator.estimate!.distanceMeters, closeTo(3, 0.2));
    });

    test('非 1m 近点正确回推 1m 参考值', () {
      final calibration = DistanceCalibration.fit(
        nearSamples: constant(-66),
        farSamples: constant(-76),
        nearDistance: 2,
        farDistance: 6,
      );
      final n = 10 / (10 * math.log(3) / math.ln10);
      expect(calibration.pathLossExponent, closeTo(n, 1e-12));
      expect(
        calibration.refRssi,
        closeTo(-66 + 10 * n * math.log(2) / math.ln10, 1e-12),
      );
    });

    test('中等孤立异常被稳健代表值抑制', () {
      final calibration = DistanceCalibration.fit(
        nearSamples: <int>[...constant(-60, 28), -50, -70],
        farSamples: <int>[...constant(-70, 28), -60, -80],
      );
      expect(calibration.refRssi, -60);
      expect(calibration.pathLossExponent, closeTo(2.0959, 0.001));
    });

    test('拒绝原始大幅波动，即使修剪后代表值看似稳定', () {
      for (final unstable in <List<int>>[
        <int>[...constant(-60, 28), -15, -110],
        List<int>.generate(30, (i) => i.isEven ? -48 : -72),
        List<int>.generate(30, (i) => -55 - i ~/ 2),
      ]) {
        expect(
          () => DistanceCalibration.fit(
            nearSamples: unstable,
            farSamples: constant(-80),
          ),
          throwsA(chineseArgumentError()),
        );
        expect(
          () => DistanceCalibration.fit(
            nearSamples: constant(-40),
            farSamples: unstable,
          ),
          throwsA(chineseArgumentError()),
        );
      }
    });

    test('拒绝相同、反向、非正、NaN 和无限标定距离', () {
      for (final distances in <List<double>>[
        <double>[1, 1],
        <double>[3, 1],
        <double>[0, 3],
        <double>[-1, 3],
        <double>[double.nan, 3],
        <double>[1, double.nan],
        <double>[1, double.infinity],
        <double>[double.infinity, 3],
        <double>[1, 1.00000001],
      ]) {
        expect(
          () => DistanceCalibration.fit(
            nearSamples: constant(-60),
            farSamples: constant(-70),
            nearDistance: distances[0],
            farDistance: distances[1],
          ),
          throwsA(chineseArgumentError()),
        );
      }
    });

    test('拒绝无衰减、反向衰减、衰减不足和非物理拟合参数', () {
      for (final farRssi in <int>[-60, -50, -62, -100]) {
        expect(
          () => DistanceCalibration.fit(
            nearSamples: constant(-60),
            farSamples: constant(farRssi),
          ),
          throwsA(chineseArgumentError()),
        );
      }
      // 距离跨度很大却只衰减 10dB，拟合指数低于支持范围。
      expect(
        () => DistanceCalibration.fit(
          nearSamples: constant(-60),
          farSamples: constant(-70),
          farDistance: 100,
        ),
        throwsA(chineseArgumentError()),
      );
      // 指数正常但回推的 1m 参考值不合理。
      expect(
        () => DistanceCalibration.fit(
          nearSamples: constant(-20),
          farSamples: constant(-30),
          nearDistance: 10,
          farDistance: 30,
        ),
        throwsA(chineseArgumentError()),
      );
    });
  });

  group('状态生命周期', () {
    test('reset 清空所有历史但保留标定，重新需要五点预热', () {
      const calibration = DistanceCalibration(refRssi: -65, isCalibrated: true);
      final estimator = RssiDistanceEstimator(calibration: calibration);
      feed(estimator, constant(-60));
      estimator.reset();
      expect(estimator.calibration, same(calibration));
      expect(estimator.estimate, isNull);
      feed(estimator, constant(-80, 4));
      expect(estimator.estimate, isNull);
      estimator.addSample(-80);
      expect(estimator.estimate!.sampleCount, 5);
      expect(estimator.estimate!.filteredRssi, -80);
      expect(estimator.estimate!.quality, MeasurementQuality.warmingUp);
    });

    test('updateCalibration 生效并清空历史；无效更新保持旧状态', () {
      final estimator = RssiDistanceEstimator();
      feed(estimator, constant(-60));
      final before = estimator.estimate;
      final previousCalibration = estimator.calibration;
      expect(
        () => estimator.updateCalibration(
          const DistanceCalibration(pathLossExponent: double.nan),
        ),
        throwsA(chineseArgumentError()),
      );
      expect(estimator.estimate, same(before));
      expect(estimator.calibration, same(previousCalibration));
      const calibration = DistanceCalibration(refRssi: -70, isCalibrated: true);
      estimator.updateCalibration(calibration);
      expect(estimator.calibration, same(calibration));
      expect(estimator.estimate, isNull);
      feed(estimator, constant(-70, 5));
      expect(estimator.estimate!.sampleCount, 5);
      expect(estimator.estimate!.distanceMeters, closeTo(1, 1e-12));
      expect(estimator.estimate!.quality, MeasurementQuality.warmingUp);
    });
  });
}
