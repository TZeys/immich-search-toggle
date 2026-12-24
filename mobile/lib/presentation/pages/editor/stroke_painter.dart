import 'package:flutter/material.dart';
import 'package:immich_mobile/domain/models/media_edit.model.dart';

class StrokePainter extends CustomPainter {
  final List<EditStroke> strokes;

  const StrokePainter(this.strokes);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    for (final stroke in strokes) {
      if (stroke.points.isEmpty) {
        continue;
      }
      final width = stroke.width * size.width;
      if (stroke.points.length == 1) {
        final center = stroke.points.first.scale(size.width, size.height);
        canvas.drawCircle(center, width / 2, Paint()..color = stroke.color);
        continue;
      }
      canvas.drawPath(
        stroke.toPath(size),
        Paint()
          ..color = stroke.color
          ..strokeWidth = width
          ..style = PaintingStyle.stroke
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
    }
  }

  @override
  bool shouldRepaint(StrokePainter oldDelegate) => !identical(oldDelegate.strokes, strokes);
}
