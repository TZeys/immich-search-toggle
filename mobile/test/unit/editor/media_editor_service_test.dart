import 'dart:io';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/asset/base_asset.model.dart';
import 'package:immich_mobile/domain/models/media_edit.model.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:immich_mobile/domain/utils/background_sync.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/store.repository.dart';
import 'package:immich_mobile/repositories/media_editor.repository.dart';
import 'package:immich_mobile/repositories/upload.repository.dart';
import 'package:immich_mobile/services/media_editor.service.dart';
import 'package:mocktail/mocktail.dart';

import '../../infrastructure/repository.mock.dart';
import '../../repository.mocks.dart';
import '../factories/local_asset_factory.dart';
import '../factories/remote_asset_factory.dart';

class _MockEditor extends Mock implements MediaEditorRepository {}

class _MockSync extends Mock implements BackgroundSyncManager {}

const _source = MediaEditSource(
  directory: 'work',
  path: 'work/source.heic',
  previewPath: 'work/preview.jpg',
  width: 100,
  height: 50,
  durationMs: 0,
  isVideo: false,
);
const _spec = MediaEditSpec(quarterTurns: 1);

void main() {
  late _MockEditor editor;
  late MockUploadRepository uploads;
  late MockAssetApiRepository api;
  late MockRemoteAssetRepository remoteAssets;
  late MockDriftLocalAssetRepository localAssets;
  late _MockSync sync;
  late MediaEditorService sut;
  late RemoteAsset asset;
  late List<String> calls;
  late List<UploadResult> uploadResults;
  late Drift db;

  setUpAll(() async {
    registerFallbackValue(_source);
    registerFallbackValue(_spec);
    registerFallbackValue(File('x'));
    db = Drift(drift.DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await StoreService.init(storeRepository: DriftStoreRepository(db), listenUpdates: false);
    await StoreService.I.put(StoreKey.deviceId, 'phone');
  });

  tearDownAll(() => db.close());

  setUp(() {
    editor = _MockEditor();
    uploads = MockUploadRepository();
    api = MockAssetApiRepository();
    remoteAssets = MockRemoteAssetRepository();
    localAssets = MockDriftLocalAssetRepository();
    sync = _MockSync();
    calls = [];
    uploadResults = [UploadResult.success(remoteAssetId: 'new', statusCode: 201)];
    asset = RemoteAssetFactory.create(name: 'IMG_1.HEIC', localId: 'phone-1');
    sut = MediaEditorService(editor, uploads, api, remoteAssets, localAssets, sync);

    when(() => editor.render(any(), any())).thenAnswer((_) async => (path: 'work/edited.heic', checksum: 'sum'));
    when(() => editor.replaceLocal(any(), any())).thenAnswer((_) async {
      calls.add('replaceLocal');
      return (id: 'phone-1', checksum: 'sum');
    });
    when(
      () => editor.saveCopy(
        sourceId: any(named: 'sourceId'),
        file: any(named: 'file'),
        name: any(named: 'name'),
        isVideo: any(named: 'isVideo'),
      ),
    ).thenAnswer((_) async {
      calls.add('saveCopy');
      return (id: 'phone-2', checksum: 'sum');
    });
    when(() => editor.exportLocal(any(), any())).thenAnswer((_) async => 'work/kept.heic');
    when(
      () => uploads.uploadFile(
        file: any(named: 'file'),
        originalFileName: any(named: 'originalFileName'),
        fields: any(named: 'fields'),
        cancelToken: any(named: 'cancelToken'),
        onProgress: any(named: 'onProgress'),
        logContext: any(named: 'logContext'),
      ),
    ).thenAnswer((call) async {
      calls.add('upload ${call.namedArguments[#originalFileName]}');
      return uploadResults.removeAt(0);
    });
    when(
      () => api.copyDetails(
        from: any(named: 'from'),
        to: any(named: 'to'),
        replacing: any(named: 'replacing'),
      ),
    ).thenAnswer((call) async => calls.add('details ${call.namedArguments[#to]} ${call.namedArguments[#replacing]}'));
    when(
      () => api.keepStackCover(
        from: any(named: 'from'),
        to: any(named: 'to'),
      ),
    ).thenAnswer((_) async => calls.add('cover'));
    when(() => api.delete(any(), any())).thenAnswer((call) async {
      calls.add('delete ${(call.positionalArguments[0] as List).single} force=${call.positionalArguments[1]}');
    });
    when(() => api.restoreTrash(any())).thenAnswer((_) async {
      calls.add('restore');
    });
    when(() => remoteAssets.get(any())).thenAnswer((_) async => asset);
    when(() => remoteAssets.trash(any())).thenAnswer((_) async {});
    when(() => localAssets.getLocalIdsForRemote(any())).thenAnswer((_) async => {});
    when(() => localAssets.updateHashes(any())).thenAnswer((_) async {});
    when(() => sync.syncLocal()).thenAnswer((_) async {});
    when(() => sync.syncRemote()).thenAnswer((_) async => true);
  });

  Future<MediaSaveResult> save(MediaSaveMode mode, [BaseAsset? target]) =>
      sut.save(asset: target ?? asset, source: _source, spec: _spec, mode: mode, userId: asset.ownerId);

  test('original replaces phone and server, trashing the old one last', () async {
    final result = await save(MediaSaveMode.original);
    expect(calls, ['upload IMG_1.heic', 'details new true', 'replaceLocal', 'cover', 'delete ${asset.id} force=false']);
    expect(result.remoteId, 'new');
    expect(result.replacedRemoteId, asset.id);
    verify(() => localAssets.updateHashes({'phone-1': 'sum'})).called(1);
  });

  test('copy adds to phone and server and leaves the original alone', () async {
    final result = await save(MediaSaveMode.copy);
    expect(calls, ['upload IMG_1-edited.heic', 'details new false', 'saveCopy']);
    expect(result.localId, 'phone-2');
    expect(result.replacedRemoteId, isNull);
  });

  test('finds the phone copy when the asset came from search', () async {
    when(() => localAssets.getLocalIdsForRemote([asset.id])).thenAnswer((_) async => {'phone-9'});
    final fromSearch = RemoteAssetFactory.create(id: asset.id, ownerId: asset.ownerId);
    await save(MediaSaveMode.original, fromSearch);
    verify(() => editor.replaceLocal('phone-9', 'work/edited.heic')).called(1);
  });

  test('a photo only on the server never touches the phone', () async {
    asset = RemoteAssetFactory.create(name: 'a.jpg');
    await save(MediaSaveMode.original);
    expect(calls, isNot(contains('replaceLocal')));
    expect(calls.last, 'delete ${asset.id} force=false');
  });

  test('a photo only on the phone never touches the server', () async {
    final result = await save(MediaSaveMode.original, LocalAssetFactory.create(id: 'phone-3'));
    expect(calls, ['replaceLocal']);
    expect(result.remoteId, isNull);
  });

  test('declining on the phone takes the upload back and keeps the original', () async {
    when(() => editor.replaceLocal(any(), any())).thenThrow(const PhotoLibraryDeclined());
    await expectLater(save(MediaSaveMode.original), throwsA(isA<PhotoLibraryDeclined>()));
    expect(calls, ['upload IMG_1.heic', 'details new true', 'delete new force=true']);
  });

  test('declining never deletes something the server already had', () async {
    uploadResults = [UploadResult.success(remoteAssetId: 'existing', statusCode: 200)];
    when(() => editor.replaceLocal(any(), any())).thenThrow(const PhotoLibraryDeclined());
    await expectLater(save(MediaSaveMode.original), throwsA(isA<PhotoLibraryDeclined>()));
    expect(calls.where((c) => c.startsWith('delete')), isEmpty);
  });

  test('a failed upload changes nothing', () async {
    uploadResults = [UploadResult.error(statusCode: 500, errorMessage: 'full')];
    await expectLater(save(MediaSaveMode.original), throwsA(isA<MediaEditorException>()));
    expect(calls, ['upload IMG_1.heic']);
  });

  test('a result identical to the original does not trash the original', () async {
    uploadResults = [UploadResult.success(remoteAssetId: asset.id, statusCode: 200)];
    final result = await save(MediaSaveMode.original);
    expect(calls.where((c) => c.startsWith('delete')), isEmpty);
    expect(result.replacedRemoteId, isNull);
  });

  test('uploads the version Photos kept when it rewrote the file', () async {
    uploadResults.add(UploadResult.success(remoteAssetId: 'kept', statusCode: 201));
    when(() => editor.replaceLocal(any(), any())).thenAnswer((_) async => (id: 'phone-1', checksum: 'other'));
    final result = await save(MediaSaveMode.original);
    expect(calls, [
      'upload IMG_1.heic',
      'details new true',
      'upload IMG_1.heic',
      'details kept true',
      'delete new force=true',
      'cover',
      'delete ${asset.id} force=false',
    ]);
    expect(result.remoteId, 'kept');
  });

  test('a failing sync does not turn a saved edit into an error', () async {
    when(() => sync.syncRemote()).thenThrow(Exception('offline'));
    expect((await save(MediaSaveMode.original)).remoteId, 'new');
  });

  test('does not write to the server for a photo of someone else', () async {
    asset = RemoteAssetFactory.create(localId: 'phone-1');
    await sut.save(asset: asset, source: _source, spec: _spec, mode: MediaSaveMode.copy, userId: 'me');
    expect(calls, ['saveCopy']);
  });
}
