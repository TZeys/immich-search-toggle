import 'package:flutter/material.dart';
import 'package:immich_mobile/domain/models/media_edit.model.dart';
import 'package:immich_mobile/presentation/pages/editor/stroke_painter.dart';

enum DrawTool { pen, highlighter, eraser }

class DrawCanvas extends StatefulWidget {
  final ImageProvider image;
  final double aspectRatio;
  final Rect crop;
  final int quarterTurns;
  final bool flipHorizontal;
  final bool flipVertical;
  final List<EditStroke> strokes;
  final DrawTool tool;
  final Color color;
  final double thickness;
  final ValueChanged<List<EditStroke>> onChanged;

  const DrawCanvas({
    super.key,
    required this.image,
    required this.aspectRatio,
    required this.crop,
    required this.quarterTurns,
    required this.flipHorizontal,
    required this.flipVertical,
    required this.strokes,
    required this.tool,
    required this.color,
    required this.thickness,
    required this.onChanged,
  });

  @override
  State<DrawCanvas> createState() => _DrawCanvasState();
}

class _DrawCanvasState extends State<DrawCanvas> {
  final _zoom = TransformationController();
  final _pointers = <int>{};
  EditStroke? _current;
  List<EditStroke>? _erased;

  bool _zooming = false;

  @override
  void dispose() {
    _zoom.dispose();
    super.dispose();
  }

  void _down(PointerDownEvent event, Size size) {
    _pointers.add(event.pointer);
    if (_pointers.length > 1) {
      setState(() {
        _zooming = true;
        _current = null;
        _erased = null;
      });
      return;
    }
    if (_zooming) {
      return;
    }
    final point = _toFraction(event.localPosition, size);
    if (widget.tool == DrawTool.eraser) {
      _erased = widget.strokes;
      _erase(point, size);
      return;
    }
    final isHighlighter = widget.tool == DrawTool.highlighter;
    final width = widget.thickness * (isHighlighter ? 3 : 1) / _zoom.value.getMaxScaleOnAxis() / size.width;
    setState(() {
      _current = EditStroke(
        points: [point],
        width: width,
        color: isHighlighter ? widget.color.withValues(alpha: 0.4) : widget.color,
      );
    });
  }

  void _move(PointerMoveEvent event, Size size) {
    if (_zooming) {
      return;
    }
    final point = _toFraction(event.localPosition, size);
    if (_erased != null) {
      _erase(point, size);
      return;
    }
    final current = _current;
    if (current != null) {
      setState(() => _current = current.add(point));
    }
  }

  void _up(PointerEvent event) {
    _pointers.remove(event.pointer);
    final current = _current;
    final erased = _erased;
    if (!_zooming && event is PointerUpEvent) {
      if (current != null) {
        widget.onChanged([...widget.strokes, current]);
      } else if (erased != null && erased.length != widget.strokes.length) {
        widget.onChanged(erased);
      }
    }
    setState(() {
      _current = null;
      _erased = null;
      _zooming = _zooming && _pointers.isNotEmpty;
    });
  }

  void _erase(Offset point, Size size) {
    final radius = 12 / _zoom.value.getMaxScaleOnAxis() / size.width;
    setState(() {
      _erased = _erased!.where((s) => !s.touches(point, radius, widget.aspectRatio)).toList(growable: false);
    });
  }

  Offset _toFraction(Offset local, Size size) => Offset(local.dx / size.width, local.dy / size.height);

  @override
  Widget build(BuildContext context) {
    final crop = widget.crop;
    final current = _current;
    final strokes = [...?_erased, if (_erased == null) ...widget.strokes, ?current];

    return InteractiveViewer(
      transformationController: _zoom,
      panEnabled: false,
      maxScale: 8,
      child: Center(
        child: RotatedBox(
          quarterTurns: widget.quarterTurns % 4,
          child: Transform.flip(
            flipX: widget.flipHorizontal,
            flipY: widget.flipVertical,
            child: AspectRatio(
              aspectRatio: widget.aspectRatio * crop.width / crop.height,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final size = Size(constraints.maxWidth / crop.width, constraints.maxHeight / crop.height);
                  return Stack(
                    clipBehavior: Clip.hardEdge,
                    children: [
                      Positioned(
                        left: -crop.left * size.width,
                        top: -crop.top * size.height,
                        width: size.width,
                        height: size.height,
                        child: Listener(
                          behavior: HitTestBehavior.opaque,
                          onPointerDown: (event) => _down(event, size),
                          onPointerMove: (event) => _move(event, size),
                          onPointerUp: _up,
                          onPointerCancel: _up,
                          child: CustomPaint(
                            foregroundPainter: StrokePainter(strokes),
                            child: Image(image: widget.image, fit: BoxFit.fill, gaplessPlayback: true),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
