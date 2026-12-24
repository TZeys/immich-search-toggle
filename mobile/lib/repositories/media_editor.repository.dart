import 'package:flutter/services.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/domain/models/media_edit.model.dart';

final mediaEditorRepositoryProvider = Provider((ref) => const MediaEditorRepository());

typedef RenderedMedia = ({String path, String checksum});
typedef StoredMedia = ({String id, String? checksum});

class PhotoLibraryDeclined implements Exception {
  const PhotoLibraryDeclined();
}

class MediaEditorRepository {
  static const channel = MethodChannel('immich/media_editor');

  const MediaEditorRepository();

  Future<T> _call<T>(String method, Map<String, Object?> arguments) async {
    try {
      return (await channel.invokeMethod<T>(method, arguments)) as T;
    } on PlatformException catch (error) {
      if (error.code == 'cancelled') {
        throw const PhotoLibraryDeclined();
      }
      rethrow;
    }
  }

  Future<String> exportLocal(String id, String directory) => _call('exportLocal', {'id': id, 'directory': directory});

  Future<MediaEditSource> prepare({required String input, required String directory, required bool isVideo}) async {
    final info = await _call<Map>('prepare', {'input': input, 'directory': directory, 'isVideo': isVideo});
    return MediaEditSource(
      directory: directory,
      path: input,
      previewPath: info['preview'] as String,
      width: info['width'] as int,
      height: info['height'] as int,
      durationMs: info['durationMs'] as int,
      isVideo: isVideo,
    );
  }

  Future<String> videoFrame({
    required String input,
    required String output,
    required int atMs,
    required int maxPixels,
    bool exact = true,
  }) => _call('videoFrame', {'input': input, 'output': output, 'atMs': atMs, 'maxPixels': maxPixels, 'exact': exact});

  Future<RenderedMedia> render(MediaEditSource source, MediaEditSpec spec) async {
    final result = await _call<Map>('render', {
      'input': source.path,
      'directory': source.directory,
      'isVideo': source.isVideo,
      'spec': spec.toMap(),
    });
    return (path: result['path'] as String, checksum: result['checksum'] as String);
  }

  Future<double> progress() async => await channel.invokeMethod<double>('progress') ?? 0;

  Future<void> cancel() => channel.invokeMethod<void>('cancel');

  Future<StoredMedia> replaceLocal(String id, String file) async =>
      _stored(await _call<Map>('replaceLocal', {'id': id, 'file': file}));

  Future<StoredMedia> saveCopy({
    required String sourceId,
    required String file,
    required String name,
    required bool isVideo,
  }) async => _stored(await _call<Map>('saveCopy', {'id': sourceId, 'file': file, 'name': name, 'isVideo': isVideo}));

  StoredMedia _stored(Map result) => (id: result['id'] as String, checksum: result['checksum'] as String?);

  Future<List<String>> deleteLocal(List<String> ids) async =>
      (await _call<List>('deleteLocal', {'ids': ids})).cast<String>();
}
