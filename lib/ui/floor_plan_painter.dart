import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../config/beacon_config.dart';
import '../models/anchor.dart';
import '../models/fix.dart';

/// 平面图渲染：网格、锚点、测距圆、轨迹、当前位置与不确定度。
class FloorPlanPainter extends CustomPainter {
  FloorPlanPainter({
    required this.plan,
    required this.anchors,
    required this.ranges,
    required this.fix,
    required this.trail,
  });

  final PlanSize plan;
  final List<Anchor> anchors;

  /// identity -> 当前测距结果（米）
  final Map<String, double> ranges;
  final PositionFix? fix;
  final List<Offset> trail;

  static const List<Color> palette = <Color>[
    Color(0xFF37D6A6),
    Color(0xFF4CB8F5),
    Color(0xFFF5A623),
    Color(0xFFB07BFF),
    Color(0xFFFF7A8A),
    Color(0xFF9BD85A),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final layout = _Layout.of(size, plan);

    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(16)),
      Paint()..color = const Color(0xFF101820),
    );

    _drawGrid(canvas, layout);
    _drawCircles(canvas, layout);
    _drawTrail(canvas, layout);
    _drawAnchors(canvas, layout);
    _drawFix(canvas, layout);
    _drawScaleBar(canvas, layout, size);
  }

  void _drawGrid(Canvas canvas, _Layout layout) {
    final grid = Paint()
      ..color = const Color(0x12FFFFFF)
      ..strokeWidth = 1;

    final width = plan.width * layout.scale;
    final height = plan.height * layout.scale;

    for (var i = 1; i <= plan.width.floor(); i++) {
      final x = layout.ox + i * layout.scale;
      canvas.drawLine(Offset(x, layout.oy), Offset(x, layout.oy + height), grid);
    }
    for (var j = 1; j <= plan.height.floor(); j++) {
      final y = layout.oy + j * layout.scale;
      canvas.drawLine(Offset(layout.ox, y), Offset(layout.ox + width, y), grid);
    }

    canvas.drawRect(
      Rect.fromLTWH(layout.ox, layout.oy, width, height),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..color = const Color(0x33FFFFFF),
    );
  }

  void _drawCircles(Canvas canvas, _Layout layout) {
    for (var i = 0; i < anchors.length; i++) {
      final anchor = anchors[i];
      final distance = ranges[anchor.identity];
      if (distance == null) continue;

      final color = palette[i % palette.length];
      canvas.drawCircle(
        layout.map(anchor.x, anchor.y),
        distance * layout.scale,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2
          ..color = color.withOpacity(0.28),
      );
    }
  }

  void _drawTrail(Canvas canvas, _Layout layout) {
    if (trail.length < 2) return;

    for (var i = 1; i < trail.length; i++) {
      final alpha = 0.08 + 0.32 * (i / trail.length);
      canvas.drawLine(
        layout.map(trail[i - 1].dx, trail[i - 1].dy),
        layout.map(trail[i].dx, trail[i].dy),
        Paint()
          ..color = const Color(0xFF37D6A6).withOpacity(alpha)
          ..strokeWidth = 2
          ..strokeCap = StrokeCap.round,
      );
    }
  }

  void _drawAnchors(Canvas canvas, _Layout layout) {
    for (var i = 0; i < anchors.length; i++) {
      final anchor = anchors[i];
      final color = palette[i % palette.length];
      final center = layout.map(anchor.x, anchor.y);

      canvas.drawCircle(
        center,
        7,
        Paint()..color = color.withOpacity(0.22),
      );
      canvas.drawCircle(center, 3.5, Paint()..color = color);

      _label(
        canvas,
        anchor.name,
        Offset(center.dx - 16, center.dy - 26),
        color: color.withOpacity(0.9),
        fontSize: 11,
      );
    }
  }

  void _drawFix(Canvas canvas, _Layout layout) {
    final current = fix;
    if (current == null) return;

    final center = layout.map(current.x, current.y);
    final stale = current.stale;
    final color = stale ? const Color(0xFF9AA5B1) : const Color(0xFFFFFFFF);

    final accuracyRadius =
        (current.accuracy * layout.scale).clamp(6.0, 400.0).toDouble();
    canvas.drawCircle(
      center,
      accuracyRadius,
      Paint()..color = const Color(0x2237D6A6),
    );
    canvas.drawCircle(
      center,
      accuracyRadius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = const Color(0x6637D6A6),
    );

    canvas.drawCircle(center, 8, Paint()..color = color.withOpacity(0.25));
    canvas.drawCircle(center, 4.5, Paint()..color = color);
    canvas.drawCircle(
      center,
      4.5,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = const Color(0xFF0B1116),
    );

    if (current.speed > 0.4) {
      final scale = math.min(28.0, current.speed * 12);
      final norm = math.sqrt(current.vx * current.vx + current.vy * current.vy);
      if (norm > 1e-6) {
        final end = Offset(
          center.dx + current.vx / norm * scale,
          center.dy + current.vy / norm * scale,
        );
        canvas.drawLine(
          center,
          end,
          Paint()
            ..color = const Color(0xFF37D6A6)
            ..strokeWidth = 2
            ..strokeCap = StrokeCap.round,
        );
      }
    }
  }

  void _drawScaleBar(Canvas canvas, _Layout layout, Size size) {
    final y = size.height - 14;
    final left = 14.0;
    canvas.drawLine(
      Offset(left, y),
      Offset(left + layout.scale, y),
      Paint()
        ..color = const Color(0x99FFFFFF)
        ..strokeWidth = 2,
    );
    _label(
      canvas,
      '1 m',
      Offset(left + layout.scale + 6, y - 9),
      color: const Color(0x99FFFFFF),
      fontSize: 10,
    );
  }

  void _label(
    Canvas canvas,
    String text,
    Offset at, {
    required Color color,
    double fontSize = 11,
  }) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: color,
          fontSize: fontSize,
          fontWeight: FontWeight.w500,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    painter.paint(canvas, at);
  }

  @override
  bool shouldRepaint(covariant FloorPlanPainter oldDelegate) => true;
}

class _Layout {
  const _Layout(this.scale, this.ox, this.oy);

  final double scale;
  final double ox;
  final double oy;

  Offset map(double x, double y) => Offset(ox + x * scale, oy + y * scale);

  static _Layout of(Size size, PlanSize plan) {
    final scale =
        math.min(size.width / plan.width, size.height / plan.height) * 0.94;
    final ox = (size.width - plan.width * scale) / 2;
    final oy = (size.height - plan.height * scale) / 2;
    return _Layout(scale, ox, oy);
  }
}
