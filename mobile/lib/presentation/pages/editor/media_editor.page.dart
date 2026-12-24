import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:crop_image/crop_image.dart';
import 'package:easy_localization/easy_localization.dart' hide TextDirection;
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/aspect_ratios.dart';
import 'package:immich_mobile/constants/enums.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/events.model.dart';
import 'package:immich_mobile/domain/models/exif.model.dart';
import 'package:immich_mobile/domain/models/media_edit.model.dart';
import 'package:immich_mobile/domain/utils/event_stream.dart';
import 'package:immich_mobile/presentation/pages/edit/editor.provider.dart';
import 'package:immich_mobile/presentation/pages/editor/draw_canvas.widget.dart';
import 'package:immich_mobile/presentation/pages/editor/stroke_painter.dart';
import 'package:immich_mobile/presentation/pages/editor/video_trimmer.widget.dart';
import 'package:immich_mobile/presentation/pages/search/paginated_search.provider.dart';
import 'package:immich_mobile/providers/asset_viewer/asset_viewer.provider.dart';
import 'package:immich_mobile/providers/infrastructure/action.provider.dart';
import 'package:immich_mobile/providers/infrastructure/asset.provider.dart';
import 'package:immich_mobile/providers/theme.provider.dart';
import 'package:immich_mobile/providers/user.provider.dart';
import 'package:immich_mobile/repositories/media_editor.repository.dart';
import 'package:immich_mobile/services/media_editor.service.dart';
import 'package:immich_mobile/theme/theme_data.dart';
import 'package:immich_mobile/widgets/common/immich_toast.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

enum _EditorMode { trim, crop, draw }

const _colors = [
  Color(0xFFFF3B30),
  Color(0xFFFF9500),
  Color(0xFFFFCC00),
  Color(0xFF34C759),
  Color(0xFF0A84FF),
  Color(0xFFAF52DE),
  Color(0xFFFFFFFF),
  Color(0xFF000000),
];

class MediaEditorPage extends ConsumerStatefulWidget {
  final BaseAsset asset;

  const MediaEditorPage({super.key, required this.asset});

  @override
  ConsumerState<MediaEditorPage> createState() => _MediaEditorPageState();
}

class _MediaEditorPageState extends ConsumerState<MediaEditorPage> {
  static final _log = Logger('MediaEditorPage');

  late final MediaEditorService _service = ref.read(mediaEditorServiceProvider);
  late _EditorMode _mode = widget.asset.isVideo ? _EditorMode.trim : _EditorMode.crop;

  MediaEditSource? _source;
  Object? _error;
  double? _openProgress;
  bool _disposed = false;

  String? _framePath;
  int _positionMs = 0;
  int _startMs = 0;
  int _endMs = 0;

  final List<List<EditStroke>> _undo = [];
  final List<List<EditStroke>> _redo = [];
  List<EditStroke> _strokes = const [];
  DrawTool _tool = DrawTool.pen;
  Color _color = _colors.first;
  double _thickness = 6;

  (MediaSaveStage, double?)? _saving;

  @override
  void initState() {
    super.initState();
    unawaited(_open());
  }

  @override
  void dispose() {
    _disposed = true;
    final source = _source;
    if (source != null) {
      unawaited(_service.close(source));
    }
    super.dispose();
  }

  Future<void> _open() async {
    try {
      final source = await _service.open(
        widget.asset,
        onProgress: (value) {
          if (mounted) {
            setState(() => _openProgress = value.clamp(0.0, 1.0));
          }
        },
      );
      if (_disposed) {
        await _service.close(source);
        return;
      }
      ref.read(editorStateProvider.notifier).init(const [], ExifInfo(width: source.width, height: source.height));
      setState(() {
        _source = source;
        _framePath = source.previewPath;
        _endMs = source.durationMs;
      });
    } catch (error, stack) {
      _log.severe('Could not open ${widget.asset.name} for editing', error, stack);
      if (mounted) {
        setState(() => _error = error);
      }
    }
  }

  MediaEditSpec _spec(EditorState state) {
    final source = _source!;
    final isTrimmed = source.isVideo && (_startMs > 0 || _endMs < source.durationMs);
    return MediaEditSpec(
      crop: state.crop,
      quarterTurns: (state.rotationAngle ~/ 90) % 4,
      flipHorizontal: state.flipHorizontal,
      flipVertical: state.flipVertical,
      strokes: _strokes,
      startMs: isTrimmed ? _startMs : null,
      endMs: isTrimmed ? _endMs : null,
    );
  }

  void _setStrokes(List<EditStroke> strokes) => setState(() {
    _undo.add(_strokes);
    _redo.clear();
    _strokes = strokes;
  });

  void _step(List<List<EditStroke>> from, List<List<EditStroke>> to) => setState(() {
    to.add(_strokes);
    _strokes = from.removeLast();
  });

  Future<void> _setMode(_EditorMode mode) async {
    setState(() => _mode = mode);
    final source = _source;
    if (mode != _EditorMode.crop || source == null || !source.isVideo) {
      return;
    }
    try {
      final path = await ref
          .read(mediaEditorRepositoryProvider)
          .videoFrame(
            input: source.path,
            output: p.join(source.directory, 'frame$_positionMs.jpg'),
            atMs: math.max(0, math.min(_positionMs, source.durationMs - 100)),
            maxPixels: 1600,
          );
      if (mounted) {
        setState(() => _framePath = path);
      }
    } catch (error) {
      _log.fine('No frame at $_positionMs ms', error);
    }
  }

  Future<void> _chooseSave() async {
    final asset = widget.asset;
    final isMotion = asset.isMotionPhoto;
    final mode = await showModalBottomSheet<MediaSaveMode>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              key: const Key('save_copy'),
              leading: const Icon(Icons.copy_rounded),
              title: Text('editor_save_copy'.tr()),
              subtitle: Text('editor_save_copy_subtitle'.tr()),
              onTap: () => Navigator.of(context).pop(MediaSaveMode.copy),
            ),
            ListTile(
              key: const Key('save_original'),
              leading: const Icon(Icons.save_rounded),
              title: Text('editor_save_original'.tr()),
              subtitle: Text('editor_save_original_subtitle'.tr()),
              onTap: () => Navigator.of(context).pop(MediaSaveMode.original),
            ),
            if (isMotion)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                child: Text('editor_live_photo_note'.tr(), style: Theme.of(context).textTheme.bodySmall),
              ),
          ],
        ),
      ),
    );
    if (mode != null && mounted) {
      await _save(mode);
    }
  }

  Future<void> _save(MediaSaveMode mode) async {
    final userId = ref.read(currentUserProvider)?.id;
    if (userId == null) {
      return;
    }
    setState(() => _saving = (MediaSaveStage.rendering, null));
    try {
      final result = await _service.save(
        asset: widget.asset,
        source: _source!,
        spec: _spec(ref.read(editorStateProvider)),
        mode: mode,
        userId: userId,
        onProgress: (stage, progress) {
          if (mounted) {
            setState(() => _saving = (stage, progress));
          }
        },
      );
      PaintingBinding.instance.imageCache
        ..clear()
        ..clearLiveImages();
      await _showReplacement(result);
      if (!mounted) {
        return;
      }
      ImmichToast.show(context: context, msg: 'editor_saved'.tr(), toastType: ToastType.success);
      Navigator.of(context).pop();
    } on PhotoLibraryDeclined {
      if (mounted) {
        setState(() => _saving = null);
        ImmichToast.show(context: context, msg: 'editor_declined'.tr());
      }
    } catch (error, stack) {
      _log.severe('Could not save the edit of ${widget.asset.name}', error, stack);
      if (mounted) {
        setState(() => _saving = null);
        ImmichToast.show(
          context: context,
          msg: 'editor_save_failed'.tr(namedArgs: {'error': _describe(error)}),
          toastType: ToastType.error,
          durationInSecond: 6,
        );
      }
    }
  }

  Future<void> _showReplacement(MediaSaveResult result) async {
    final oldId = result.replacedRemoteId;
    final newId = result.remoteId;
    if (oldId != null && newId != null) {
      final replacement = await ref.read(assetServiceProvider).getRemoteAsset(newId);
      if (replacement == null || !mounted) {
        return;
      }
      ref.read(paginatedSearchProvider.notifier).replaceAsset(oldId, replacement);
      ref.read(assetViewerProvider.notifier).setAsset(replacement);
    }
    EventStream.shared.emit(const TimelineReloadEvent());
  }

  String _describe(Object error) => switch (error) {
    MediaEditorException(:final message) => message,
    _ => error.toString(),
  };

  Future<void> _revertServerEdits() async {
    setState(() => _saving = (MediaSaveStage.finishing, null));
    final result = await ref.read(actionProvider.notifier).applyEdits(ActionSource.viewer, const []);
    if (!mounted) {
      return;
    }
    setState(() => _saving = null);
    ImmichToast.show(
      context: context,
      msg: result.success ? 'editor_saved'.tr() : 'editor_edits_applied_error'.tr(),
      toastType: result.success ? ToastType.success : ToastType.error,
    );
    if (result.success) {
      Navigator.of(context).pop();
    }
  }

  Future<bool> _confirmDiscard() async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('editor_discard_edits_title'.tr()),
          content: Text('editor_discard_edits_prompt'.tr()),
          actions: [
            TextButton(onPressed: () => Navigator.of(context).pop(false), child: Text('cancel'.tr())),
            TextButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: Text('editor_discard_edits_confirm'.tr()),
            ),
          ],
        ),
      ) ??
      false;

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(editorStateProvider);
    final source = _source;
    final hasEdits = source != null && !_spec(state).isEmpty;
    final saving = _saving;

    return PopScope(
      canPop: !hasEdits && saving == null,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || _saving != null) {
          return;
        }
        if (await _confirmDiscard() && context.mounted) {
          Navigator.of(context).pop();
        }
      },
      child: Theme(
        data: getThemeData(colorScheme: ref.watch(immichThemeProvider).dark, locale: context.locale),
        child: Scaffold(
          backgroundColor: Colors.black,
          appBar: AppBar(
            backgroundColor: Colors.black,
            leading: IconButton(
              icon: const Icon(Icons.close_rounded),
              onPressed: saving == null ? () => Navigator.of(context).maybePop() : null,
            ),
            title: Text('edit'.tr()),
            actions: [
              if (widget.asset.isEdited && source != null)
                IconButton(
                  tooltip: 'editor_revert'.tr(),
                  icon: const Icon(Icons.settings_backup_restore_rounded),
                  onPressed: saving == null ? _revertServerEdits : null,
                ),
              TextButton(
                key: const Key('editor_save'),
                onPressed: hasEdits && saving == null ? _chooseSave : null,
                child: Text('save'.tr()),
              ),
            ],
          ),
          body: SafeArea(
            child: Stack(
              children: [
                if (source != null)
                  _buildEditor(source, state)
                else if (_error != null)
                  Center(
                    child: Padding(
                      padding: const EdgeInsets.all(32),
                      child: Text(
                        'editor_open_failed'.tr(namedArgs: {'error': _describe(_error!)}),
                        textAlign: TextAlign.center,
                      ),
                    ),
                  )
                else
                  Center(child: CircularProgressIndicator(value: _openProgress)),
                if (saving != null)
                  Positioned.fill(
                    child: _SavingOverlay(stage: saving.$1, progress: saving.$2),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildEditor(MediaEditSource source, EditorState state) {
    return Column(
      children: [
        Expanded(
          child: switch (_mode) {
            _EditorMode.trim => VideoTrimmer(
              source: source,
              startMs: _startMs,
              endMs: _endMs,
              onChanged: (start, end) => setState(() {
                _startMs = start;
                _endMs = end;
              }),
              onPosition: (ms) => _positionMs = ms,
            ),
            _EditorMode.crop => _CropView(
              key: ValueKey(_framePath),
              image: FileImage(File(_framePath!)),
              strokes: _strokes,
            ),
            _EditorMode.draw => Padding(
              padding: const EdgeInsets.all(12),
              child: DrawCanvas(
                image: FileImage(File(source.previewPath)),
                aspectRatio: source.aspectRatio,
                crop: state.crop,
                quarterTurns: state.rotationAngle ~/ 90,
                flipHorizontal: state.flipHorizontal,
                flipVertical: state.flipVertical,
                strokes: _strokes,
                tool: _tool,
                color: _color,
                thickness: _thickness,
                onChanged: _setStrokes,
              ),
            ),
          },
        ),
        if (_mode == _EditorMode.crop) const _CropControls(),
        if (_mode == _EditorMode.draw) _buildDrawControls(),
        const SizedBox(height: 8),
        SegmentedButton<_EditorMode>(
          showSelectedIcon: false,
          segments: [
            if (source.isVideo)
              ButtonSegment(
                value: _EditorMode.trim,
                icon: const Icon(Icons.content_cut_rounded),
                label: Text('editor_trim'.tr()),
              ),
            ButtonSegment(value: _EditorMode.crop, icon: const Icon(Icons.crop_rounded), label: Text('crop'.tr())),
            if (!source.isVideo)
              ButtonSegment(
                value: _EditorMode.draw,
                icon: const Icon(Icons.draw_rounded),
                label: Text('editor_draw'.tr()),
              ),
          ],
          selected: {_mode},
          onSelectionChanged: (selection) => _setMode(selection.first),
        ),
        const SizedBox(height: 12),
      ],
    );
  }

  Widget _buildDrawControls() {
    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (final (tool, icon, label) in [
              (DrawTool.pen, Icons.edit_rounded, 'editor_pen'),
              (DrawTool.highlighter, Icons.border_color_rounded, 'editor_highlighter'),
              (DrawTool.eraser, Icons.auto_fix_normal_rounded, 'editor_eraser'),
            ])
              IconButton(
                key: Key(label),
                tooltip: label.tr(),
                isSelected: _tool == tool,
                color: _tool == tool ? Theme.of(context).colorScheme.primary : Colors.white70,
                icon: Icon(icon),
                onPressed: () => setState(() => _tool = tool),
              ),
            const SizedBox(width: 16),
            IconButton(
              key: const Key('editor_undo'),
              tooltip: 'undo'.tr(),
              icon: const Icon(Icons.undo_rounded),
              onPressed: _undo.isEmpty ? null : () => _step(_undo, _redo),
            ),
            IconButton(
              key: const Key('editor_redo'),
              tooltip: 'editor_redo'.tr(),
              icon: const Icon(Icons.redo_rounded),
              onPressed: _redo.isEmpty ? null : () => _step(_redo, _undo),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              for (final color in _colors)
                GestureDetector(
                  key: ValueKey(color),
                  behavior: HitTestBehavior.opaque,
                  onTap: () => setState(() => _color = color),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: color,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: color == _color ? Theme.of(context).colorScheme.primary : Colors.white24,
                          width: color == _color ? 4 : 1,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        Slider(value: _thickness, min: 2, max: 24, onChanged: (value) => setState(() => _thickness = value)),
      ],
    );
  }
}

class _SavingOverlay extends StatelessWidget {
  final MediaSaveStage stage;
  final double? progress;

  const _SavingOverlay({required this.stage, required this.progress});

  @override
  Widget build(BuildContext context) {
    final label = switch (stage) {
      MediaSaveStage.rendering => 'editor_stage_rendering',
      MediaSaveStage.uploading => 'editor_stage_uploading',
      MediaSaveStage.savingToPhone => 'editor_stage_phone',
      MediaSaveStage.finishing => 'editor_stage_finishing',
    };
    return ColoredBox(
      color: Colors.black87,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(value: progress),
            const SizedBox(height: 16),
            Text(label.tr()),
          ],
        ),
      ),
    );
  }
}

class _CropControls extends ConsumerWidget {
  const _CropControls();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(editorStateProvider);
    final editor = ref.read(editorStateProvider.notifier);
    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            IconButton(
              key: const Key('rotate_left'),
              tooltip: 'editor_rotate_left'.tr(),
              icon: const Icon(Icons.rotate_left_rounded),
              onPressed: editor.rotateCCW,
            ),
            IconButton(
              key: const Key('rotate_right'),
              tooltip: 'editor_rotate_right'.tr(),
              icon: const Icon(Icons.rotate_right_rounded),
              onPressed: editor.rotateCW,
            ),
            IconButton(
              tooltip: 'editor_flip_horizontal'.tr(),
              icon: const Icon(Icons.flip_rounded),
              onPressed: editor.flipHorizontally,
            ),
            IconButton(
              tooltip: 'editor_flip_vertical'.tr(),
              icon: const RotatedBox(quarterTurns: 1, child: Icon(Icons.flip_rounded)),
              onPressed: editor.flipVertically,
            ),
            TextButton(onPressed: state.hasEdits ? editor.resetEdits : null, child: Text('reset'.tr())),
          ],
        ),
        SizedBox(
          height: 44,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            children: [
              for (final ratio in aspectRatioPresets)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: ChoiceChip(
                    label: Text(switch (ratio) {
                      CropAspectRatio.free => 'crop_aspect_ratio_free'.tr(),
                      CropAspectRatio.original => 'crop_aspect_ratio_original'.tr(),
                      _ => ratio.label,
                    }),
                    showCheckmark: false,
                    selected: state.aspectRatio == ratio,
                    onSelected: (_) => editor.setAspectRatio(ratio),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _CropView extends ConsumerStatefulWidget {
  final ImageProvider image;
  final List<EditStroke> strokes;

  const _CropView({super.key, required this.image, required this.strokes});

  @override
  ConsumerState<_CropView> createState() => _CropViewState();
}

class _CropViewState extends ConsumerState<_CropView> {
  late final CropController _controller = CropController(defaultCrop: ref.read(editorStateProvider).crop);

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onCrop);
  }

  @override
  void dispose() {
    _controller.removeListener(_onCrop);
    _controller.dispose();
    super.dispose();
  }

  void _onCrop() {
    if (mounted && _controller.crop != ref.read(editorStateProvider).crop) {
      ref.read(editorStateProvider.notifier).setCrop(_controller.crop);
    }
  }

  void _onState(EditorState? previous, EditorState current) {
    if (previous?.aspectRatio != current.aspectRatio) {
      final isSideways = current.rotationAngle % 180 != 0;
      _controller.aspectRatio = switch (current.aspectRatio) {
        CropAspectRatio.original => current.originalWidth / current.originalHeight,
        final ratio => ratio.ratio == null || !isSideways ? ratio.ratio : 1 / ratio.ratio!,
      };
    }
    if (_controller.crop != current.crop) {
      _controller.crop = current.crop;
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(editorStateProvider);
    ref.listen(editorStateProvider, _onState);

    return LayoutBuilder(
      builder: (context, constraints) {
        final isSideways = state.rotationAngle % 180 != 0;
        return Center(
          child: AnimatedRotation(
            turns: state.rotationAngle / 360,
            duration: state.animationDuration,
            curve: Curves.easeInOut,
            onEnd: ref.read(editorStateProvider.notifier).normalizeRotation,
            child: Transform.flip(
              flipX: state.flipHorizontal,
              flipY: state.flipVertical,
              child: OverflowBox(
                maxWidth: isSideways ? constraints.maxHeight : constraints.maxWidth,
                maxHeight: isSideways ? constraints.maxWidth : constraints.maxHeight,
                child: CropImage(
                  controller: _controller,
                  image: Image(image: widget.image),
                  paddingSize: 16,
                  gridColor: Colors.white,
                  minimumImageSize: 40,
                  overlayPainter: widget.strokes.isEmpty ? null : StrokePainter(widget.strokes),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
