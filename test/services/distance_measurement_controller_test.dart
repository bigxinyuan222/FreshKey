import 'dart:async';

import 'package:ble_positioning/positioning/rssi_distance_estimator.dart';
import 'package:ble_positioning/services/distance_measurement_controller.dart';
import 'package:ble_positioning/services/distance_profile_store.dart';
import 'package:flutter_test/flutter_test.dart';

class _MemoryProfileStore extends DistanceProfileStore {
  final Map<String, DistanceCalibration> profiles = {};
  bool failLoad = false;
  bool failSave = false;
  bool failRemove = false;
  int saves = 0;

  @override
  Future<DistanceCalibration?> load(String deviceId) async {
    if (failLoad) throw StateError('load failed');
    return profiles[deviceId];
  }

  @override
  Future<void> save(String deviceId, DistanceCalibration value) async {
    saves++;
    if (failSave) throw StateError('save failed');
    profiles[deviceId] = value;
  }

  @override
  Future<void> remove(String deviceId) async {
    if (failRemove) throw StateError('remove failed');
    profiles.remove(deviceId);
  }
}

class _Harness {
  final _MemoryProfileStore store = _MemoryProfileStore();
  Duration now = Duration.zero;
  bool connected = true;
  int rssi = -60;
  int reads = 0;
  bool failRead = false;
  Future<int> Function()? readOverride;
  late final DistanceMeasurementController controller =
      DistanceMeasurementController(
    deviceId: 'tag',
    readRssi: () {
      reads++;
      if (readOverride != null) return readOverride!();
      if (failRead) return Future<int>.error(StateError('radio failed'));
      return Future<int>.value(rssi);
    },
    isConnected: () => connected,
    profileStore: store,
    elapsed: () => now,
  );

  // Timer.periodic uses Flutter's fake_async clock, not DateTime or this clock.
  // Advance both deliberately, one tick per pump (not one large time jump).
  Future<void> tick(WidgetTester tester, [int seconds = 1]) async {
    for (var i = 0; i < seconds; i++) {
      now += const Duration(seconds: 1);
      await tester.pump(const Duration(seconds: 1));
    }
  }

  Future<void> capturePoint(WidgetTester tester, {required bool near}) async {
    controller.startCalibrationPoint(near: near);
    await tick(tester, 2);
    expect(controller.settling, isTrue);
    expect(controller.capturedSamples, 0);
    await tick(tester);
    expect(controller.settling, isFalse);
    expect(controller.capturedSamples, 1);
    await tick(tester, 18);
    expect(controller.capturing, isTrue);
    expect(controller.capturedSamples, 19);
    await tick(tester);
    expect(controller.capturing, isFalse);
  }
}

void _controllerTest(
  String description,
  Future<void> Function(WidgetTester tester, _Harness h) body,
) {
  testWidgets(description, (tester) async {
    final h = _Harness();
    try {
      await body(tester, h);
    } finally {
      h.controller.dispose();
    }
  });
}

void main() {
  _controllerTest('默认未标定；加载已保存标定且重复 start 不创建额外轮询', (tester, fresh) async {
    await fresh.controller.start();
    expect(fresh.controller.loading, isFalse);
    expect(fresh.controller.calibration.isCalibrated, isFalse);
    expect(fresh.controller.estimate, isNull); // First sample only.

    final saved = _Harness();
    try {
      saved.store.profiles['tag'] = const DistanceCalibration(
        refRssi: -66,
        pathLossExponent: 3,
        isCalibrated: true,
      );
      await saved.controller.start();
      expect(saved.controller.calibration.isCalibrated, isTrue);
      expect(saved.controller.calibration.refRssi, -66);
      expect(saved.controller.calibration.pathLossExponent, 3);
      await saved.controller.start();
      expect(saved.reads, 1);
      await saved.tick(tester);
      expect(saved.reads, 2);
    } finally {
      saved.controller.dispose();
    }
  });

  _controllerTest('存储读取失败仍可测量，但明确提示且不冒充已标定', (tester, h) async {
    h.store.failLoad = true;
    await h.controller.start();
    expect(h.controller.loading, isFalse);
    expect(h.controller.storageWarning, contains('读取失败'));
    expect(h.controller.calibration.isCalibrated, isFalse);
    await h.tick(tester, 4);
    expect(h.controller.estimate, isNotNull);
  });

  _controllerTest('慢读取跨多个 1Hz tick 不重叠，完成后才允许下一次读取', (tester, h) async {
    final pending = Completer<int>();
    h.readOverride = () => pending.future;
    final started = h.controller.start();
    await tester.pump();
    expect(h.reads, 1);

    await h.tick(tester, 6);
    await h.controller.sampleNow();
    expect(h.reads, 1);
    expect(h.controller.history, isEmpty);

    pending.complete(-61);
    await started;
    expect(h.controller.history, [-61]);
    h.readOverride = null;
    await h.tick(tester);
    expect(h.reads, 2);
    expect(h.controller.history, [-61, -60]);
  });

  _controllerTest('读取失败立即隐藏旧估计，恢复有效读数后清除错误', (tester, h) async {
    await h.controller.start();
    await h.tick(tester, 4);
    expect(h.controller.estimate, isNotNull);

    h.failRead = true;
    await h.controller.sampleNow();
    expect(h.controller.error, contains('读取失败'));
    expect(h.controller.estimate, isNull);

    h.failRead = false;
    await h.controller.sampleNow();
    expect(h.controller.error, isNull);
    expect(h.controller.estimate, isNotNull);
  });

  _controllerTest('5 秒无有效值立即过期；迟到的新读数清空旧窗口并重新预热', (tester, h) async {
    await h.controller.start();
    await h.tick(tester, 4);
    expect(h.controller.estimate!.sampleCount, 5);
    final pending = Completer<int>();
    h.readOverride = () => pending.future;

    await h.tick(tester, 4);
    expect(h.controller.stale, isFalse);
    expect(h.controller.ageSeconds, 4);
    expect(h.controller.estimate, isNotNull);
    await h.tick(tester);
    expect(h.controller.stale, isTrue);
    expect(h.controller.ageSeconds, 5);
    expect(h.controller.estimate, isNull);

    pending.complete(-80);
    await tester.pump();
    expect(h.controller.history, [-80]);
    expect(h.controller.estimate, isNull);
    h.readOverride = null;
    h.rssi = -80;
    await h.tick(tester, 4);
    expect(h.controller.estimate!.sampleCount, 5);
    expect(h.controller.estimate!.filteredRssi, -80);
  });

  _controllerTest('暂停时清理采样和近点，忽略迟到结果，恢复后重新预热', (tester, h) async {
    await h.controller.start();
    await h.capturePoint(tester, near: true);
    expect(h.controller.hasNearPoint, isTrue);
    h.controller.startCalibrationPoint(near: false);
    final pending = Completer<int>();
    h.readOverride = () => pending.future;
    final reading = h.controller.sampleNow();

    h.controller.setPaused(true);
    expect(h.controller.paused, isTrue);
    expect(h.controller.capturing, isFalse);
    expect(h.controller.hasNearPoint, isFalse);
    expect(h.controller.history, isEmpty);
    expect(h.controller.estimate, isNull);
    final readsAtPause = h.reads;
    await h.tick(tester, 2);
    expect(h.reads, readsAtPause);
    pending.complete(-90);
    await reading;
    expect(h.controller.history, isEmpty);
    expect(h.controller.ageSeconds, isNull);

    h.readOverride = null;
    h.controller.setPaused(false);
    await tester.pump();
    expect(h.controller.history, [-60]);
    expect(h.controller.estimate, isNull);
  });

  testWidgets('dispose 取消定时器且迟到结果不更新状态或通知监听者', (tester) async {
    final h = _Harness();
    final pending = Completer<int>();
    h.readOverride = () => pending.future;
    var notifications = 0;
    h.controller.addListener(() => notifications++);
    var disposed = false;
    try {
      final started = h.controller.start();
      await tester.pump();
      expect(h.reads, 1);
      h.controller.dispose();
      disposed = true;
      final before = notifications;
      pending.complete(-60);
      await started;
      await h.tick(tester, 3);
      expect(h.reads, 1);
      expect(notifications, before);
      expect(h.controller.history, isEmpty);
      expect(h.controller.ageSeconds, isNull);
    } finally {
      if (!disposed) h.controller.dispose();
    }
  });

  _controllerTest('断线清理估计、历史和两点采样状态，忽略断线期间迟到值', (tester, h) async {
    await h.controller.start();
    await h.capturePoint(tester, near: true);
    h.controller.startCalibrationPoint(near: false);
    expect(h.controller.estimate, isNotNull);
    final pending = Completer<int>();
    h.readOverride = () => pending.future;
    final reading = h.controller.sampleNow();

    h.connected = false;
    await h.tick(tester);
    expect(h.controller.estimate, isNull);
    expect(h.controller.history, isEmpty);
    expect(h.controller.ageSeconds, isNull);
    expect(h.controller.capturing, isFalse);
    expect(h.controller.hasNearPoint, isFalse);
    expect(h.controller.error, contains('断开'));
    pending.complete(-90);
    await reading;
    expect(h.controller.history, isEmpty);

    h.readOverride = null;
    h.connected = true;
    await h.tick(tester);
    expect(h.controller.error, isNull);
    expect(h.controller.history, [-60]);
    expect(h.controller.estimate, isNull);
  });

  _controllerTest('两点各静置 3 秒后收满 20 有效点才应用并保存标定', (tester, h) async {
    await h.controller.start();
    h.controller.startCalibrationPoint(near: false);
    expect(h.controller.capturing, isFalse);
    expect(h.controller.calibrationMessage, contains('先完成'));

    await h.capturePoint(tester, near: true);
    expect(h.controller.hasNearPoint, isTrue);
    expect(h.store.saves, 0);
    expect(h.controller.calibration.isCalibrated, isFalse);
    h.rssi = -70;
    await h.capturePoint(tester, near: false);

    expect(h.controller.calibration.isCalibrated, isTrue);
    expect(h.controller.calibration.refRssi, closeTo(-60, 1e-9));
    expect(h.controller.calibration.pathLossExponent, closeTo(2.0959, 0.0001));
    expect(h.store.saves, 1);
    expect(h.store.profiles['tag'], same(h.controller.calibration));
    expect(h.controller.saving, isFalse);
    expect(h.controller.hasNearPoint, isFalse);
    expect(h.controller.history, isEmpty);
    expect(h.controller.estimate, isNull);
    expect(h.controller.calibrationMessage, contains('完成并保存'));
  });

  _controllerTest('静置前发起的迟到读数不混入标定点', (tester, h) async {
    await h.controller.start();
    final pending = Completer<int>();
    h.readOverride = () => pending.future;
    final reading = h.controller.sampleNow();
    h.controller.startCalibrationPoint(near: true);
    await h.tick(tester, 3);
    pending.complete(-60);
    await reading;
    expect(h.controller.settling, isFalse);
    expect(h.controller.capturedSamples, 0);
    h.readOverride = null;
    await h.tick(tester);
    expect(h.controller.capturedSamples, 1);
  });

  _controllerTest('无效 RSSI 取消本轮不计入有效点，重新采集可以完成', (tester, h) async {
    await h.controller.start();
    h.controller.startCalibrationPoint(near: true);
    await h.tick(tester, 3);
    expect(h.controller.capturedSamples, 1);
    h.rssi = 127;
    await h.tick(tester);
    expect(h.controller.capturing, isFalse);
    expect(h.controller.hasNearPoint, isFalse);
    expect(h.controller.calibrationMessage, contains('读取中断'));
    expect(h.controller.error, contains('无效'));
    expect(h.store.saves, 0);

    h.rssi = -60;
    await h.capturePoint(tester, near: true);
    expect(h.controller.error, isNull);
    expect(h.controller.hasNearPoint, isTrue);
    h.rssi = -70;
    await h.capturePoint(tester, near: false);
    expect(h.controller.calibration.isCalibrated, isTrue);
  });

  _controllerTest('两点无衰减拟合失败可重试；保存失败仍应用标定并显示警告', (tester, h) async {
    await h.controller.start();
    await h.capturePoint(tester, near: true);
    await h.capturePoint(tester, near: false);
    expect(h.controller.calibration.isCalibrated, isFalse);
    expect(h.controller.calibrationMessage, contains('标定未通过'));
    expect(h.controller.hasNearPoint, isFalse);
    expect(h.store.saves, 0);

    await h.capturePoint(tester, near: true);
    h.store.failSave = true;
    h.rssi = -70;
    await h.capturePoint(tester, near: false);
    expect(h.controller.calibration.isCalibrated, isTrue);
    expect(h.controller.storageWarning, contains('保存失败'));
    expect(h.controller.calibrationMessage, contains('已应用'));
    expect(h.controller.saving, isFalse);
    expect(h.store.profiles, isEmpty);
  });

  _controllerTest('清除恢复未标定状态；存储清除失败给出警告并允许重试', (tester, h) async {
    h.store.profiles['tag'] = const DistanceCalibration(isCalibrated: true);
    await h.controller.start();
    await h.tick(tester, 4);
    expect(h.controller.estimate, isNotNull);
    h.store.failRemove = true;
    await h.controller.clearCalibration();
    expect(h.controller.calibration.isCalibrated, isFalse);
    expect(h.controller.estimate, isNull);
    expect(h.controller.history, isEmpty);
    expect(h.controller.saving, isFalse);
    expect(h.controller.storageWarning, contains('清除失败'));

    h.store.failRemove = false;
    await h.controller.clearCalibration();
    expect(h.store.profiles, isEmpty);
    expect(h.controller.storageWarning, isNull);
  });
}
