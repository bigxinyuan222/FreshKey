import 'package:flutter_test/flutter_test.dart';

import 'package:ble_positioning/services/tag_gatt.dart';

void main() {
  test('报警触发帧遵循规格书，只有一个 0x30 字节', () {
    expect(TagGattService.alarmOn, orderedEquals([0x30]));
  });
}
