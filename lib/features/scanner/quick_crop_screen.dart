import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../core/theme.dart';

/// شاشة قص وتصحيح منظور خفيفة: 4 مقابض حرة لتحديد أركان المستند بدقة.
/// تعيد قائمة الأركان الثمانية [x0, y0, x1, y1, x2, y2, x3, y3] بنسب 0..1 أو null عند الإلغاء.
class QuickCropScreen extends StatefulWidget {
  final Uint8List imageBytes;
  final int imageWidth;
  final int imageHeight;
  final List<double> initialCorners;

  const QuickCropScreen({
    super.key,
    required this.imageBytes,
    required this.imageWidth,
    required this.imageHeight,
    required this.initialCorners,
  });

  @override
  State<QuickCropScreen> createState() => _QuickCropScreenState();
}

class _QuickCropScreenState extends State<QuickCropScreen> {
  late List<double> _corners;
  int? _activeCorner;

  @override
  void initState() {
    super.initState();
    _corners = List<double>.from(widget.initialCorners);
  }

  void _resetFull() {
    setState(() {
      _corners = [0.0, 0.0, 1.0, 0.0, 1.0, 1.0, 0.0, 1.0];
    });
  }

  void _resetInitial() {
    setState(() {
      _corners = List<double>.from(widget.initialCorners);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: const Text('قص وتحديد أركان المستند'),
        actions: [
          IconButton(
            tooltip: 'كامل الصورة',
            onPressed: _resetFull,
            icon: const Icon(Icons.fullscreen),
          ),
          IconButton(
            tooltip: 'إعادة التلقائي',
            onPressed: _resetInitial,
            icon: const Icon(Icons.auto_fix_high),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: Center(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final imgAspect = widget.imageWidth / math.max(1, widget.imageHeight);
                  final boxAspect = constraints.maxWidth / math.max(1, constraints.maxHeight);
                  final double drawW;
                  final double drawH;
                  if (imgAspect > boxAspect) {
                    drawW = constraints.maxWidth - 24;
                    drawH = drawW / imgAspect;
                  } else {
                    drawH = constraints.maxHeight - 24;
                    drawW = drawH * imgAspect;
                  }

                  return SizedBox(
                    width: drawW,
                    height: drawH,
                    child: GestureDetector(
                      onPanStart: (d) {
                        final pos = d.localPosition;
                        int? bestIdx;
                        double bestDist = 42;
                        for (var i = 0; i < 4; i++) {
                          final cx = _corners[i * 2] * drawW;
                          final cy = _corners[i * 2 + 1] * drawH;
                          final dist = (pos - Offset(cx, cy)).distance;
                          if (dist < bestDist) {
                            bestDist = dist;
                            bestIdx = i;
                          }
                        }
                        _activeCorner = bestIdx;
                      },
                      onPanUpdate: (d) {
                        final idx = _activeCorner;
                        if (idx == null) return;
                        final nx = (d.localPosition.dx / drawW).clamp(0.0, 1.0);
                        final ny = (d.localPosition.dy / drawH).clamp(0.0, 1.0);
                        setState(() {
                          _corners[idx * 2] = nx;
                          _corners[idx * 2 + 1] = ny;
                        });
                      },
                      onPanEnd: (_) => _activeCorner = null,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          Image.memory(widget.imageBytes, fit: BoxFit.fill),
                          CustomPaint(
                            painter: _QuadPainter(corners: _corners),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
          SafeArea(
            top: false,
            child: Container(
              color: const Color(0xFF14181F),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: const BorderSide(color: Colors.white38),
                      ),
                      onPressed: () => Navigator.pop(context),
                      child: const Text('إلغاء'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 2,
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: AppColors.emerald,
                        foregroundColor: Colors.white,
                      ),
                      onPressed: () => Navigator.pop(context, _corners),
                      icon: const Icon(Icons.check),
                      label: const Text('تطبيق القص'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _QuadPainter extends CustomPainter {
  final List<double> corners;
  _QuadPainter({required this.corners});

  @override
  void paint(Canvas canvas, Size size) {
    final pts = [
      for (var i = 0; i < 4; i++) Offset(corners[i * 2] * size.width, corners[i * 2 + 1] * size.height),
    ];

    final path = Path()
      ..moveTo(pts[0].dx, pts[0].dy)
      ..lineTo(pts[1].dx, pts[1].dy)
      ..lineTo(pts[2].dx, pts[2].dy)
      ..lineTo(pts[3].dx, pts[3].dy)
      ..close();

    final maskPath = Path()
      ..addRect(Offset.zero & size)
      ..addPath(path, Offset.zero);
    maskPath.fillType = PathFillType.evenOdd;
    canvas.drawPath(maskPath, Paint()..color = Colors.black.withValues(alpha: 0.45));

    canvas.drawPath(
      path,
      Paint()
        ..color = AppColors.gold
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5,
    );

    final fill = Paint()..color = Colors.white;
    final stroke = Paint()
      ..color = AppColors.navy
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5;
    for (final p in pts) {
      canvas.drawCircle(p, 11, fill);
      canvas.drawCircle(p, 11, stroke);
    }
  }

  @override
  bool shouldRepaint(covariant _QuadPainter old) => true;
}
