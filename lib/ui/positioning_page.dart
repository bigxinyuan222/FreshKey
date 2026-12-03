import 'dart:async';

import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

import '../config/beacon_config.dart';
import '../models/fix.dart';
import '../models/observation.dart';
import '../positioning/engine.dart';
import '../services/ble_scanner.dart';
import 'calibration_page.dart';
import 'floor_plan_painter.dart';

class PositioningPage extends StatefulWidget {
  const PositioningPage({super.key, required this.config});

  final BeaconConfig config;

  @override
  State<PositioningPage> createState() => _PositioningPageState();
}

class _PositioningPageState extends State<PositioningPage> {
  final BeaconScanner _scanner = BeaconScanner();
  late final PositioningEngine _engine;

  StreamSubscription<BeaconObservation>? _obsSub;
  Timer? _timer;
  EngineSnapshot? _snapshot;
  final List<Offset> _trail = <Offset>[];

  bool _running = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _engine = PositioningEngine(config: widget.config);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _obsSub?.cancel();
    _scanner.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    setState(() => _error = null);

    final granted = await _ensurePermissions();
    if (!granted) {
      setState(() => _error = '蓝牙或定位权限被拒绝，请在系统设置中允许后重试');
      return;
    }

    try {
      await _scanner.start();
    } catch (error) {
      setState(() => _error = _scanner.lastError ?? error.toString());
      return;
    }

    _engine.reset();
    _trail.clear();

    _obsSub = _scanner.observations.listen(_engine.onObservation);
    _timer = Timer.periodic(
      const Duration(milliseconds: 400),
      (_) => _refresh(),
    );

    setState(() => _running = true);
  }

  Future<void> _stop() async {
    _timer?.cancel();
    _timer = null;
    await _obsSub?.cancel();
    _obsSub = null;
    await _scanner.stop();
    if (mounted) {
      setState(() => _running = false);
    }
  }

  void _refresh() {
    final snapshot = _engine.step(DateTime.now());
    final current = snapshot.fix;

    if (!mounted) return;
    setState(() {
      _snapshot = snapshot;
      if (current != null && !current.stale) {
        _trail.add(Offset(current.x, current.y));
        if (_trail.length > 150) {
          _trail.removeAt(0);
        }
      }
    });
  }

  Future<bool> _ensurePermissions() async {
    try {
      final statuses = await <Permission>[
        Permission.bluetoothScan,
        Permission.bluetoothConnect,
        Permission.locationWhenInUse,
      ].request();

      final scan = statuses[Permission.bluetoothScan];
      final connect = statuses[Permission.bluetoothConnect];
      if (scan == null && connect == null) {
        // iOS 不通过 permission_handler 暴露这两项，系统会在首次扫描时弹窗
        return true;
      }
      return scan != PermissionStatus.permanentlyDenied &&
          connect != PermissionStatus.permanentlyDenied;
    } catch (_) {
      return true;
    }
  }

  void _openCalibration() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => CalibrationPage(
          config: widget.config,
          scanner: _scanner,
        ),
      ),
    );
  }

  Map<String, double> _rangesOf(EngineSnapshot? snapshot) {
    final result = <String, double>{};
    if (snapshot == null) return result;
    for (final state in snapshot.states) {
      final distance = state.distance;
      if (distance != null && state.alive) {
        result[state.anchor.identity] = distance;
      }
    }
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = _snapshot;
    final current = snapshot?.fix;

    return Scaffold(
      appBar: AppBar(
        title: const Text('信标定位'),
        actions: [
          IconButton(
            tooltip: 'RSSI 标定',
            onPressed: _openCalibration,
            icon: const Icon(Icons.tune),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (_error != null) _ErrorBanner(message: _error!),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: AspectRatio(
                  aspectRatio: widget.config.plan.width / widget.config.plan.height,
                  child: CustomPaint(
                    painter: FloorPlanPainter(
                      plan: widget.config.plan,
                      anchors: widget.config.anchors,
                      ranges: _rangesOf(snapshot),
                      fix: current,
                      trail: _trail,
                    ),
                  ),
                ),
              ),
            ),
            _MetricsRow(fix: current, method: snapshot?.method),
            const SizedBox(height: 4),
            Expanded(child: _anchorList(snapshot)),
            _Controls(
              running: _running,
              onStart: _start,
              onStop: _stop,
            ),
          ],
        ),
      ),
    );
  }

  Widget _anchorList(EngineSnapshot? snapshot) {
    final states = snapshot?.states ?? const <AnchorState>[];

    if (states.isEmpty) {
      return const Center(
        child: Text(
          '配置里没有锚点，先编辑 assets/config/beacons.json',
          style: TextStyle(color: Color(0xFF8A94A6)),
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      itemCount: states.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        final state = states[index];
        return _AnchorTile(state: state, index: index);
      },
    );
  }
}

class _AnchorTile extends StatelessWidget {
  const _AnchorTile({required this.state, required this.index});

  final AnchorState state;
  final int index;

  static const List<Color> _palette = FloorPlanPainter.palette;

  @override
  Widget build(BuildContext context) {
    final color = _palette[index % _palette.length];
    final distance = state.distance;
    final raw = state.rawRssi;
    final smoothed = state.smoothedRssi;

    final subtitle = <String>[
      if (raw != null) '原始 ${raw}dBm',
      if (smoothed != null) '平滑 ${smoothed.toStringAsFixed(1)}dBm',
      if (state.sigma != null) 'σ ${state.sigma!.toStringAsFixed(2)}m',
      if (state.ageSeconds.isFinite && state.ageSeconds > 0)
        '${state.ageSeconds.toStringAsFixed(1)}s 前',
    ].join('  ·  ');

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: const Color(0xFF151E27),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: state.used ? color.withOpacity(0.45) : const Color(0x14FFFFFF),
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(
              color: state.alive ? color : const Color(0xFF3A4350),
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      state.anchor.name,
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (state.used)
                      Container(
                        padding:
                            const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: color.withOpacity(0.16),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          '参与解算',
                          style: TextStyle(fontSize: 10, color: color),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  subtitle,
                  style: const TextStyle(
                    fontSize: 11,
                    color: Color(0xFF8A94A6),
                  ),
                ),
              ],
            ),
          ),
          Text(
            distance == null ? '--' : '${distance.toStringAsFixed(2)}m',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: state.alive ? Colors.white : const Color(0xFF5C6672),
            ),
          ),
        ],
      ),
    );
  }
}

class _MetricsRow extends StatelessWidget {
  const _MetricsRow({required this.fix, required this.method});

  final PositionFix? fix;
  final String? method;

  @override
  Widget build(BuildContext context) {
    final current = fix;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Row(
        children: [
          Expanded(
            child: _Metric(
              label: '坐标 (m)',
              value: current == null
                  ? '--'
                  : '${current.x.toStringAsFixed(2)}, ${current.y.toStringAsFixed(2)}',
            ),
          ),
          Expanded(
            child: _Metric(
              label: '不确定度',
              value: current == null
                  ? '--'
                  : '±${current.accuracy.toStringAsFixed(1)}m',
            ),
          ),
          Expanded(
            child: _Metric(
              label: '解算方式',
              value: _labelOf(method),
            ),
          ),
        ],
      ),
    );
  }

  String _labelOf(String? method) {
    switch (method) {
      case 'trilateration':
        return '三边定位';
      case 'centroid':
        return '质心(锚点<3)';
      case 'single-anchor':
        return '单信标';
      case 'no-signal':
        return '无信号';
      default:
        return '待机';
    }
  }
}

class _Metric extends StatelessWidget {
  const _Metric({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(fontSize: 11, color: Color(0xFF8A94A6)),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        ),
      ],
    );
  }
}

class _Controls extends StatelessWidget {
  const _Controls({
    required this.running,
    required this.onStart,
    required this.onStop,
  });

  final bool running;
  final VoidCallback onStart;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      child: SizedBox(
        height: 48,
        width: double.infinity,
        child: FilledButton.icon(
          onPressed: running ? onStop : onStart,
          icon: Icon(running ? Icons.stop_circle_outlined : Icons.sensors),
          label: Text(running ? '停止扫描' : '开始扫描并定位'),
        ),
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0x33FF6B6B),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        message,
        style: const TextStyle(color: Color(0xFFFFB4B4), fontSize: 12),
      ),
    );
  }
}
