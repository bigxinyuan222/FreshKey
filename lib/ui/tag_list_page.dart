import 'dart:async';

import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

import '../models/tag_device.dart';
import '../services/ble_scanner.dart';
import 'tag_detail_page.dart';

/// 周边标签列表页：直连模式的首页。
class TagListPage extends StatefulWidget {
  const TagListPage({super.key, required this.scanner});

  final BleScanner scanner;

  @override
  State<TagListPage> createState() => _TagListPageState();
}

class _TagListPageState extends State<TagListPage> {
  StreamSubscription<TagDevice>? _sub;
  Timer? _refresh;
  List<TagDevice> _tags = <TagDevice>[];
  bool _running = false;
  String? _error;

  @override
  void dispose() {
    _refresh?.cancel();
    _sub?.cancel();
    super.dispose();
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
      if (scan == null && connect == null) return true;
      return scan != PermissionStatus.permanentlyDenied &&
          connect != PermissionStatus.permanentlyDenied;
    } catch (_) {
      return true;
    }
  }

  Future<void> _start() async {
    setState(() => _error = null);

    final granted = await _ensurePermissions();
    if (!granted) {
      setState(() => _error = '蓝牙或定位权限被拒绝，请在系统设置中允许后重试');
      return;
    }

    try {
      await widget.scanner.start();
    } catch (error) {
      setState(() => _error = widget.scanner.lastError ?? error.toString());
      return;
    }

    _sub = widget.scanner.tags.listen((_) => _refreshSnapshot());
    _refresh = Timer.periodic(const Duration(seconds: 1), _tick);
    _refreshSnapshot();
    setState(() => _running = true);
  }

  Future<void> _stop() async {
    _refresh?.cancel();
    _refresh = null;
    await _sub?.cancel();
    _sub = null;
    await widget.scanner.stop();
    if (mounted) setState(() => _running = false);
  }

  void _tick(Timer _) => _refreshSnapshot();

  void _refreshSnapshot() {
    if (!mounted) return;
    // 测试阶段仅显示名称以 RDL 开头的设备，保留底层完整扫描结果。
    final tags = widget.scanner.snapshot.values
        .where((tag) => tag.deviceName?.startsWith('RDL') ?? false)
        .toList()
      ..sort((a, b) {
        // 已知身份标签置顶，其余按平滑 RSSI 降序
        if (a.isKnownTag != b.isKnownTag) return a.isKnownTag ? -1 : 1;
        return b.rssi.compareTo(a.rssi);
      });
    setState(() => _tags = tags);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('周边标签')),
      body: SafeArea(
        child: Column(
          children: [
            if (_error != null) _ErrorBanner(message: _error!),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _running
                          ? '正在扫描 · ${_tags.length} 枚 RDL 标签'
                          : '未扫描 · 仅显示 RDL 开头的设备',
                      style: const TextStyle(color: Color(0xFFB7C0CC)),
                    ),
                  ),
                  SizedBox(
                    height: 44,
                    child: FilledButton.icon(
                      onPressed: _running ? _stop : _start,
                      icon: Icon(_running ? Icons.stop_circle_outlined : Icons.sensors),
                      label: Text(_running ? '停止扫描' : '开始扫描'),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: _tags.isEmpty
                  ? Center(
                      child: Text(
                        _running
                            ? '暂未发现 RDL 开头的设备，等待广播…'
                            : '点击「开始扫描」查找 RDL 设备',
                        style: const TextStyle(color: Color(0xFF8A94A6)),
                      ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      itemCount: _tags.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (context, index) => _TagCard(
                        tag: _tags[index],
                        onTap: () => _openDetail(_tags[index]),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  void _openDetail(TagDevice tag) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => TagDetailPage(scanner: widget.scanner, tag: tag),
      ),
    );
  }
}

class _TagCard extends StatelessWidget {
  const _TagCard({required this.tag, required this.onTap});

  final TagDevice tag;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final age = DateTime.now().difference(tag.lastSeen).inSeconds;
    final tierColor = switch (tag.signalTier) {
      '很近' => const Color(0xFF37D6A6),
      '近' => const Color(0xFF4CB8F5),
      '中等' => const Color(0xFFF5A623),
      _ => const Color(0xFF8A94A6),
    };

    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF151E27),
        borderRadius: BorderRadius.circular(12),
        border: tag.isKnownTag
            ? Border.all(color: const Color(0xFF37D6A6), width: 1.5)
            : null,
      ),
      child: ListTile(
        onTap: onTap,
        leading: Icon(Icons.bluetooth, color: tierColor),
        title: Text(
          tag.deviceName ?? tag.displayId,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: Text(
          '${tag.identityLabel}  ·  ${tag.rssi}dBm  ·  ${tag.signalTier}',
          style: const TextStyle(fontSize: 12, color: Color(0xFF8A94A6)),
        ),
        trailing: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            if (tag.isKnownTag)
              Container(
                margin: const EdgeInsets.only(bottom: 4),
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFF37D6A6).withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Text(
                  '我的标签',
                  style: TextStyle(
                    fontSize: 11,
                    color: Color(0xFF37D6A6),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            Text(
              '${age}s 前',
              style: const TextStyle(fontSize: 11, color: Color(0xFF5C6672)),
            ),
          ],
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
