import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/media_edit.model.dart';
import 'package:immich_mobile/infrastructure/repositories/db.repository.dart';
import 'package:immich_mobile/infrastructure/repositories/settings.repository.dart';
import 'package:immich_mobile/presentation/pages/editor/draw_canvas.widget.dart';
import 'package:immich_mobile/presentation/pages/editor/media_editor.page.dart';
import 'package:immich_mobile/repositories/media_editor.repository.dart';
import 'package:immich_mobile/services/media_editor.service.dart';
import 'package:mocktail/mocktail.dart';

import '../factories/remote_asset_factory.dart';
import '../presentation/presentation_context.dart';

class _MockService extends Mock implements MediaEditorService {}

void main() {
  late PresentationContext context;
  late _MockService service;
  late MediaEditSource source;
  late Directory directory;
  late Drift db;
  final asset = RemoteAssetFactory.create();

  setUpAll(() async {
    db = Drift(drift.DatabaseConnection(NativeDatabase.memory(), closeStreamsSynchronously: true));
    await SettingsRepository.ensureInitialized(db);
    registerFallbackValue(asset);
    registerFallbackValue(const MediaEditSpec());
    registerFallbackValue(MediaSaveMode.copy);
  });

  tearDownAll(() => db.close());

  setUp(() async {
    context = await PresentationContext.create();
    service = _MockService();
    directory = Directory.systemTemp.createTempSync('editor');
    final file = File('${directory.path}/preview.png')
      ..writeAsBytesSync(
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
        ),
      );
    source = MediaEditSource(
      directory: directory.path,
      path: file.path,
      previewPath: file.path,
      width: 400,
      height: 400,
      durationMs: 0,
      isVideo: false,
    );
    registerFallbackValue(source);
    when(() => service.open(any(), onProgress: any(named: 'onProgress'))).thenAnswer((_) async => source);
    when(() => service.close(any())).thenAnswer((_) async {});
  });

  tearDown(() => directory.deleteSync(recursive: true));

  void answerSave(Future<MediaSaveResult> Function() answer) {
    when(
      () => service.save(
        asset: any(named: 'asset'),
        source: any(named: 'source'),
        spec: any(named: 'spec'),
        mode: any(named: 'mode'),
        userId: any(named: 'userId'),
        onProgress: any(named: 'onProgress'),
      ),
    ).thenAnswer((_) => answer());
  }

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1206, 2622);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      final loaded = Completer<void>();
      FileImage(
        File(source.previewPath),
      ).resolve(ImageConfiguration.empty).addListener(ImageStreamListener((_, _) => loaded.complete()));
      await loaded.future;
    });
    await tester.pumpTestWidget(
      context,
      MediaEditorPage(asset: asset),
      overrides: [mediaEditorServiceProvider.overrideWithValue(service)],
    );
    await tester.pumpAndSettle();
  }

  bool canSave(WidgetTester tester) => tester.widget<TextButton>(find.byKey(const Key('editor_save'))).enabled;

  testWidgets('rotating enables saving and reaches the service', (tester) async {
    answerSave(() async => throw const PhotoLibraryDeclined());
    await open(tester);
    expect(canSave(tester), isFalse);
    await tester.tap(find.byKey(const Key('rotate_right')));
    await tester.pumpAndSettle();
    expect(canSave(tester), isTrue);

    await tester.tap(find.byKey(const Key('editor_save')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('save_original')));
    await tester.pump(const Duration(seconds: 1));
    final captured = verify(
      () => service.save(
        asset: any(named: 'asset'),
        source: any(named: 'source'),
        spec: captureAny(named: 'spec'),
        mode: captureAny(named: 'mode'),
        userId: any(named: 'userId'),
        onProgress: any(named: 'onProgress'),
      ),
    ).captured;
    expect((captured[0] as MediaEditSpec).quarterTurns, 1);
    expect((captured[0] as MediaEditSpec).crop, MediaEditSpec.fullFrame);
    expect(captured[1], MediaSaveMode.original);
    await tester.pump(const Duration(seconds: 10));
    expect(find.byType(MediaEditorPage), findsOneWidget);
    expect(canSave(tester), isTrue);
  });

  testWidgets('drawing, undo and redo', (tester) async {
    await open(tester);
    await tester.tap(find.byIcon(Icons.draw_rounded));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(DrawCanvas), const Offset(60, 40));
    await tester.pumpAndSettle();
    expect(canSave(tester), isTrue);
    await tester.tap(find.byKey(const Key('editor_undo')));
    await tester.pumpAndSettle();
    expect(canSave(tester), isFalse);
    await tester.tap(find.byKey(const Key('editor_redo')));
    await tester.pumpAndSettle();
    expect(canSave(tester), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('says so when the file cannot be opened', (tester) async {
    when(
      () => service.open(any(), onProgress: any(named: 'onProgress')),
    ).thenAnswer((_) async => throw const MediaEditorException('gone'));
    await open(tester);
    expect(find.textContaining('gone'), findsOneWidget);
    expect(canSave(tester), isFalse);
  });
}
