import 'dart:async';

import 'package:ble_positioning/models/tag_device.dart';
import 'package:ble_positioning/positioning/rssi_distance_estimator.dart';
import 'package:ble_positioning/services/distance_measurement_controller.dart';
import 'package:ble_positioning/services/distance_profile_store.dart';
import 'package:ble_positioning/ui/distance_measurement_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _MemoryProfileStore extends DistanceProfileStore {
  _MemoryProfileStore({required bool calibrated})
      : profile = calibrated
            ? const DistanceCalibration(
                refRssi: -60,
                pathLossExponent: 2,
                isCalibrated: true,
              )
            : null;

  DistanceCalibration? profile;

  @override
  Future<DistanceCalibration?> load(String deviceId) async => profile;

  @override
  Future<void> save(String deviceId, DistanceCalibration value) async {
    profile = value;
  }

  @override
  Future<void> remove(String deviceId) async {
    profile = null;
  }
}

class _PageHarness {
  _PageHarness({required bool calibrated})
      : store = _MemoryProfileStore(calibrated: calibrated);

  final _MemoryProfileStore store;
  Duration now = Duration.zero;
  int reads = 0;
  bool failRead = false;
  Future<int> Function()? readOverride;

  final tag = TagDevice(
    remoteId: 'test-tag',
    deviceName: '测试标签',
    rawRssi: -60,
    rssi: -60,
    txPower: -60, // Broadcast power must not stand in for local calibration.
    lastSeen: DateTime(2026, 1, 1),
  );

  late final controller = DistanceMeasurementController(
    deviceId: tag.remoteId,
    readRssi: () async {
      reads++;
      if (readOverride != null) return readOverride!();
      if (failRead) throw StateError('radio failed');
      return -60;
    },
    isConnected: () => true,
    profileStore: store,
    elapsed: () => now,
  );

  Future<void> tick(WidgetTester tester, [int seconds = 1]) async {
    // Pump drives the 1 Hz Timer; only this injected Duration drives staleness.
    for (var i = 0; i < seconds; i++) {
      now += const Duration(seconds: 1);
      await tester.pump(const Duration(seconds: 1));
    }
  }
}

String _headline(WidgetTester tester) => tester
    .widget<Text>(find.byKey(const Key('distance-headline')))
    .data!;

void _pageTest(
  String description, {
  bool calibrated = true,
  required Future<void> Function(WidgetTester tester, _PageHarness h) body,
}) {
  testWidgets(description, (tester) async {
    final h = _PageHarness(calibrated: calibrated);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    try {
      await tester.pumpWidget(MaterialApp(
        home: DistanceMeasurementPage(tag: h.tag, controller: h.controller),
      ));
      await tester.pump(); // Finish asynchronous profile loading and first read.
      await body(tester, h);
    } finally {
      // The page owns controller.dispose(): never dispose it a second time here.
      // Restore frames even if a failed assertion left the app backgrounded.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });
}

void main() {
  _pageTest(
    '未标定时即使有广播功率和稳定估计，也不显示假定米数',
    calibrated: false,
    body: (tester, h) async {
      await h.tick(tester, 9);
      expect(h.controller.calibration.isCalibrated, isFalse);
      expect(h.controller.estimate!.quality, MeasurementQuality.stable);
      expect(_headline(tester), '请先完成标定');
      expect(find.text('约 1.0 米'), findsNothing);
      expect(find.textContaining('信号波动映射范围：'), findsNothing);
    },
  );

  _pageTest(
    '加载本机标定后先预热，第十个稳定样本才显示约 1.0 米',
    body: (tester, h) async {
      // 第一个有效样本还不够滤波，但数据是新鲜的，不能误报过期。
      expect(h.controller.stale, isFalse);
      expect(_headline(tester), '采集中…');
      await h.tick(tester, 8);
      expect(h.controller.estimate!.sampleCount, 9);
      expect(_headline(tester), '稳定采样中…');
      expect(find.text('约 1.0 米'), findsNothing);
      expect(find.textContaining('信号波动映射范围：'), findsNothing);

      await h.tick(tester);
      expect(h.controller.estimate!.sampleCount, 10);
      expect(_headline(tester), '约 1.0 米');
      expect(find.textContaining('信号波动映射范围：'), findsOneWidget);
    },
  );

  _pageTest(
    '读取失败立即隐藏已有距离和范围，恢复有效数据后重新展示',
    body: (tester, h) async {
      await h.tick(tester, 9);
      expect(_headline(tester), '约 1.0 米');
      h.failRead = true;
      await h.controller.sampleNow();
      await tester.pump();
      expect(_headline(tester), '信号暂不可用');
      expect(find.text('约 1.0 米'), findsNothing);
      expect(find.textContaining('信号波动映射范围：'), findsNothing);

      h.failRead = false;
      await h.controller.sampleNow();
      await tester.pump();
      expect(_headline(tester), '约 1.0 米');
    },
  );

  _pageTest(
    '进入后台暂停采样并隐藏距离，回到前台重新预热',
    body: (tester, h) async {
      await h.tick(tester, 9);
      expect(_headline(tester), '约 1.0 米');
      // Inactive still renders a frame; paused may disable frame scheduling.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(h.controller.paused, isTrue);
      expect(_headline(tester), '测距已暂停');
      expect(find.textContaining('信号波动映射范围：'), findsNothing);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      final before = h.reads;
      await h.tick(tester, 3);
      expect(h.reads, before);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(h.controller.paused, isFalse);
      expect(h.reads, before + 1);
      expect(h.controller.history, [-60]);
      expect(find.text('约 1.0 米'), findsNothing);
      await h.tick(tester, 9);
      expect(_headline(tester), '约 1.0 米');
    },
  );

  _pageTest(
    '页面移除时清理定时器，未完成的读取不会迟到更新状态',
    body: (tester, h) async {
      final pending = Completer<int>();
      h.readOverride = () => pending.future;
      final reading = h.controller.sampleNow();
      final readsBeforeExit = h.reads;
      final historyBeforeExit = h.controller.history;

      // This removes the page and invokes its controller-owning dispose.
      await tester.pumpWidget(const SizedBox.shrink());
      pending.complete(-90);
      await reading;
      await h.tick(tester, 3);
      expect(h.reads, readsBeforeExit);
      expect(h.controller.history, historyBeforeExit);
      expect(tester.takeException(), isNull);
    },
  );
}
