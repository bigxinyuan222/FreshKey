import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../config/beacon_config.dart';
import '../models/anchor.dart';
import '../models/observation.dart';
import '../positioning/path_loss.dart';
import '../services/ble_scanner.dart';

/// 两点标定页：在两个已知距离处各采一段 RSSI，
/// 联立对数模型同时拟合衰减因子 n 和 1 米参考 RSSI（refRssi）。
///
/// 只采一个距离时，refRssi 必须依赖一个预设的 n；两点标定把 n 也解出来，
/// 不会再把厂商出厂的 txPower 当成现场值用。
class CalibrationPage extends StatefulWidget {
  const CalibrationPage({
    super.key,
    required this.config,
    required this.scanner,
  });

  final BeaconConfig config;
  final BeaconScanner scanner;

  @override
  State<CalibrationPage> createState() => _CalibrationPageState();
}

class _Slot {
  _Slot({required this.label, required this.initialDistance})
      : distance = TextEditingController(text: initialDistance);

  final String label;
  final TextEditingController distance;
  final List<int> samples = <int>[];
  int? liveRssi;
  StreamSubscription<BeaconObservation>? sub;
  bool collecting = false;

  double get mean => samples.isEmpty
      ? 0
      : samples.reduce((a, b) => a + b) / samples.length;

  double get std {
    if (samples.length < 2) return 0;
    final mean = this.mean;
    var acc = 0.0;
    for (final s in samples) {
      acc += (s - mean) * (s - mean);
    }
    return math.sqrt(acc / (samples.length - 1));
  }

  void dispose() {
    sub?.cancel();
    distance.dispose();
  }
}

class _CalibrationPageState extends State<CalibrationPage> {
  late final _Slot _near = _Slot(label: '近点', initialDistance: '0.5');
  late final _Slot _far = _Slot(label: '远点', initialDistance: '2.0');

  bool _startedByMe = false;
  String? _error;
  String? _warning;
  PathLossFit? _fit;
  double? _residual;
  int _index = 0;

  List<Anchor> get _anchors => widget.config.anchors;
  List<_Slot> get _slots => [_near, _far];

  @override
  void dispose() {
    for (final slot in _slots) {
      slot.dispose();
    }
    if (_startedByMe) {
      widget.scanner.stop();
    }
    super.dispose();
  }

  Future<bool> _ensureScanner() async {
    if (widget.scanner.isRunning) return true;
    try {
      await widget.scanner.start();
      _startedByMe = true;
      return true;
    } catch (error) {
      _error = widget.scanner.lastError ?? error.toString();
      return false;
    }
  }

  Future<void> _startCollect(_Slot slot) async {
    if (_anchors.isEmpty) {
      setState(() => _error = '配置里没有锚点');
      return;
    }

    setState(() {
      _error = null;
      _warning = null;
      _fit = null;
      _residual = null;
      slot.samples.clear();
      slot.liveRssi = null;
      slot.collecting = true;
    });

    final ok = await _ensureScanner();
    if (!ok) {
      slot.collecting = false;
      setState(() {});
      return;
    }

    final target = _anchors[_index];
    slot.sub = widget.scanner.observations
        .where((obs) => obs.identity == target.identity)
        .listen((obs) {
      if (!mounted) return;
      setState(() {
        slot.liveRssi = obs.rssi;
        if (slot.collecting && slot.samples.length < 120) {
          slot.samples.add(obs.rssi);
        }
      });
    });
  }

  Future<void> _stopCollect(_Slot slot) async {
    slot.collecting = false;
    await slot.sub?.cancel();
    slot.sub = null;

    if (!_slots.any((s) => s.collecting) && _startedByMe) {
      await widget.scanner.stop();
      _startedByMe = false;
    }
    if (mounted) setState(() {});
  }

  void _fitModel() {
    if (_anchors.isEmpty) {
      setState(() => _error = '配置里没有锚点');
      return;
    }
    for (final slot in _slots) {
      if (slot.samples.isEmpty) {
        setState(() => _error = '${slot.label}还没有采样数据，先采一会儿');
        return;
      }
    }

    final d1 = double.tryParse(_near.distance.text.trim());
    final d2 = double.tryParse(_far.distance.text.trim());

    if (d1 == null || d1 <= 0) {
      setState(() => _error = '近点距离必须大于 0 米');
      return;
    }
    if (d2 == null || d2 <= 0) {
      setState(() => _error = '远点距离必须大于 0 米');
      return;
    }
    if ((d1 - d2).abs() < 0.05) {
      setState(() => _error = '两点距离要拉开，建议近点 0.5m、远点 2m 以上');
      return;
    }

    PathLossFit fit;
    try {
      fit = fitTwoPoints(
        d1: d1,
        r1: _near.mean,
        d2: d2,
        r2: _far.mean,
      );
    } on ArgumentError catch (e) {
      setState(() => _error = e.message ?? '标定失败');
      return;
    }

    final expectedNear = expectedRssi(
      distance: d1,
      refRssi: fit.refRssi,
      n: fit.n,
    );
    final residual = (_near.mean - expectedNear).abs();

    setState(() {
      _error = null;
      _fit = fit;
      _residual = residual;
      _warning = fit.n < 0.8 || fit.n > 4.5
          ? '拟合出的 n = ${fit.n.toStringAsFixed(2)} 超出常见范围 0.8–4.5，检查两点距离是否量准、RSSI 是否受遮挡'
          : null;
    });
  }

  String get _snippet {
    final anchor = _anchors[_index];
    final fit = _fit!;
    return '{\n'
        '  "id": "${anchor.id}",\n'
        '  "refRssi": ${fit.refRssi.toStringAsFixed(1)},\n'
        '  "pathLossExponent": ${fit.n.toStringAsFixed(2)},\n'
        '  "biasDb": 0.0\n'
        '}';
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: _snippet));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已复制到剪贴板')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final collecting = _slots.any((s) => s.collecting);

    return Scaffold(
      appBar: AppBar(title: const Text('两点 RSSI 标定')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFF151E27),
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Text(
                '在近点（建议 0.5m）和远点（建议 2.0–3.0m）各采 30 秒以上，'
                '两点保持同一手机高度、同一朝向、避开人体遮挡。'
                '拟合出的 n 和 refRssi 一起写回配置，不要再用厂商出厂的 txPower 值。',
                style: TextStyle(fontSize: 13, height: 1.6, color: Color(0xFFB7C0CC)),
              ),
            ),
            const SizedBox(height: 16),
            DropdownButtonFormField<int>(
              value: _anchors.isEmpty ? null : _index,
              decoration: const InputDecoration(
                labelText: '目标信标',
                border: OutlineInputBorder(),
              ),
              items: [
                for (var i = 0; i < _anchors.length; i++)
                  DropdownMenuItem<int>(
                    value: i,
                    child: Text('${_anchors[i].name}  (${_anchors[i].id})'),
                  ),
              ],
              onChanged: collecting
                  ? null
                  : (value) {
                      if (value == null) return;
                      setState(() {
                        _index = value;
                        for (final slot in _slots) {
                          slot.samples.clear();
                          slot.liveRssi = null;
                        }
                        _fit = null;
                        _residual = null;
                      });
                    },
            ),
            const SizedBox(height: 16),
            _slotCard(_near),
            const SizedBox(height: 12),
            _slotCard(_far),
            const SizedBox(height: 16),
            SizedBox(
              height: 48,
              child: OutlinedButton(
                onPressed: _fitModel,
                child: const Text('拟合 n 与 refRssi'),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                style: const TextStyle(color: Color(0xFFFFB4B4), fontSize: 12),
              ),
            ],
            if (_warning != null) ...[
              const SizedBox(height: 12),
              Text(
                _warning!,
                style: const TextStyle(color: Color(0xFFF5A623), fontSize: 12),
              ),
            ],
            if (_fit != null) ...[
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFF10231E),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0x4437D6A6)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'refRssi = ${_fit!.refRssi.toStringAsFixed(1)} dBm   '
                      'n = ${_fit!.n.toStringAsFixed(2)}',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF37D6A6),
                      ),
                    ),
                    if (_residual != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        '近点残差 ${_residual!.toStringAsFixed(1)} dB'
                        '（模型反推值与实测均值的差，越小越一致）',
                        style: const TextStyle(
                          fontSize: 11,
                          color: Color(0xFF8A94A6),
                        ),
                      ),
                    ],
                    const SizedBox(height: 10),
                    SelectableText(
                      _snippet,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 12,
                        color: Color(0xFFB7C0CC),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton.icon(
                        onPressed: _copy,
                        icon: const Icon(Icons.copy, size: 16),
                        label: const Text('复制字段'),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _slotCard(_Slot slot) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF151E27),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                slot.label,
                style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
              ),
              const SizedBox(width: 12),
              SizedBox(
                width: 120,
                child: TextField(
                  controller: slot.distance,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                    labelText: '距离 (m)',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: SizedBox(
                  height: 40,
                  child: FilledButton.icon(
                    onPressed: slot.collecting
                        ? () => _stopCollect(slot)
                        : () => _startCollect(slot),
                    icon: Icon(slot.collecting ? Icons.stop : Icons.play_arrow),
                    label: Text(slot.collecting ? '结束采集' : '开始采集'),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _Stat(label: '样本数', value: '${slot.samples.length}'),
              ),
              Expanded(
                child: _Stat(
                  label: '均值',
                  value: slot.samples.isEmpty
                      ? '--'
                      : '${slot.mean.toStringAsFixed(1)}dBm',
                ),
              ),
              Expanded(
                child: _Stat(
                  label: '标准差',
                  value: slot.samples.isEmpty ? '--' : slot.std.toStringAsFixed(1),
                ),
              ),
              Expanded(
                child: _Stat(
                  label: '当前',
                  value: slot.liveRssi == null ? '--' : '${slot.liveRssi}',
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(fontSize: 11, color: Color(0xFF8A94A6))),
        const SizedBox(height: 2),
        Text(
          value,
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
      ],
    );
  }
}
