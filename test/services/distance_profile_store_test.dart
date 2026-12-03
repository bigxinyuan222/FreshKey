import 'dart:convert';

import 'package:ble_positioning/positioning/rssi_distance_estimator.dart';
import 'package:ble_positioning/services/distance_profile_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late DistanceProfileStore store;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    store = DistanceProfileStore();
  });

  test('按设备标识保存和加载，含特殊字符的标识互不覆盖', () async {
    const first = DistanceCalibration(
      refRssi: -59.5,
      pathLossExponent: 2.25,
      isCalibrated: true,
    );
    const second = DistanceCalibration(
      refRssi: -67,
      pathLossExponent: 3,
      isCalibrated: true,
    );
    const firstId = 'tag /中文:%';
    const secondId = 'tag%20/中文:%';

    expect(await store.load(firstId), isNull);
    await store.save(firstId, first);
    await store.save(secondId, second);

    // A new store must read the persisted values, not instance-local state.
    final reloadedStore = DistanceProfileStore();
    final loadedFirst = await reloadedStore.load(firstId);
    final loadedSecond = await reloadedStore.load(secondId);
    expect(loadedFirst, isNotNull);
    expect(loadedFirst!.isCalibrated, isTrue);
    expect(loadedFirst.refRssi, first.refRssi);
    expect(loadedFirst.pathLossExponent, first.pathLossExponent);
    expect(loadedSecond!.refRssi, second.refRssi);
    expect(loadedSecond.pathLossExponent, second.pathLossExponent);
    expect(await store.load('unknown'), isNull);
  });

  test('损坏 JSON、版本、类型与越界参数不作为标定加载', () async {
    final invalid = <String>[
      '{broken json',
      'null',
      '[]',
      '42',
      jsonEncode({'version': 2, 'refRssi': -60, 'pathLossExponent': 2}),
      jsonEncode({'refRssi': -60, 'pathLossExponent': 2}),
      jsonEncode({'version': 1, 'pathLossExponent': 2}),
      jsonEncode({'version': 1, 'refRssi': '-60', 'pathLossExponent': 2}),
      jsonEncode({'version': 1, 'refRssi': -60, 'pathLossExponent': null}),
      jsonEncode({'version': 1, 'refRssi': -60, 'pathLossExponent': '2'}),
      jsonEncode({'version': 1, 'refRssi': -111, 'pathLossExponent': 2}),
      jsonEncode({'version': 1, 'refRssi': -14, 'pathLossExponent': 2}),
      jsonEncode({'version': 1, 'refRssi': -60, 'pathLossExponent': 0.79}),
      jsonEncode({'version': 1, 'refRssi': -60, 'pathLossExponent': 6.01}),
      '{"version":1,"refRssi":1e999,"pathLossExponent":2}',
    ];

    for (final text in invalid) {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'rssi_distance.v1.tag': text,
      });
      expect(await store.load('tag'), isNull, reason: text);
    }
  });

  test('拒绝保存未标定或非法参数，且不覆盖已保存值', () async {
    const valid = DistanceCalibration(
      refRssi: -63,
      pathLossExponent: 2.5,
      isCalibrated: true,
    );
    await store.save('tag', valid);

    for (final value in <DistanceCalibration>[
      const DistanceCalibration(),
      const DistanceCalibration(refRssi: -111, isCalibrated: true),
      const DistanceCalibration(pathLossExponent: 0, isCalibrated: true),
      const DistanceCalibration(refRssi: double.nan, isCalibrated: true),
      const DistanceCalibration(
        pathLossExponent: double.infinity,
        isCalibrated: true,
      ),
    ]) {
      await expectLater(store.save('tag', value), throwsArgumentError);
    }

    final loaded = await store.load('tag');
    expect(loaded!.refRssi, valid.refRssi);
    expect(loaded.pathLossExponent, valid.pathLossExponent);
  });

  test('清除只影响指定设备，重复清除仍可保持空值', () async {
    const calibration = DistanceCalibration(isCalibrated: true);
    await store.save('first', calibration);
    await store.save('second', calibration);

    await store.remove('first');
    expect(await store.load('first'), isNull);
    expect(await store.load('second'), isNotNull);

    await store.remove('first');
    expect(await store.load('first'), isNull);
  });
}
