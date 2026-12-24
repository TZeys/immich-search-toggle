import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/media_edit.model.dart';
import 'package:immich_mobile/presentation/pages/editor/draw_canvas.widget.dart';

final _pixel = MemoryImage(
  base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=='),
);

void main() {
  late List<EditStroke> strokes;

  setUp(() => strokes = const []);

  Future<void> pump(
    WidgetTester tester, {
    Rect crop = MediaEditSpec.fullFrame,
    int turns = 0,
    bool flip = false,
    DrawTool tool = DrawTool.pen,
  }) => tester.pumpWidget(
    MaterialApp(
      home: Center(
        child: SizedBox(
          width: 400,
          height: 400,
          child: DrawCanvas(
            image: _pixel,
            aspectRatio: 2,
            crop: crop,
            quarterTurns: turns,
            flipHorizontal: flip,
            flipVertical: false,
            strokes: strokes,
            tool: tool,
            color: Colors.red,
            thickness: 8,
            onChanged: (value) => strokes = value,
          ),
        ),
      ),
    ),
  );

  Future<void> tapAt(WidgetTester tester, Offset fromCenter) async {
    await tester.tapAt(tester.getCenter(find.byType(DrawCanvas)) + fromCenter);
    await tester.pump();
  }

  void expectPoint(Offset expected) {
    final point = strokes.single.points.first;
    expect(point.dx, closeTo(expected.dx, 0.01));
    expect(point.dy, closeTo(expected.dy, 0.01));
  }

  testWidgets('a touch lands at the same place in the picture', (tester) async {
    await pump(tester);
    await tapAt(tester, const Offset(-100, -50));
    expectPoint(const Offset(0.25, 0.25));
    expect(strokes.single.width, closeTo(8 / 400, 0.0001));
  });

  testWidgets('with a crop', (tester) async {
    await pump(tester, crop: const Rect.fromLTRB(0.5, 0, 1, 1));
    await tapAt(tester, const Offset(-100, 100));
    expectPoint(const Offset(0.625, 0.75));
  });

  testWidgets('with a quarter turn clockwise', (tester) async {
    await pump(tester, turns: 1);
    await tapAt(tester, const Offset(50, -100));
    expectPoint(const Offset(0.25, 0.25));
  });

  testWidgets('mirrored', (tester) async {
    await pump(tester, flip: true);
    await tapAt(tester, const Offset(-100, -50));
    expectPoint(const Offset(0.75, 0.25));
  });

  testWidgets('two fingers zoom instead of drawing', (tester) async {
    await pump(tester);
    final center = tester.getCenter(find.byType(DrawCanvas));
    final one = await tester.startGesture(center - const Offset(20, 0), pointer: 1);
    final two = await tester.startGesture(center + const Offset(20, 0), pointer: 2);
    await one.moveBy(const Offset(-60, 0));
    await two.moveBy(const Offset(60, 0));
    await one.up();
    await two.up();
    await tester.pump();
    expect(strokes, isEmpty);
    final viewer = tester.widget<InteractiveViewer>(find.byType(InteractiveViewer));
    expect(viewer.transformationController!.value.getMaxScaleOnAxis(), greaterThan(1.5));

    await tapAt(tester, Offset.zero);
    expect(strokes, hasLength(1));
    expect(strokes.single.width, lessThan(8 / 400));
  });

  testWidgets('the eraser takes away only the line it touches', (tester) async {
    strokes = const [
      EditStroke(points: [Offset(0.1, 0.2), Offset(0.9, 0.2)], width: 0.02, color: Colors.red),
      EditStroke(points: [Offset(0.1, 0.8), Offset(0.9, 0.8)], width: 0.02, color: Colors.blue),
    ];
    await pump(tester, tool: DrawTool.eraser);
    await tapAt(tester, const Offset(0, -60));
    expect(strokes.single.color, Colors.blue);
  });
}
