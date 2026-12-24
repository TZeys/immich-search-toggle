import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/media_edit.model.dart';
import 'package:immich_mobile/extensions/translate_extensions.dart';
import 'package:immich_mobile/repositories/media_editor.repository.dart';
import 'package:native_video_player/native_video_player.dart';
import 'package:path/path.dart' as p;

const kMinTrimMs = 300;

String formatTrimTime(int ms) {
  final tenths = (ms / 100).round();
  final minutes = tenths ~/ 600;
  final seconds = (tenths % 600) / 10;
  return '$minutes:${seconds.toStringAsFixed(1).padLeft(4, '0')}';
}

class VideoTrimmer extends ConsumerStatefulWidget {
  final MediaEditSource source;
  final int startMs;
  final int endMs;
  final void Function(int startMs, int endMs) onChanged;
  final ValueChanged<int> onPosition;

  const VideoTrimmer({
    super.key,
    required this.source,
    required this.startMs,
    required this.endMs,
    required this.onChanged,
    required this.onPosition,
  });

  @override
  ConsumerState<VideoTrimmer> createState() => _VideoTrimmerState();
}

class _VideoTrimmerState extends ConsumerState<VideoTrimmer> {
  static const _frameCount = 10;

  final _frames = List<String?>.filled(_frameCount, null);
  NativeVideoPlayerController? _player;
  late int _position = widget.startMs;
  bool _isPlaying = false;
  bool _endSelected = false;
  bool _isSeeking = false;
  int? _nextSeek;

  int get _duration => widget.source.durationMs;

  @override
  void initState() {
    super.initState();
    unawaited(_loadFrames());
  }

  @override
  void dispose() {
    _player?.onPlaybackPositionChanged.removeListener(_onPosition);
    _player?.onPlaybackEnded.removeListener(_onEnded);
    super.dispose();
  }

  Future<void> _loadFrames() async {
    final editor = ref.read(mediaEditorRepositoryProvider);
    for (var i = 0; i < _frameCount; i++) {
      try {
        final path = await editor.videoFrame(
          input: widget.source.path,
          output: p.join(widget.source.directory, 'strip$i.jpg'),
          atMs: _duration * i ~/ _frameCount,
          maxPixels: 200,
          exact: false,
        );
        if (!mounted) {
          return;
        }
        setState(() => _frames[i] = path);
      } catch (_) {}
    }
  }

  Future<void> _onViewReady(NativeVideoPlayerController player) async {
    _player = player;
    player.onPlaybackPositionChanged.addListener(_onPosition);
    player.onPlaybackEnded.addListener(_onEnded);
    final source = await VideoSource.init(path: widget.source.path, type: VideoSourceType.file);
    await player.loadVideoSource(source);
    await player.setVolume(1);
    if (mounted) {
      _seek(widget.startMs);
    }
  }

  void _onPosition() {
    final position = _player?.onPlaybackPositionChanged.value;
    if (!mounted || position == null || !_isPlaying) {
      return;
    }
    if (position >= widget.endMs) {
      _onEnded();
      return;
    }
    setState(() => _position = position);
    widget.onPosition(position);
  }

  void _onEnded() {
    if (!mounted) {
      return;
    }
    unawaited(_player?.pause());
    setState(() => _isPlaying = false);
    _seek(widget.startMs);
  }

  Future<void> _togglePlay() async {
    if (_isPlaying) {
      setState(() => _isPlaying = false);
      await _player?.pause();
      return;
    }
    if (_position < widget.startMs || _position >= widget.endMs - 50) {
      await _player?.seekTo(widget.startMs);
    }
    if (!mounted) {
      return;
    }
    setState(() => _isPlaying = true);
    await _player?.play();
  }

  void _seek(int ms) {
    setState(() => _position = ms);
    widget.onPosition(ms);
    _nextSeek = ms;
    if (!_isSeeking) {
      unawaited(_runSeeks());
    }
  }

  Future<void> _runSeeks() async {
    _isSeeking = true;
    try {
      while (_nextSeek != null) {
        final target = _nextSeek!;
        _nextSeek = null;
        await _player?.seekTo(target);
      }
    } finally {
      _isSeeking = false;
    }
  }

  void _pause() {
    if (_isPlaying) {
      setState(() => _isPlaying = false);
      unawaited(_player?.pause());
    }
  }

  void _setHandle(int ms) {
    _pause();
    final int gap = math.min(kMinTrimMs, _duration);
    if (_endSelected) {
      final end = ms.clamp(math.min<int>(widget.startMs + gap, _duration), _duration);
      widget.onChanged(widget.startMs, end);
      _seek(end);
    } else {
      final start = ms.clamp(0, math.max<int>(0, widget.endMs - gap));
      widget.onChanged(start, widget.endMs);
      _seek(start);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Expanded(
          child: Center(
            child: AspectRatio(
              aspectRatio: widget.source.aspectRatio,
              child: NativeVideoPlayerView(onViewReady: _onViewReady),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(
              key: const Key('trim_back'),
              tooltip: '-0.1 s',
              icon: const Icon(Icons.chevron_left_rounded),
              onPressed: () => _setHandle((_endSelected ? widget.endMs : widget.startMs) - 100),
            ),
            IconButton(
              key: const Key('trim_play'),
              iconSize: 40,
              icon: Icon(_isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded),
              onPressed: _togglePlay,
            ),
            IconButton(
              key: const Key('trim_forward'),
              tooltip: '+0.1 s',
              icon: const Icon(Icons.chevron_right_rounded),
              onPressed: () => _setHandle((_endSelected ? widget.endMs : widget.startMs) + 100),
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: SizedBox(height: 56, child: _buildStrip(context)),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(formatTrimTime(widget.startMs)),
              Text(
                'editor_trim_length'.t(
                  context: context,
                  args: {'length': formatTrimTime(widget.endMs - widget.startMs)},
                ),
              ),
              Text(formatTrimTime(widget.endMs)),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildStrip(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return LayoutBuilder(
      builder: (context, constraints) {
        const handle = 16.0;
        final track = constraints.maxWidth - 2 * handle;
        double x(int ms) => _duration == 0 ? 0 : track * ms / _duration;
        int ms(double dx) => (((dx - handle) / track).clamp(0.0, 1.0) * _duration).round();
        final left = x(widget.startMs);
        final right = handle + x(widget.endMs);

        Widget grip(bool isEnd) => Container(
          width: handle,
          decoration: BoxDecoration(
            color: accent,
            borderRadius: isEnd
                ? const BorderRadius.horizontal(right: Radius.circular(8))
                : const BorderRadius.horizontal(left: Radius.circular(8)),
          ),
          child: Icon(
            isEnd ? Icons.chevron_right_rounded : Icons.chevron_left_rounded,
            size: handle,
            color: Theme.of(context).colorScheme.onPrimary,
          ),
        );

        return GestureDetector(
          key: const Key('trim_strip'),
          behavior: HitTestBehavior.opaque,
          onHorizontalDragDown: (details) {
            final dx = details.localPosition.dx;
            setState(() => _endSelected = (dx - right).abs() < (dx - left).abs());
          },
          onHorizontalDragUpdate: (details) => _setHandle(ms(details.localPosition.dx)),
          child: Stack(
            children: [
              Positioned.fill(
                left: handle,
                right: handle,
                child: Row(
                  children: [
                    for (final frame in _frames)
                      Expanded(
                        child: frame == null
                            ? const ColoredBox(color: Colors.white12, child: SizedBox.expand())
                            : Image.file(File(frame), fit: BoxFit.cover, height: double.infinity),
                      ),
                  ],
                ),
              ),
              Positioned(
                left: handle,
                width: left,
                top: 0,
                bottom: 0,
                child: const ColoredBox(color: Colors.black54),
              ),
              Positioned(
                left: right,
                right: handle,
                top: 0,
                bottom: 0,
                child: const ColoredBox(color: Colors.black54),
              ),
              Positioned(
                left: left + handle,
                width: math.max(0, right - left - handle),
                top: 0,
                bottom: 0,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border.symmetric(horizontal: BorderSide(color: accent, width: 3)),
                  ),
                ),
              ),
              Positioned(left: left, top: 0, bottom: 0, child: grip(false)),
              Positioned(left: right, top: 0, bottom: 0, child: grip(true)),
              Positioned(
                left: handle + x(_position.clamp(0, _duration)) - 1,
                top: 0,
                bottom: 0,
                width: 2,
                child: const ColoredBox(color: Colors.white),
              ),
            ],
          ),
        );
      },
    );
  }
}
