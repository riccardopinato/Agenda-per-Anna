import 'dart:async';
import 'dart:typed_data';

import 'package:agenda_per_anna/main.dart';
import 'package:agenda_per_anna/local_state_store.dart';
import 'package:agenda_per_anna/media_asset_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Synthetic S11-C checks. Does not certify installed Web/PWA, media export
/// from a real phone, shared sync, actual touch accessibility or Store.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await LocalStateStore.instance.resetForTesting();
    await MediaAssetStore.instance.resetForTesting();
  });
  tearDown(() async {
    await LocalStateStore.instance.resetForTesting();
    await MediaAssetStore.instance.resetForTesting();
  });

  test('S11-B frames are actually used to arrange editable photos', () {
    final preset = visionBoardPresetsFor(const AnnaStrings('it'))
        .firstWhere((item) => item.id == 'dreams');
    final page = preset.createPage(pageId: 'original').copyWith(
      imageElements: const [
        DiarySketchImageElement(
          id: 'a', mediaAssetId: 'media-a', x: 0.01, y: 0.01,
        ),
        DiarySketchImageElement(
          id: 'b', mediaAssetId: 'media-b', x: 0.02, y: 0.02,
        ),
      ],
    );
    final result = VisionBoardCollage.arrange(
      page, VisionBoardCollageStyle.template,
    );
    expect(result.id, page.id);
    expect(result.imageElements.map((e) => e.mediaAssetId),
        ['media-a', 'media-b']);
    expect(result.imageElements.map((e) => e.id), ['a', 'b']);
    expect(result.imageElements.first.x, closeTo(0.08, 0.000001));
    expect(result.imageElements.first.width, closeTo(0.38, 0.000001));
    expect(result.imageElements[1].x, closeTo(0.54, 0.000001));
    expect(result.strokes.length, page.strokes.length);
    expect(page.imageElements.first.x, 0.01); // no mutation of original
  });

  test('grid and cascade keep every image and normalized bounds', () {
    final page = DiarySketchPage(
      id: 'collage-page',
      imageElements: [
        for (var i = 0; i < 9; i++)
          DiarySketchImageElement(
            id: 'image-$i', mediaAssetId: 'asset-$i',
            x: 0.01, y: 0.01,
          ),
      ],
    );
    for (final style in VisionBoardCollageStyle.values) {
      final arranged = VisionBoardCollage.arrange(page, style);
      expect(arranged.imageElements, hasLength(9));
      for (var i = 0; i < 9; i++) {
        final image = arranged.imageElements[i];
        expect(image.id, 'image-$i');
        expect(image.mediaAssetId, 'asset-$i');
        expect(image.x, greaterThanOrEqualTo(0));
        expect(image.y, greaterThanOrEqualTo(0));
        expect(image.x + image.width, lessThanOrEqualTo(1.000001));
        expect(image.y + image.height, lessThanOrEqualTo(1.000001));
      }
    }
    expect(VisionBoardCollage.arrange(
        const DiarySketchPage(id: 'empty'),
        VisionBoardCollageStyle.grid).imageElements, isEmpty);
    expect(page.imageElements.first.x, 0.01);
  });

  test('guarded editor update preserves identity, metadata and journal', () async {
    final store = AgendaStore();
    await store.load();
    await store.continueWithoutAccount();
    final day = DateTime(2026, 11, 9);
    final oldNote = DiaryBlock(
      id: 'existing-note', type: DiaryBlockType.note,
      createdAt: day, text: 'No data lost',
    );
    await store.saveJournal(
      day, DayJournal(beautiful: 'Original', blocks: [oldNote]),
    );
    final draft = VisionBoardFoundation.draft(
      visionBoardPresetsFor(const AnnaStrings('en'))[1],
      createdAt: day,
    );
    final guard = Cap0160TagEditGuard(store);
    expect(await VisionBoardFoundation.saveDraft(
      store, day, draft, scopeGuard: guard,
    ), isTrue);
    final source = store.journal(day).blocks.last;
    final editedPages = [
      source.pages.first.copyWith(textElements: const [
        DiarySketchTextElement(
          id: 'new-text', text: 'My goals', x: 0.1, y: 0.1,
        ),
      ]),
    ];
    expect(await saveExistingPrivateVisionBoard(
      store, day, source, editedPages, scopeGuard: guard,
    ), isTrue);
    final updated = store.journal(day).blocks.last;
    expect(updated.id, source.id);
    expect(updated.isPersonalVisionBoard, isTrue);
    expect(updated.pages.single.textElements.single.text, 'My goals');
    expect(store.journal(day).blocks.first.id, oldNote.id);
    expect(store.journal(day).beautiful, 'Original');
    // Stale references must not overwrite the newer version in this account.
    expect(await saveExistingPrivateVisionBoard(
      store, day, source, editedPages, scopeGuard: guard,
    ), isFalse);
    store.dispose();
  });

  test('saved vision board survives earlier stale GC when draft is released', () async {
    final stale = AgendaStore();
    final store = AgendaStore();
    final reopened = AgendaStore();
    final entered = Completer<void>();
    final releaseGc = Completer<void>();
    final day = DateTime(2026, 11, 12);
    final bytes = Uint8List.fromList(List<int>.generate(128, (i) => (i * 41 + 3) % 251));
    Future<void>? maintenance;
    Future<bool>? write;
    String? retained;
    var released = false;
    try {
      await stale.load();
      await store.load();
      await store.continueWithoutAccount();
      final assetId = await MediaAssetStore.instance.putForDraft(bytes);
      retained = assetId;
      expect(MediaAssetStore.instance.isDraftMediaRetained(assetId), isTrue);
      expect(await MediaAssetStore.instance.listStoredAssetIds(), contains(assetId));
      final draft = VisionBoardFoundation.draft(
        visionBoardPresetsFor(const AnnaStrings('en'))[0], createdAt: day,
      );
      final page = draft.pages.single.copyWith(imageElements: [
        DiarySketchImageElement(id: 'stale-gc-board-photo', mediaAssetId: assetId,
          x: .1, y: .1),
      ]);
      final guard = Cap0160TagEditGuard(store);
      AgendaStore.beforeMediaPruneForTesting = () {
        if (!entered.isCompleted) entered.complete();
        return releaseGc.future;
      };
      maintenance = stale.runMediaMaintenanceForTesting();
      await entered.future.timeout(const Duration(seconds: 10));
      var saveEntered = false;
      write = AgendaStore.commitDiaryDraft(() async {
        saveEntered = true;
        return VisionBoardFoundation.saveDraft(store, day,
          draft.copyWith(pages: [page]), scopeGuard: guard);
      }).then((ok) {
        if (ok) {
          // Same ordering as editor: durable save succeeded, then route disposes.
          MediaAssetStore.instance.releaseDraftMedia(assetId);
          released = true;
        }
        return ok;
      });
      final enteredBeforeGcRelease = saveEntered;
      if (enteredBeforeGcRelease) {
        expect(await write, isTrue);
        expect(store.journal(day).blocks.single.pages.single.imageElements.single.mediaAssetId, assetId);
        expect(await MediaAssetStore.instance.listStoredAssetIds(), contains(assetId));
      }
      releaseGc.complete();
      await maintenance;
      expect(await write, isTrue);
      // Physical simulated backend list, not cached read alone.
      expect(await MediaAssetStore.instance.listStoredAssetIds(), contains(assetId));
      expect(await MediaAssetStore.instance.read(assetId), orderedEquals(bytes));
      expect(enteredBeforeGcRelease, isFalse);
      expect(MediaAssetStore.instance.isDraftMediaRetained(assetId), isFalse);
      await reopened.load();
      expect(reopened.journal(day).blocks.single.pages.single.imageElements.single.mediaAssetId, assetId);
      expect(await MediaAssetStore.instance.listStoredAssetIds(), contains(assetId));
    } finally {
      if (!releaseGc.isCompleted) releaseGc.complete();
      try {
        if (maintenance != null) await maintenance;
        if (write != null) await write;
      } finally {
        if (!released && retained != null) MediaAssetStore.instance.releaseDraftMedia(retained);
        AgendaStore.beforeMediaPruneForTesting = null;
        stale.dispose(); store.dispose(); reopened.dispose();
      }
    }
  });

  test('editor write rejects A→B→A and shared-only transitions', () async {
    final store = AgendaStore();
    await store.load();
    await store.continueWithoutAccount();
    final day = DateTime(2026, 11, 9);
    final draft = VisionBoardFoundation.draft(
      visionBoardPresetsFor(const AnnaStrings('it'))[0],
      createdAt: day,
    );
    expect(await VisionBoardFoundation.saveDraft(
      store, day, draft, scopeGuard: Cap0160TagEditGuard(store),
    ), isTrue);
    final source = store.journal(day).blocks.single;
    final originalGuard = Cap0160TagEditGuard(store);
    await store.activateCloudAccount('test-board-account-B');
    await store.activateCloudAccount(null);
    expect(await saveExistingPrivateVisionBoard(
      store, day, source, source.pages, scopeGuard: originalGuard,
    ), isFalse);
    final fresh = store.journal(day).blocks.single;
    store.agendaContentFilter = AgendaContentFilter.sharedOnly;
    expect(await saveExistingPrivateVisionBoard(
      store, day, fresh, fresh.pages,
      scopeGuard: Cap0160TagEditGuard(store),
    ), isFalse);
    store.agendaContentFilter = AgendaContentFilter.all;
    expect(store.journal(day).blocks.single.pages, hasLength(1));
    store.dispose();
  });

  test('board edit rejects missing media and an archived board', () async {
    final store = AgendaStore();
    await store.load();
    await store.continueWithoutAccount();
    final day = DateTime(2026, 11, 9);
    final draft = VisionBoardFoundation.draft(
      visionBoardPresetsFor(const AnnaStrings('en'))[0],
      createdAt: day,
    );
    expect(await VisionBoardFoundation.saveDraft(
      store, day, draft, scopeGuard: Cap0160TagEditGuard(store),
    ), isTrue);
    final source = store.journal(day).blocks.single;
    final missingPage = source.pages.single.copyWith(imageElements: const [
      DiarySketchImageElement(
        id: 'lost', mediaAssetId: 'nonexistent', x: 0.1, y: 0.1,
      ),
    ]);
    expect(await saveExistingPrivateVisionBoard(
      store, day, source, [missingPage],
      scopeGuard: Cap0160TagEditGuard(store),
    ), isFalse);
    expect(store.journal(day).blocks.single.pages.single.imageElements, isEmpty);
    await store.saveJournal(
      day, DayJournal(blocks: [source.copyWith(archived: true)]),
    );
    expect(await saveExistingPrivateVisionBoard(
      store, day, source, source.pages,
      scopeGuard: Cap0160TagEditGuard(store),
    ), isFalse);
    store.dispose();
  });

  test('large photo collages use valid positive sizes', () {
    for (final count in [51, 128, 512]) {
      final page = DiarySketchPage(
        id: 'stress-$count',
        imageElements: [
          for (var i = 0; i < count; i++)
            DiarySketchImageElement(
              id: 'i-$i', mediaAssetId: 'asset-$i',
              x: 0.1, y: 0.1,
            ),
        ],
      );
      for (final style in VisionBoardCollageStyle.values) {
        final arranged = VisionBoardCollage.arrange(page, style);
        expect(arranged.imageElements, hasLength(count));
        for (final image in arranged.imageElements) {
          expect(image.width, greaterThan(0));
          expect(image.height, greaterThan(0));
          expect(image.x + image.width, lessThanOrEqualTo(1.000001));
          expect(image.y + image.height, lessThanOrEqualTo(1.000001));
        }
      }
    }
  });

  testWidgets('legacy Sketchbook still adds independent pages',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(900, 900);
    addTearDown(() {
      tester.view.resetDevicePixelRatio();
      tester.view.resetPhysicalSize();
    });
    await tester.pumpWidget(const MaterialApp(
      locale: Locale('it'),
      home: DiarySketchbookScreen(
        initialPages: [DiarySketchPage(id: 'base')],
      ),
    ));
    expect(find.text('1/1'), findsOneWidget);
    expect(find.byKey(const ValueKey('vision-board-add-content')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('sketchbook-add-page')));
    await tester.pumpAndSettle();
    expect(find.text('2/2'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Vision Board edits use whole-board undo and redo',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(900, 900);
    addTearDown(() {
      tester.view.resetDevicePixelRatio();
      tester.view.resetPhysicalSize();
    });
    await tester.pumpWidget(const MaterialApp(
      locale: Locale('it'),
      home: DiarySketchbookScreen(
        initialPages: [DiarySketchPage(id: 'base')],
        visionBoardMode: true,
      ),
    ));
    await tester.pump();
    expect(find.text('1/1'), findsNothing);
    expect(find.byIcon(Icons.add_box_outlined), findsNothing);
    await tester.tap(find.byIcon(Icons.text_fields_outlined).first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'S12 goal');
    await tester.tap(find.byType(FilledButton).last);
    await tester.pumpAndSettle();
    expect(find.text('S12 goal'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.undo));
    await tester.pumpAndSettle();
    expect(find.text('S12 goal'), findsNothing);
    await tester.tap(find.byIcon(Icons.redo));
    await tester.pumpAndSettle();
    expect(find.text('S12 goal'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('save freezes editor interaction until the async commit resolves',
      (tester) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(640, 1280);
    addTearDown(() {
      tester.view.resetDevicePixelRatio();
      tester.view.resetPhysicalSize();
    });
    final pending = Completer<bool>();
    var attempts = 0;
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('it'),
      supportedLocales: AnnaStrings.supportedLocales,
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: Scaffold(body: Builder(
        builder: (context) => Center(child: ElevatedButton(
          onPressed: () => Navigator.push<List<DiarySketchPage>>(
            context,
            MaterialPageRoute(builder: (_) => DiarySketchbookScreen(
              initialPages: const [DiarySketchPage(id: 'async-board')],
              visionBoardMode: true,
              onSavePages: (_) {
                attempts++;
                return pending.future;
              },
            )),
          ),
          child: const Text('Open async board'),
        )),
      )),
    ));
    await tester.tap(find.text('Open async board'));
    await tester.pumpAndSettle();
    const freezeKey = ValueKey('vision-board-save-freeze');
    expect(tester.widget<AbsorbPointer>(find.byKey(freezeKey)).absorbing,
        isFalse);
    await tester.tap(find.byIcon(Icons.check));
    await tester.pump();
    expect(attempts, 1);
    expect(tester.widget<AbsorbPointer>(find.byKey(freezeKey)).absorbing,
        isTrue);
    // A pending write must not close or mutate the document from a stray tap.
    await tester.tap(find.byIcon(Icons.text_fields_outlined).first,
        warnIfMissed: false);
    await tester.pump();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('La mia Vision Board'), findsOneWidget);

    pending.complete(true);
    await tester.pumpAndSettle();
    expect(find.text('Open async board'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Vision Board editor confirms discard and retains draft on failed Save',
      (tester) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(640, 1280);
    addTearDown(() {
      tester.view.resetDevicePixelRatio();
      tester.view.resetPhysicalSize();
    });
    var canSave = false;
    var attempts = 0;
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('it'),
      supportedLocales: AnnaStrings.supportedLocales,
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(child: ElevatedButton(
            onPressed: () => Navigator.push<List<DiarySketchPage>>(
              context, MaterialPageRoute(
                builder: (_) => DiarySketchbookScreen(
                  initialPages: const [DiarySketchPage(id: 'test-blank')],
                  visionBoardMode: true,
                  onSavePages: (pages) async {
                    attempts++;
                    expect(pages, isNotEmpty);
                    return canSave;
                  },
                ),
              ),
            ),
            child: const Text('Open board editor'),
          )),
        ),
      ),
    ));
    await tester.tap(find.text('Open board editor'));
    await tester.pumpAndSettle();
    expect(find.text('La mia Vision Board'), findsOneWidget);
    expect(find.byKey(const ValueKey('vision-board-collage-menu')),
        findsOneWidget);

    // Make a real edit using the standard Sketchbook text tool.
    await tester.tap(find.byIcon(Icons.text_fields_outlined).first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Testo personale');
    await tester.tap(find.byType(FilledButton).last);
    await tester.pumpAndSettle();

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Scartare le modifiche?'), findsOneWidget);
    await tester.tap(find.text('Continua a modificare'));
    await tester.pumpAndSettle();
    expect(find.text('La mia Vision Board'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.check));
    await tester.pumpAndSettle();
    expect(attempts, 1);
    expect(find.text('La mia Vision Board'), findsOneWidget);
    expect(find.textContaining('bozza è ancora aperta'), findsWidgets);

    canSave = true;
    await tester.tap(find.byIcon(Icons.check));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(find.text('Open board editor'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
