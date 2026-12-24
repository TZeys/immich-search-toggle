import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

enum MediaSaveMode { copy, original }

@immutable
class EditStroke {
  final List<Offset> points;
  final double width;
  final Color color;

  const EditStroke({required this.points, required this.width, required this.color});

  EditStroke add(Offset point) => EditStroke(points: [...points, point], width: width, color: color);

  Path toPath(Size size) {
    final scaled = points.map((p) => p.scale(size.width, size.height)).toList(growable: false);
    final path = Path()..moveTo(scaled.first.dx, scaled.first.dy);
    for (var i = 1; i < scaled.length - 1; i++) {
      final end = Offset.lerp(scaled[i], scaled[i + 1], 0.5)!;
      path.quadraticBezierTo(scaled[i].dx, scaled[i].dy, end.dx, end.dy);
    }
    path.lineTo(scaled.last.dx, scaled.last.dy);
    return path;
  }

  bool touches(Offset point, double radius, double aspectRatio) {
    Offset square(Offset o) => Offset(o.dx, o.dy / aspectRatio);
    final target = square(point);
    final reach = radius + width / 2;
    for (var i = 0; i < points.length; i++) {
      final a = square(points[i]);
      final b = square(points[i + 1 < points.length ? i + 1 : i]);
      final ab = b - a;
      final t = ab.distanceSquared == 0
          ? 0.0
          : (((target - a).dx * ab.dx + (target - a).dy * ab.dy) / ab.distanceSquared).clamp(0.0, 1.0);
      if ((target - (a + ab * t)).distance <= reach) {
        return true;
      }
    }
    return false;
  }

  Map<String, Object> toMap() => {
    'points': [
      for (final p in points) ...[p.dx, p.dy],
    ],
    'width': width,
    'color': color.toARGB32(),
  };
}

@immutable
class MediaEditSpec {
  static const fullFrame = Rect.fromLTRB(0, 0, 1, 1);

  final Rect crop;
  final int quarterTurns;
  final bool flipHorizontal;
  final bool flipVertical;
  final List<EditStroke> strokes;
  final int? startMs;
  final int? endMs;

  const MediaEditSpec({
    this.crop = fullFrame,
    this.quarterTurns = 0,
    this.flipHorizontal = false,
    this.flipVertical = false,
    this.strokes = const [],
    this.startMs,
    this.endMs,
  });

  bool get isEmpty =>
      crop == fullFrame &&
      quarterTurns % 4 == 0 &&
      !flipHorizontal &&
      !flipVertical &&
      strokes.isEmpty &&
      startMs == null &&
      endMs == null;

  Map<String, Object?> toMap() => {
    'crop': [crop.left, crop.top, crop.width, crop.height],
    'quarterTurns': quarterTurns,
    'flipHorizontal': flipHorizontal,
    'flipVertical': flipVertical,
    'strokes': strokes.map((s) => s.toMap()).toList(growable: false),
    'startMs': startMs,
    'endMs': endMs,
  };
}

class MediaEditSource {
  final String directory;
  final String path;
  final String previewPath;
  final int width;
  final int height;
  final int durationMs;
  final bool isVideo;

  const MediaEditSource({
    required this.directory,
    required this.path,
    required this.previewPath,
    required this.width,
    required this.height,
    required this.durationMs,
    required this.isVideo,
  });

  double get aspectRatio => width / height;
}
