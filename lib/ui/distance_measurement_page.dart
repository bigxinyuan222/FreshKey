import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/tag_device.dart';
import '../positioning/rssi_distance_estimator.dart';
import '../services/distance_measurement_controller.dart';

/// 复用详情页现有连接；本页只持有测量控制器，返回时不主动断开标签。
class DistanceMeasurementPage extends StatefulWidget {
  const DistanceMeasurementPage({
    super.key,
    required this.tag,
    required this.controller,
  });

  final TagDevice tag;
  final DistanceMeasurementController controller;

  @override
  State<DistanceMeasurementPage> createState() => _DistanceMeasurementPageState();
}

class _DistanceMeasurementPageState extends State<DistanceMeasurementPage>
    with WidgetsBindingObserver {
  bool _userPaused = false;
  bool _foreground = true;
  DistanceMeasurementController get _controller => widget.controller;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _foreground = WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    if (!_foreground) _controller.setPaused(true);
    unawaited(_controller.start());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _controller.setPaused(_userPaused || !_foreground);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    super.dispose();
  }

  void _togglePause() {
    _userPaused = !_userPaused;
    _controller.setPaused(_userPaused || !_foreground);
  }

  String _distance(double value) {
    if (value < 0.5) return '< 0.5 米';
    if (value > 30) return '> 30 米';
    return '${value.toStringAsFixed(value < 10 ? 1 : 0)} 米';
  }

  String _headline(DistanceEstimate? estimate) {
    final c = _controller;
    if (c.loading) return '加载标定中…';
    if (!c.connected) return '设备已断开';
    if (c.paused) return '测距已暂停';
    if (c.error != null) return '信号暂不可用';
    if (!c.calibration.isCalibrated) return '请先完成标定';
    if (estimate == null) {
      return c.stale && c.ageSeconds != null ? '数据已过期' : '采集中…';
    }
    if (estimate.quality == MeasurementQuality.warmingUp) return '稳定采样中…';
    if (estimate.quality == MeasurementQuality.unstable) return '信号波动较大';
    if (estimate.distanceMeters > 30) return '超出建议估算范围';
    return '约 ${_distance(estimate.distanceMeters)}';
  }

  String _quality(DistanceEstimate? value) => switch (value?.quality) {
        MeasurementQuality.stable => '信号较稳定（不代表距离准确）',
        MeasurementQuality.unstable => '波动较大，暂不显示米数',
        MeasurementQuality.warmingUp => '预热中，至少采集 10 个有效样本',
        null => '等待有效数据',
      };

  String _trend(DistanceEstimate? value) => switch (value?.trend) {
        DistanceTrend.approaching => '信号增强 · 可能正在靠近',
        DistanceTrend.receding => '信号减弱 · 可能正在远离',
        DistanceTrend.steady => '暂未发现明显变化',
        _ => '等待足够样本',
      };

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('距离测算')),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: _controller,
          builder: (context, child) {
            final c = _controller;
            final value = c.estimate;
            final calibrated = c.calibration.isCalibrated;
            final showDistance = calibrated &&
                value != null &&
                value.quality == MeasurementQuality.stable &&
                value.distanceMeters <= 30;
            final usable = c.connected && !c.paused && !c.stale && c.error == null;
            return ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Text(widget.tag.deviceName ?? widget.tag.displayId,
                    style: Theme.of(context).textTheme.titleLarge),
                Text(widget.tag.displayId,
                    style: const TextStyle(color: Color(0xFF8A94A6))),
                const SizedBox(height: 16),
                _Section(
                  title: '手机 → 标签 · RSSI 估算',
                  children: [
                    const SizedBox(height: 12),
                    Text(
                      _headline(value),
                      key: const Key('distance-headline'),
                      style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                            color: const Color(0xFF7DDDC4),
                            fontWeight: FontWeight.bold,
                          ),
                    ),
                    const SizedBox(height: 12),
                    Text(_quality(value)),
                    const SizedBox(height: 8),
                    Text(_trend(value)),
                    if (showDistance) ...[
                      const SizedBox(height: 8),
                      Text('信号波动映射范围：${_distance(value.lowerMeters)}'
                          ' ～ ${_distance(value.upperMeters)}'),
                      const Text(
                        '这不是实际误差界限，不包含遮挡、多径及模型偏差。',
                        style: TextStyle(fontSize: 12, color: Color(0xFFFFD48A)),
                      ),
                      if (value.distanceMeters < 1 || value.distanceMeters > 3)
                        const Text(
                          '当前处于 1～3 米标定跨度之外，外推误差可能更大。',
                          style: TextStyle(fontSize: 12, color: Color(0xFFFFD48A)),
                        ),
                    ],
                    const SizedBox(height: 12),
                    const Text(
                      '不是 UWB 精准查找，也不能提供方向箭头。请缓慢移动并保持手机朝向；'
                      '人体、墙体、金属货架可能让稳定读数也产生很大偏差。',
                      style: TextStyle(fontSize: 12, color: Color(0xFFB7C0CC)),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                _Section(
                  title: '实时信号 · 约每秒读取一次',
                  children: [
                    _row('连接状态', c.connected ? '已连接' : '已断开，请返回详情重连'),
                    _row('原始 RSSI', usable && c.history.isNotEmpty
                        ? '${c.history.last} dBm' : '--'),
                    _row('滤波 RSSI', value == null
                        ? '--' : '${value.filteredRssi.toStringAsFixed(1)} dBm'),
                    _row('原始窗口波动', value == null
                        ? '--' : '${value.rssiStdDev.toStringAsFixed(1)} dB'),
                    _row('当前有效样本', '${value?.sampleCount ?? c.history.length}'),
                    _row('最近有效数据', c.ageSeconds == null
                        ? '尚无' : '${c.ageSeconds} 秒前（5 秒过期）'),
                    if (c.history.length >= 2) ...[
                      const SizedBox(height: 12),
                      const Text('最近 30 个有效样本 · 原始 RSSI',
                          style: TextStyle(fontSize: 12)),
                      SizedBox(
                        height: 100,
                        width: double.infinity,
                        child: CustomPaint(painter: _RssiHistoryPainter(c.history)),
                      ),
                      const Text('固定刻度：底部 -110 dBm，顶部 -15 dBm',
                          style: TextStyle(fontSize: 11, color: Color(0xFF8A94A6))),
                    ],
                    if (c.error != null) _notice(c.error!),
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: c.loading || !c.connected || c.saving
                          ? null : _togglePause,
                      icon: Icon(c.paused ? Icons.play_arrow : Icons.pause),
                      label: Text(c.paused ? '继续测距' : '暂停测距'),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                _Section(
                  title: '两点实测标定 · 降低系统偏差',
                  children: [
                    Text(calibrated ? '已使用本机 / 当前标签标定' : '尚未标定，不显示假定米数'),
                    if (calibrated) ...[
                      _row('1 米参考 RSSI', '${c.calibration.refRssi.toStringAsFixed(1)} dBm'),
                      _row('路径损耗指数 n', c.calibration.pathLossExponent.toStringAsFixed(2)),
                    ],
                    const SizedBox(height: 8),
                    const Text(
                      '用卷尺量准手机到标签的间距，在开阔位置保持同一高度和朝向，'
                      '不要手掌包住标签。每个点先静置 3 秒，再采集 20 个有效样本；'
                      '采样期间不要移动或触发报警。',
                      style: TextStyle(fontSize: 13),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        FilledButton.tonal(
                          onPressed: c.loading || !c.connected || c.paused || c.capturing || c.saving
                              ? null : () => c.startCalibrationPoint(near: true),
                          child: Text(c.hasNearPoint ? '重新采集 1 米' : '① 采集 1 米'),
                        ),
                        FilledButton.tonal(
                          onPressed: c.loading || !c.connected || c.paused || c.capturing || c.saving || !c.hasNearPoint
                              ? null : () => c.startCalibrationPoint(near: false),
                          child: const Text('② 采集 3 米'),
                        ),
                        if (c.capturing)
                          OutlinedButton(
                            onPressed: () => c.cancelCalibration(),
                            child: const Text('取消本轮采样'),
                          ),
                      ],
                    ),
                    if (c.capturing) ...[
                      const SizedBox(height: 12),
                      LinearProgressIndicator(value: c.capturedSamples /
                          DistanceMeasurementController.calibrationSampleCount),
                      Text(c.settling
                          ? '正在静置，请保持 ${c.capturingNear ? 1 : 3} 米距离…'
                          : '有效样本：${c.capturedSamples} / 20'),
                    ],
                    if (c.saving) const Text('正在保存标定参数…'),
                    if (c.calibrationMessage != null) _notice(c.calibrationMessage!),
                    if (c.storageWarning != null) _notice(c.storageWarning!),
                    TextButton(
                      onPressed: c.loading || c.saving || c.capturing
                          ? null : () => unawaited(c.clearCalibration()),
                      child: const Text('清除当前标签的本机标定'),
                    ),
                    const Text(
                      '标定只适用于当前手机、标签及相似环境。完成后请在 2 米和 5 米处复核；'
                      '更换手机、标签发射功率、摆放方式或场地后应重新标定。',
                      style: TextStyle(fontSize: 12, color: Color(0xFF8A94A6)),
                    ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _row(String name, String value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Text('$name：$value'),
      );

  Widget _notice(String text) => Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(text,
            style: const TextStyle(fontSize: 12, color: Color(0xFFFFD48A))),
      );
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.children});
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 8),
              ...children,
            ],
          ),
        ),
      );
}

class _RssiHistoryPainter extends CustomPainter {
  _RssiHistoryPainter(this.samples);
  final List<int> samples;

  @override
  void paint(Canvas canvas, Size size) {
    final grid = Paint()
      ..color = const Color(0xFF33434D)
      ..strokeWidth = 1;
    for (var i = 1; i <= 3; i++) {
      final y = size.height * i / 4;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }
    if (samples.length < 2) return;
    final path = Path();
    for (var i = 0; i < samples.length; i++) {
      final x = i * size.width / math.max(1, samples.length - 1);
      final y = size.height * (1 - ((samples[i] + 110) / 95).clamp(0.0, 1.0));
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    canvas.drawPath(path, Paint()
      ..color = const Color(0xFF7DDDC4)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2);
  }

  @override
  bool shouldRepaint(covariant _RssiHistoryPainter oldDelegate) => true;
}
