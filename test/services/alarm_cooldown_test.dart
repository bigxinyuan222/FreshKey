import 'dart:async';

import 'package:ble_positioning/services/alarm_cooldown.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('成功后从20秒倒计时，最后不足一秒仍禁用，到期才可重发',
      (tester) async {
    var elapsed = Duration.zero;
    final cooldown = AlarmCooldown(elapsed: () => elapsed);
    addTearDown(cooldown.dispose);
    var sends = 0;
    Future<void> send() async {
      sends++;
    }

    await cooldown.trigger('tag-a', send);
    expect(cooldown.remainingSeconds('tag-a'), 20);
    expect(cooldown.isBlocked('tag-a'), isTrue);
    await expectLater(
      cooldown.trigger('tag-a', send),
      throwsStateError,
    );
    expect(sends, 1);

    elapsed += const Duration(seconds: 1);
    await tester.pump(const Duration(seconds: 1));
    expect(cooldown.remainingSeconds('tag-a'), 19);

    elapsed += const Duration(seconds: 18, milliseconds: 999);
    await tester.pump(const Duration(seconds: 19));
    expect(cooldown.remainingSeconds('tag-a'), 1);
    expect(cooldown.isBlocked('tag-a'), isTrue);

    elapsed += const Duration(milliseconds: 1);
    await tester.pump(const Duration(milliseconds: 200));
    expect(cooldown.remainingSeconds('tag-a'), 0);
    expect(cooldown.isBlocked('tag-a'), isFalse);
    await cooldown.trigger('tag-a', send);
    expect(sends, 2);
    expect(cooldown.remainingSeconds('tag-a'), 20);
  });

  testWidgets('发送期间禁止重入，20秒从写入成功时开始计算', (tester) async {
    var elapsed = Duration.zero;
    final cooldown = AlarmCooldown(elapsed: () => elapsed);
    addTearDown(cooldown.dispose);
    final write = Completer<void>();
    final first = cooldown.trigger('tag-a', () => write.future);

    expect(cooldown.isPending('tag-a'), isTrue);
    expect(cooldown.isBlocked('tag-a'), isTrue);
    await expectLater(
      cooldown.trigger('tag-a', () async => fail('不能重复写入')),
      throwsStateError,
    );
    elapsed += const Duration(seconds: 5);
    write.complete();
    await first;
    expect(cooldown.isPending('tag-a'), isFalse);
    expect(cooldown.remainingSeconds('tag-a'), 20);
  });

  testWidgets('发送失败解除锁定，不启动冷却，允许重试', (tester) async {
    final cooldown = AlarmCooldown();
    addTearDown(cooldown.dispose);
    await expectLater(
      cooldown.trigger('tag-a', () async => throw StateError('写入失败')),
      throwsStateError,
    );
    expect(cooldown.isPending('tag-a'), isFalse);
    expect(cooldown.remainingSeconds('tag-a'), 0);
    expect(cooldown.isBlocked('tag-a'), isFalse);
    await cooldown.trigger('tag-a', () async {});
    expect(cooldown.remainingSeconds('tag-a'), 20);
  });

  testWidgets('不同标签独立计时，暂时没有界面监听也不丢失冷却', (tester) async {
    var elapsed = Duration.zero;
    final cooldown = AlarmCooldown(elapsed: () => elapsed);
    addTearDown(cooldown.dispose);
    await cooldown.trigger('tag-a', () async {});
    elapsed += const Duration(seconds: 5);
    await tester.pump(const Duration(seconds: 5));
    await cooldown.trigger('tag-b', () async {});
    expect(cooldown.remainingSeconds('tag-a'), 15);
    expect(cooldown.remainingSeconds('tag-b'), 20);

    var updates = 0;
    cooldown.addListener(() => updates++);
    elapsed += const Duration(seconds: 15);
    await tester.pump(const Duration(seconds: 15));
    expect(updates, greaterThan(0));
    expect(cooldown.isBlocked('tag-a'), isFalse);
    expect(cooldown.remainingSeconds('tag-b'), 5);
  });

  testWidgets('截止时间已过时无需等待补齐定时回调', (tester) async {
    var elapsed = Duration.zero;
    final cooldown = AlarmCooldown(elapsed: () => elapsed);
    addTearDown(cooldown.dispose);
    await cooldown.trigger('tag-a', () async {});
    elapsed += const Duration(minutes: 1);
    // 不 pump 定时器，模拟后台暂停后恢复时查询当前截止时间。
    expect(cooldown.remainingSeconds('tag-a'), 0);
    expect(cooldown.isBlocked('tag-a'), isFalse);
  });
}
