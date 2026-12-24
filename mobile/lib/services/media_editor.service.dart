import 'dart:async';
import 'dart:io';

import 'package:background_downloader/background_downloader.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/constants.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/media_edit.model.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/utils/background_sync.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/repositories/local_asset.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/remote_asset.repository.dart';
import 'package:immich_mobile/providers/background_sync.provider.dart';
import 'package:immich_mobile/providers/infrastructure/asset.provider.dart';
import 'package:immich_mobile/repositories/asset_api.repository.dart';
import 'package:immich_mobile/repositories/media_editor.repository.dart';
import 'package:immich_mobile/repositories/upload.repository.dart';
import 'package:immich_mobile/services/api.service.dart';
import 'package:immich_mobile/utils/image_url_builder.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

final mediaEditorServiceProvider = Provider(
  (ref) => MediaEditorService(
    ref.watch(mediaEditorRepositoryProvider),
    ref.watch(uploadRepositoryProvider),
    ref.watch(assetApiRepositoryProvider),
    ref.watch(remoteAssetRepositoryProvider),
    ref.watch(localAssetRepository),
    ref.watch(backgroundSyncProvider),
  ),
);

enum MediaSaveStage { rendering, uploading, savingToPhone, finishing }

typedef MediaSaveProgress = void Function(MediaSaveStage stage, double? progress);

class MediaEditorException implements Exception {
  final String message;
  const MediaEditorException(this.message);

  @override
  String toString() => message;
}

class MediaSaveResult {
  final String? remoteId;
  final String? localId;

  final String? replacedRemoteId;

  const MediaSaveResult({this.remoteId, this.localId, this.replacedRemoteId});
}

typedef _Upload = ({String id, bool isNew});

class MediaEditorService {
  final MediaEditorRepository _editor;
  final UploadRepository _uploads;
  final AssetApiRepository _api;
  final RemoteAssetRepository _remoteAssets;
  final DriftLocalAssetRepository _localAssets;
  final BackgroundSyncManager _sync;
  final Logger _log = Logger('MediaEditorService');

  MediaEditorService(this._editor, this._uploads, this._api, this._remoteAssets, this._localAssets, this._sync);

  Future<MediaEditSource> open(BaseAsset asset, {void Function(double progress)? onProgress}) async {
    final root = Directory(p.join((await getApplicationCacheDirectory()).path, 'media_editor'));
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
    final directory = await Directory(
      p.join(root.path, '${DateTime.now().microsecondsSinceEpoch}'),
    ).create(recursive: true);

    final localId = asset.isEdited ? null : await _localIdOf(asset);
    final input = localId != null
        ? await _editor.exportLocal(localId, directory.path)
        : await _download(asset, directory.path, onProgress);
    return _editor.prepare(input: input, directory: directory.path, isVideo: asset.isVideo);
  }

  Future<void> close(MediaEditSource source) async {
    try {
      await Directory(source.directory).delete(recursive: true);
    } catch (error) {
      _log.fine('Could not remove ${source.directory}', error);
    }
  }

  Future<MediaSaveResult> save({
    required BaseAsset asset,
    required MediaEditSource source,
    required MediaEditSpec spec,
    required MediaSaveMode mode,
    required String userId,
    MediaSaveProgress? onProgress,
  }) async {
    onProgress?.call(MediaSaveStage.rendering, null);
    final rendered = await _render(source, spec, onProgress);

    final remote = await _ownedRemoteOf(asset, userId);
    final localId = await _localIdOf(asset);
    if (remote == null && localId == null) {
      throw const MediaEditorException('Nothing to save to');
    }

    final extension = p.extension(rendered.path);
    final baseName = p.basenameWithoutExtension(asset.name);
    final name = mode == MediaSaveMode.copy ? '$baseName-edited$extension' : '$baseName$extension';
    final durationMs = source.isVideo ? (spec.endMs ?? source.durationMs) - (spec.startMs ?? 0) : 0;

    Future<_Upload> publish(String path) async {
      final upload = await _upload(File(path), name, remote!, durationMs, onProgress);
      try {
        if (upload.id != remote.id) {
          await _api.copyDetails(from: remote.id, to: upload.id, replacing: mode == MediaSaveMode.original);
        }
      } catch (_) {
        await _takeBack(upload);
        rethrow;
      }
      return upload;
    }

    _Upload? upload = remote == null ? null : await publish(rendered.path);

    StoredMedia? stored;
    if (localId != null) {
      onProgress?.call(MediaSaveStage.savingToPhone, null);
      try {
        stored = mode == MediaSaveMode.original
            ? await _editor.replaceLocal(localId, rendered.path)
            : await _editor.saveCopy(sourceId: localId, file: rendered.path, name: name, isVideo: source.isVideo);
      } catch (_) {
        if (upload != null) {
          await _takeBack(upload);
        }
        rethrow;
      }
    }

    onProgress?.call(MediaSaveStage.finishing, null);

    final storedChecksum = stored?.checksum;
    if (upload != null && stored != null && storedChecksum != null && storedChecksum != rendered.checksum) {
      _log.info('Photos rewrote the edited file, uploading its version');
      final kept = await _editor.exportLocal(stored.id, source.directory);
      final first = upload;
      upload = await publish(kept);
      await _takeBack(first);
    }

    String? replacedRemoteId;
    if (upload != null && mode == MediaSaveMode.original && upload.id != remote!.id) {
      await _api.keepStackCover(from: remote.id, to: upload.id);
      await _api.delete([remote.id], false);
      await _remoteAssets.trash([remote.id]);
      replacedRemoteId = remote.id;
    }

    try {
      if (stored != null) {
        await _sync.syncLocal();
        if (storedChecksum != null) {
          await _localAssets.updateHashes({stored.id: storedChecksum});
        }
      }
      if (upload != null) {
        await _sync.syncRemote();
      }
    } catch (error, stack) {
      _log.warning('Sync after saving an edit failed', error, stack);
    }

    return MediaSaveResult(remoteId: upload?.id, localId: stored?.id, replacedRemoteId: replacedRemoteId);
  }

  Future<RenderedMedia> _render(MediaEditSource source, MediaEditSpec spec, MediaSaveProgress? onProgress) async {
    if (!source.isVideo) {
      return _editor.render(source, spec);
    }
    final timer = Timer.periodic(const Duration(milliseconds: 250), (_) async {
      onProgress?.call(MediaSaveStage.rendering, await _editor.progress());
    });
    try {
      return await _editor.render(source, spec);
    } finally {
      timer.cancel();
    }
  }

  Future<String?> _localIdOf(BaseAsset asset) async {
    if (asset.localId != null) {
      return asset.localId;
    }
    final remoteId = asset.remoteId;
    return remoteId == null ? null : (await _localAssets.getLocalIdsForRemote([remoteId])).firstOrNull;
  }

  Future<RemoteAsset?> _ownedRemoteOf(BaseAsset asset, String userId) async {
    final remoteId = asset.remoteId;
    if (remoteId == null) {
      return null;
    }
    final remote = await _remoteAssets.get(remoteId) ?? (asset is RemoteAsset ? asset : null);
    return remote?.ownerId == userId ? remote : null;
  }

  Future<String> _download(BaseAsset asset, String directory, void Function(double progress)? onProgress) async {
    final remoteId = asset.remoteId;
    if (remoteId == null) {
      throw const MediaEditorException('No file to edit');
    }
    final task = DownloadTask(
      url: getOriginalUrlForRemoteId(remoteId, edited: asset.isEdited),
      headers: ApiService.getRequestHeaders(),
      filename: 'edit-$remoteId${p.extension(asset.name)}',
      baseDirectory: BaseDirectory.temporary,
      group: kShareDownloadGroup,
      updates: Updates.statusAndProgress,
    );
    final status = await FileDownloader().download(task, onProgress: onProgress);
    if (status.status != TaskStatus.complete) {
      throw MediaEditorException('Download failed (${status.status.name})');
    }
    final file = File(await task.filePath());
    final target = p.join(directory, 'source${p.extension(asset.name)}');
    await file.copy(target);
    await file.delete();
    return target;
  }

  Future<_Upload> _upload(
    File file,
    String name,
    RemoteAsset remote,
    int durationMs,
    MediaSaveProgress? onProgress,
  ) async {
    onProgress?.call(MediaSaveStage.uploading, 0);
    final result = await _uploads.uploadFile(
      file: file,
      originalFileName: name,
      fields: {
        'deviceAssetId': 'edit-${DateTime.now().microsecondsSinceEpoch}',
        'deviceId': Store.get(StoreKey.deviceId),
        'fileCreatedAt': remote.createdAt.toUtc().toIso8601String(),
        'fileModifiedAt': DateTime.now().toUtc().toIso8601String(),
        'isFavorite': 'false',
        'duration': '$durationMs',
        'visibility': remote.visibility.name,
      },
      cancelToken: null,
      onProgress: (bytes, total) =>
          onProgress?.call(MediaSaveStage.uploading, total > 0 ? (bytes / total).clamp(0.0, 1.0) : null),
      logContext: 'mediaEditor[${remote.id}]',
    );
    final id = result.remoteAssetId;
    if (!result.isSuccess || id == null) {
      throw MediaEditorException(result.errorMessage ?? 'Upload failed');
    }
    final isNew = result.statusCode == 201;
    if (!isNew && id != remote.id) {
      await _api.restoreTrash([id]);
    }
    return (id: id, isNew: isNew);
  }

  Future<void> _takeBack(_Upload upload) async {
    if (!upload.isNew) {
      return;
    }
    try {
      await _api.delete([upload.id], true);
    } catch (error, stack) {
      _log.severe('Could not remove the unused upload ${upload.id}', error, stack);
    }
  }
}
