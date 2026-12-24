import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/media_edit.model.dart';
import 'package:immich_mobile/presentation/pages/editor/video_trimmer.widget.dart';

void main() {
  const line = EditStroke(points: [Offset(0.1, 0.5), Offset(0.9, 0.5)], width: 0.02, color: Color(0xFFFF0000));

  test('an untouched spec counts as empty', () {
    expect(const MediaEditSpec().isEmpty, isTrue);
    expect(const MediaEditSpec(quarterTurns: 4).isEmpty, isTrue);
    expect(const MediaEditSpec(quarterTurns: 1).isEmpty, isFalse);
    expect(const MediaEditSpec(crop: Rect.fromLTRB(0, 0, 0.5, 1)).isEmpty, isFalse);
    expect(const MediaEditSpec(strokes: [line]).isEmpty, isFalse);
    expect(const MediaEditSpec(startMs: 0, endMs: 900).isEmpty, isFalse);
  });

  test('the map has the shape the native side reads', () {
    final map = const MediaEditSpec(
      crop: Rect.fromLTRB(0.25, 0.5, 0.75, 1),
      quarterTurns: 3,
      flipVertical: true,
      strokes: [line],
      startMs: 100,
      endMs: 900,
    ).toMap();
    expect(map['crop'], [0.25, 0.5, 0.5, 0.5]);
    expect(map['quarterTurns'], 3);
    expect(map['flipHorizontal'], false);
    expect(map['flipVertical'], true);
    expect(map['startMs'], 100);
    expect(map['endMs'], 900);
    expect(map['strokes'], [
      {
        'points': [0.1, 0.5, 0.9, 0.5],
        'width': 0.02,
        'color': 0xFFFF0000,
      },
    ]);
  });

  test('the eraser reaches a line but not the space around it', () {
    expect(line.touches(const Offset(0.5, 0.5), 0.01, 1), isTrue);
    expect(line.touches(const Offset(0.5, 0.515), 0.01, 1), isTrue);
    expect(line.touches(const Offset(0.5, 0.6), 0.01, 1), isFalse);
    expect(line.touches(const Offset(0.95, 0.5), 0.01, 1), isFalse);
    expect(line.touches(const Offset(0.5, 0.53), 0.01, 2), isTrue);
  });

  test('trim times', () {
    expect(formatTrimTime(0), '0:00.0');
    expect(formatTrimTime(9960), '0:10.0');
    expect(formatTrimTime(65400), '1:05.4');
  });
}
