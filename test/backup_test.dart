import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:shared_preferences/shared_preferences.dart';

import 'package:agenda_per_anna/backup_service.dart';
import 'package:agenda_per_anna/local_state_store.dart';
import 'package:agenda_per_anna/main.dart';
import 'package:agenda_per_anna/media_asset_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    await LocalStateStore.instance.resetForTesting();
    await MediaAssetStore.instance.resetForTesting();
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() async {
    await LocalStateStore.instance.resetForTesting();
    await MediaAssetStore.instance.resetForTesting();
  });

  test('backup document contains and restores core agenda data', () async {
    final source = AgendaStore();
    source.items.add(
      AgendaItem(
        id: 'event-1',
        title: 'Cena',
        note: 'Ricordo',
        date: DateTime(2026, 9, 21),
        type: ItemType.appointment,
        category: AgendaCategory.couple,
        start: const TimeOfDay(hour: 20, minute: 0),
      ),
    );
    source.journals['2026-09-21'] = const DayJournal(
      beautiful: 'Una bella serata',
      mood: DayMood.great,
      gratitude: ['Tempo insieme'],
    );
    source.months['2026-09'] = const MonthlyData(
      intention: 'Stare bene',
      goals: ['Leggere'],
      films: ['Un film'],
    );
    source.habits.add(
      const HabitDefinition(id: 'read', name: 'Leggere'),
    );

    final raw = await source.createBackupJson();
    final summary = source.inspectBackup(raw);

    expect(summary.itemCount, 1);
    expect(summary.journalCount, 1);
    expect(summary.monthCount, 1);
    expect(summary.habitCount, 1);

    final restored = AgendaStore();
    await restored.restoreBackup(raw, merge: false);

    expect(restored.items.single.title, 'Cena');
    expect(restored.journal(DateTime(2026, 9, 21)).mood, DayMood.great);
    expect(restored.month(2026, 9).films, ['Un film']);
    expect(restored.habits.single.name, 'Leggere');
    expect(restored.localSnapshots, hasLength(1));
  });

  test('concurrent ZIP/JSON restores cannot replace an active marker',
      () async {
    final source = AgendaStore();
    source.journals['2026-09-21'] = const DayJournal(beautiful: 'First');
    final firstZip = await source.createBackupZip();
    source.journals['2026-09-21'] = const DayJournal(beautiful: 'Second');
    final secondJson = await source.createBackupJson();

    final receiver = AgendaStore();
    final first = receiver.restoreBackupZip(firstZip, merge: false);
    try {
      // Use two stores: they still write to the same durable marker.
      await expectLater(
        AgendaStore().restoreBackup(secondJson, merge: false),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            'backup_restore_in_progress',
          ),
        ),
      );
    } finally {
      await first;
    }

    expect(receiver.journal(DateTime(2026, 9, 21)).beautiful, 'First');
    final restarted = AgendaStore();
    addTearDown(restarted.dispose);
    await restarted.load();
    expect(restarted.journal(DateTime(2026, 9, 21)).beautiful, 'First');

    // The same entry point can run again after the first is complete.
    await restarted.restoreBackup(secondJson, merge: false);
    expect(restarted.journal(DateTime(2026, 9, 21)).beautiful, 'Second');
  });

  Future<({Uint8List zip, Uint8List bytes, String assetId})>
      newSyntheticPhotoArchive() async {
    final bytes = Uint8List.fromList(
      List<int>.generate(128, (index) => (index * 17 + 3) % 251),
    );
    final assetId = await MediaAssetStore.instance.put(bytes);
    final source = AgendaStore();
    try {
      source.journals['2026-09-24'] = DayJournal(
        blocks: [
          DiaryBlock(
            id: 'restore-gc-photo',
            type: DiaryBlockType.photo,
            createdAt: DateTime(2026, 9, 24),
            text: 'synthetic image',
            mediaAssetId: assetId,
            mediaThumbnailAssetId: assetId,
          ),
        ],
      );
      final zip = await source.createBackupZip();
      await MediaAssetStore.instance.resetForTesting();
      return (zip: zip, bytes: bytes, assetId: assetId);
    } finally {
      source.dispose();
    }
  }

  test('stale maintenance preserves media committed by another store',
      () async {
    final fixture = await newSyntheticPhotoArchive();
    final stale = AgendaStore();
    final receiver = AgendaStore();
    final reopened = AgendaStore();
    try {
      await stale.load();
      expect(stale.journal(DateTime(2026, 9, 24)).blocks, isEmpty);
      await receiver.restoreBackupZip(fixture.zip, merge: false);
      expect(LocalStateStore.instance.getString('journals_v1'),
          contains(fixture.assetId));
      // Remove the independent queue reference so this test isolates durable journals.
      await LocalStateStore.instance.remove('cloud_sync_queue_v1');
      expect(LocalStateStore.instance.getKeys().where((key) =>
          key != 'journals_v1' &&
          (LocalStateStore.instance.getString(key)?.contains(fixture.assetId) ?? false)),
          isEmpty);
      expect(stale.journal(DateTime(2026, 9, 24)).blocks, isEmpty);
      await stale.runMediaMaintenanceForTesting();
      expect(await MediaAssetStore.instance.read(fixture.assetId),
          orderedEquals(fixture.bytes));
      await reopened.load();
      expect(reopened.journal(DateTime(2026, 9, 24)).blocks.single.mediaAssetId,
          fixture.assetId);
      expect(await MediaAssetStore.instance.read(fixture.assetId),
          orderedEquals(fixture.bytes));
    } finally {
      stale.dispose(); receiver.dispose(); reopened.dispose();
    }
  });

  test('media maintenance does not disturb an interrupted restore marker',
      () async {
    final fixture = await newSyntheticPhotoArchive();
    final stale = AgendaStore();
    final receiver = AgendaStore();
    final reopened = AgendaStore();
    try {
      await stale.load();
      AgendaStore.restoreFailurePhaseForTesting = 'crash_after_media_promotion';
      await expectLater(
        receiver.restoreBackupZip(fixture.zip, merge: false),
        throwsA(predicate((Object? error) =>
            error.toString().contains('crash_after_media_promotion'))),
      );
      AgendaStore.restoreFailurePhaseForTesting = null;
      final marker = LocalStateStore.instance.getString('backup_restore_transaction_v1');
      expect(marker, isNotNull);
      expect((jsonDecode(marker!) as Map)['phase'], 'canonical_media_ready');
      expect(await MediaAssetStore.instance.read(fixture.assetId),
          orderedEquals(fixture.bytes));
      await stale.runMediaMaintenanceForTesting();
      expect(LocalStateStore.instance.getString('backup_restore_transaction_v1'), marker);
      expect(await MediaAssetStore.instance.read(fixture.assetId), orderedEquals(fixture.bytes));
      await reopened.load();
      expect(LocalStateStore.instance.getString('backup_restore_transaction_v1'), isNull);
      expect(await MediaAssetStore.instance.read(fixture.assetId), isNull);
      expect(reopened.journal(DateTime(2026, 9, 24)).blocks, isEmpty);
    } finally {
      AgendaStore.restoreFailurePhaseForTesting = null;
      stale.dispose(); receiver.dispose(); reopened.dispose();
    }
  });

  test('maintenance does not enter pruning while a restore is active', () async {
    final fixture = await newSyntheticPhotoArchive();
    final stale = AgendaStore();
    final receiver = AgendaStore();
    try {
      await stale.load();
      var pruneEntered = false;
      AgendaStore.beforeMediaPruneForTesting = () async { pruneEntered = true; };
      final restore = receiver.restoreBackupZip(fixture.zip, merge: false);
      try {
        await stale.runMediaMaintenanceForTesting();
        expect(pruneEntered, isFalse);
      } finally { await restore; }
      expect(await MediaAssetStore.instance.read(fixture.assetId), orderedEquals(fixture.bytes));
    } finally {
      AgendaStore.beforeMediaPruneForTesting = null;
      stale.dispose(); receiver.dispose();
    }
  });

  test('restore serializes after already-running media maintenance', () async {
    final fixture = await newSyntheticPhotoArchive();
    final stale = AgendaStore();
    final receiver = AgendaStore();
    final entered = Completer<void>();
    final release = Completer<void>();
    Future<void>? maintenance;
    Future<void>? restore;
    try {
      await stale.load();
      AgendaStore.beforeMediaPruneForTesting = () {
        if (!entered.isCompleted) entered.complete();
        return release.future;
      };
      maintenance = stale.runMediaMaintenanceForTesting();
      await entered.future.timeout(const Duration(seconds: 10));
      var restoreEntered = false;
      AgendaStore.beforeBackupRestoreForTesting = () { restoreEntered = true; };
      restore = receiver.restoreBackupZip(fixture.zip, merge: false);
      expect(restoreEntered, isFalse);
      expect(LocalStateStore.instance.getString('backup_restore_transaction_v1'), isNull);
      release.complete();
      await maintenance;
      await restore;
      expect(restoreEntered, isTrue);
      expect(await MediaAssetStore.instance.read(fixture.assetId), orderedEquals(fixture.bytes));
    } finally {
      if (!release.isCompleted) release.complete();
      try {
        if (maintenance != null) await maintenance;
        if (restore != null) await restore;
      } finally {
        AgendaStore.beforeBackupRestoreForTesting = null;
        AgendaStore.beforeMediaPruneForTesting = null;
        stale.dispose(); receiver.dispose();
      }
    }
  });

  test('invalid persisted reference JSON prevents media pruning', () async {
    final fixture = await newSyntheticPhotoArchive();
    final stale = AgendaStore();
    try {
      await stale.load();
      await MediaAssetStore.instance.put(fixture.bytes);
      final malformedReferences = <(String, String)>[
        ('journals_v1', '{"mediaAssetId":"${fixture.assetId}"'),
        ('journals_v1', '{'),
        ('trash_v1', '['),
        ('journals_v1', '[]'),
        ('trash_v1', '{}'),
      ];
      for (final (key, value) in malformedReferences) {
        // Keep the other authoritative key valid to isolate each scenario.
        await LocalStateStore.instance.setString('journals_v1', '{}');
        await LocalStateStore.instance.setString('trash_v1', '[]');
        await LocalStateStore.instance.setString(key, value);
        await stale.runMediaMaintenanceForTesting();
        expect(await MediaAssetStore.instance.read(fixture.assetId),
            orderedEquals(fixture.bytes), reason: 'Unreadable $key: $value');
      }
    } finally {
      stale.dispose();
    }
  });

  test('draft image acquisition waits for earlier GC and retains until release', () async {
    final stale = AgendaStore();
    final entered = Completer<void>();
    final release = Completer<void>();
    final media = MediaAssetStore.instance;
    final bytes = Uint8List.fromList(List<int>.generate(128, (i) => (i * 31 + 9) % 251));
    final expectedId = media.contentAssetId(bytes);
    Future<void>? maintenance;
    Future<String>? acquisition;
    String? acquiredId;
    try {
      await stale.load();
      // The old GC has an unreferenced asset with the same content.
      expect(await media.put(bytes), expectedId);
      AgendaStore.beforeMediaPruneForTesting = () {
        if (!entered.isCompleted) entered.complete();
        return release.future;
      };
      maintenance = stale.runMediaMaintenanceForTesting();
      await entered.future.timeout(const Duration(seconds: 10));

      acquisition = AgendaStore.retainDiaryDraftMedia(bytes);
      // A direct putForDraft claims a retain synchronously before writing.
      // It must not enter the backend while the earlier GC owns deletion.
      final retainedBeforeGcReleased = media.isDraftMediaRetained(expectedId);
      release.complete();
      await maintenance;
      acquiredId = await acquisition;
      expect(retainedBeforeGcReleased, isFalse);
      expect(acquiredId, expectedId);
      expect(media.isDraftMediaRetained(expectedId), isTrue);
      expect(await media.listStoredAssetIds(), contains(expectedId));
      expect(await media.read(expectedId), orderedEquals(bytes));

      AgendaStore.beforeMediaPruneForTesting = null;
      await stale.runMediaMaintenanceForTesting();
      expect(await media.listStoredAssetIds(), contains(expectedId));
      media.releaseDraftMedia(acquiredId);
      acquiredId = null;
      expect(media.isDraftMediaRetained(expectedId), isFalse);
      await stale.runMediaMaintenanceForTesting();
      expect(await media.listStoredAssetIds(), isNot(contains(expectedId)));
    } finally {
      if (!release.isCompleted) release.complete();
      try {
        if (maintenance != null) await maintenance;
        if (acquisition != null) await acquisition;
      } finally {
        if (acquiredId != null) media.releaseDraftMedia(acquiredId);
        AgendaStore.beforeMediaPruneForTesting = null;
        stale.dispose();
      }
    }
  });

  test('failed draft acquisition releases the retain and existing GC lease', () async {
    final stale = AgendaStore();
    final media = MediaAssetStore.instance;
    final invalid = Uint8List(0);
    final invalidId = media.contentAssetId(invalid);
    String? acquiredId;
    try {
      await stale.load();
      await expectLater(
        AgendaStore.retainDiaryDraftMedia(invalid),
        throwsA(isA<ArgumentError>()),
      );
      expect(media.isDraftMediaRetained(invalidId), isFalse);

      var pruneEntered = false;
      AgendaStore.beforeMediaPruneForTesting = () async { pruneEntered = true; };
      await stale.runMediaMaintenanceForTesting();
      expect(pruneEntered, isTrue);

      acquiredId = await AgendaStore.retainDiaryDraftMedia(Uint8List.fromList([17, 29, 43]))
          .timeout(const Duration(seconds: 10));
      expect(media.isDraftMediaRetained(acquiredId), isTrue);
      expect(await media.listStoredAssetIds(), contains(acquiredId));
    } finally {
      if (acquiredId != null) media.releaseDraftMedia(acquiredId);
      AgendaStore.beforeMediaPruneForTesting = null;
      stale.dispose();
    }
  });

  test('ordinary photo transaction survives an earlier GC deleting same content', () async {
    final stale = AgendaStore();
    final writer = AgendaStore();
    final reopened = AgendaStore();
    final entered = Completer<void>();
    final release = Completer<void>();
    final bytes = Uint8List.fromList(List<int>.generate(128, (i) => (i * 19 + 7) % 251));
    final date = DateTime(2026, 9, 25);
    Future<void>? maintenance;
    Future<void>? write;
    try {
      await stale.load();
      await writer.load();
      // Same content already physically present but unreferenced: old GC owns deletion.
      final expectedId = await MediaAssetStore.instance.put(bytes);
      expect(await MediaAssetStore.instance.listStoredAssetIds(), contains(expectedId));
      AgendaStore.beforeMediaPruneForTesting = () {
        if (!entered.isCompleted) entered.complete();
        return release.future;
      };
      maintenance = stale.runMediaMaintenanceForTesting();
      await entered.future.timeout(const Duration(seconds: 10));
      var writerEntered = false;
      var orphanDeletedBeforePut = false;
      write = writer.withDiaryMediaTransaction((put) async {
        writerEntered = true;
        orphanDeletedBeforePut =
            !(await MediaAssetStore.instance.listStoredAssetIds()).contains(expectedId);
        final id = await put(bytes);
        final thumbnailId = await put(bytes);
        expect(id, expectedId);
        expect(thumbnailId, expectedId);
        await writer.saveJournal(date, DayJournal(blocks: [
          DiaryBlock(id: 'ordinary-photo-gc', type: DiaryBlockType.photo,
            createdAt: date, mediaAssetId: id,
            mediaThumbnailAssetId: thumbnailId, ocrScanned: true),
        ]));
      });
      final enteredBeforeGcRelease = writerEntered;
      // Reproduce the old ordering if the original direct writer enters immediately.
      if (enteredBeforeGcRelease) await write;
      release.complete();
      await maintenance;
      await write;
      expect(await MediaAssetStore.instance.listStoredAssetIds(), contains(expectedId));
      expect(await MediaAssetStore.instance.read(expectedId), orderedEquals(bytes));
      expect(enteredBeforeGcRelease, isFalse);
      expect(orphanDeletedBeforePut, isTrue);
      expect(LocalStateStore.instance.getKeys().any((key) =>
          LocalStateStore.instance.getString(key)?.contains(expectedId) ?? false), isTrue);
      await reopened.load();
      final photo = reopened.journal(date).blocks.single;
      expect(photo.mediaAssetId, expectedId);
      expect(photo.mediaThumbnailAssetId, expectedId);
      expect(await MediaAssetStore.instance.listStoredAssetIds(), contains(expectedId));
      expect(await MediaAssetStore.instance.read(expectedId), orderedEquals(bytes));
    } finally {
      if (!release.isCompleted) release.complete();
      try {
        if (maintenance != null) await maintenance;
        if (write != null) await write;
      } finally {
        AgendaStore.beforeMediaPruneForTesting = null;
        stale.dispose(); writer.dispose(); reopened.dispose();
      }
    }
  });

  test('media GC skips during ordinary voice put and awaited commit', () async {
    final stale = AgendaStore();
    final writer = AgendaStore();
    final entered = Completer<void>();
    final release = Completer<void>();
    final bytes = Uint8List.fromList(List<int>.generate(128, (i) => (i * 23 + 5) % 251));
    final date = DateTime(2026, 9, 26);
    Future<void>? write;
    late String assetId;
    try {
      await stale.load();
      await writer.load();
      write = writer.withDiaryMediaTransaction((put) async {
        assetId = await put(bytes);
        entered.complete();
        await release.future;
        await writer.saveJournal(date, DayJournal(blocks: [
          DiaryBlock(id: 'ordinary-voice-gc', type: DiaryBlockType.voice,
            createdAt: date, mediaAssetId: assetId),
        ]));
      });
      await entered.future.timeout(const Duration(seconds: 10));
      var pruneEntered = false;
      AgendaStore.beforeMediaPruneForTesting = () async { pruneEntered = true; };
      await stale.runMediaMaintenanceForTesting();
      final prunedBeforeCommit = pruneEntered;
      release.complete();
      await write;
      expect(await MediaAssetStore.instance.listStoredAssetIds(), contains(assetId));
      expect(await MediaAssetStore.instance.read(assetId), orderedEquals(bytes));
      expect(prunedBeforeCommit, isFalse);
      await stale.runMediaMaintenanceForTesting();
      expect(pruneEntered, isTrue);
      expect(await MediaAssetStore.instance.listStoredAssetIds(), contains(assetId));
      expect(await MediaAssetStore.instance.read(assetId), orderedEquals(bytes));
    } finally {
      if (!release.isCompleted) release.complete();
      try { if (write != null) await write; } finally {
        AgendaStore.beforeMediaPruneForTesting = null;
        stale.dispose(); writer.dispose();
      }
    }
  });

  test('failed ordinary media commit releases GC exclusion', () async {
    final stale = AgendaStore();
    final writer = AgendaStore();
    final bytes = Uint8List.fromList(List<int>.generate(128, (i) => (i * 29 + 11) % 251));
    final date = DateTime(2026, 9, 27);
    late String assetId;
    try {
      await stale.load();
      await writer.load();
      await expectLater(writer.withDiaryMediaTransaction((put) async {
        assetId = await put(bytes);
        LocalStateStore.instance.failNextBatchForTesting();
        await writer.saveJournal(date, DayJournal(blocks: [
          DiaryBlock(id: 'failed-media-gc', type: DiaryBlockType.voice,
            createdAt: date, mediaAssetId: assetId),
        ]));
      }), throwsA(isA<StateError>().having((e) => e.message, 'message', 'injected_local_batch_failure')));
      expect(writer.journal(date).blocks, isEmpty);
      expect(LocalStateStore.instance.getKeys().any((key) =>
          LocalStateStore.instance.getString(key)?.contains(assetId) ?? false), isFalse);
      expect(await MediaAssetStore.instance.read(assetId), orderedEquals(bytes));
      var pruneEntered = false;
      AgendaStore.beforeMediaPruneForTesting = () async { pruneEntered = true; };
      await stale.runMediaMaintenanceForTesting();
      expect(pruneEntered, isTrue);
      expect(await MediaAssetStore.instance.listStoredAssetIds(), isNot(contains(assetId)));
      expect(await MediaAssetStore.instance.read(assetId), isNull);
    } finally {
      AgendaStore.beforeMediaPruneForTesting = null;
      stale.dispose(); writer.dispose();
    }
  });

  test('ordinary media writers queue behind restore and each other', () async {
    final fixture = await newSyntheticPhotoArchive();
    final stale = AgendaStore();
    final receiver = AgendaStore();
    final reopened = AgendaStore();
    final gcEntered = Completer<void>();
    final releaseGc = Completer<void>();
    final firstHolding = Completer<void>();
    final releaseFirst = Completer<void>();
    final firstDate = DateTime(2026, 9, 28);
    final secondDate = DateTime(2026, 9, 29);
    final firstBytes = Uint8List.fromList(List<int>.generate(128, (i) => (i * 31 + 1) % 251));
    final secondBytes = Uint8List.fromList(List<int>.generate(128, (i) => (i * 37 + 2) % 251));
    Future<void>? maintenance;
    Future<void>? restore;
    Future<void>? first;
    Future<void>? second;
    late String firstId;
    late String secondId;
    try {
      await stale.load();
      await receiver.load();
      AgendaStore.beforeMediaPruneForTesting = () {
        if (!gcEntered.isCompleted) gcEntered.complete();
        return releaseGc.future;
      };
      maintenance = stale.runMediaMaintenanceForTesting();
      await gcEntered.future.timeout(const Duration(seconds: 10));
      restore = receiver.restoreBackupZip(fixture.zip, merge: false);
      var firstEntered = false;
      first = receiver.withDiaryMediaTransaction((put) async {
        firstEntered = true;
        expect(LocalStateStore.instance.getString('backup_restore_transaction_v1'), isNull);
        expect(receiver.journal(DateTime(2026, 9, 24)).blocks.single.mediaAssetId, fixture.assetId);
        expect(await MediaAssetStore.instance.listStoredAssetIds(), contains(fixture.assetId));
        firstId = await put(firstBytes);
        firstHolding.complete();
        await releaseFirst.future;
        await receiver.saveJournal(firstDate, DayJournal(blocks: [
          DiaryBlock(id: 'queued-first-voice', type: DiaryBlockType.voice,
            createdAt: firstDate, mediaAssetId: firstId),
        ]));
      });
      expect(firstEntered, isFalse);
      releaseGc.complete();
      await maintenance;
      await restore;
      await firstHolding.future.timeout(const Duration(seconds: 10));
      var secondEntered = false;
      second = receiver.withDiaryMediaTransaction((put) async {
        secondEntered = true;
        expect(receiver.journal(firstDate).blocks.single.mediaAssetId, firstId);
        expect(LocalStateStore.instance.getKeys().any((key) =>
          LocalStateStore.instance.getString(key)?.contains(firstId) ?? false), isTrue);
        secondId = await put(secondBytes);
        await receiver.saveJournal(secondDate, DayJournal(blocks: [
          DiaryBlock(id: 'queued-second-voice', type: DiaryBlockType.voice,
            createdAt: secondDate, mediaAssetId: secondId),
        ]));
      });
      expect(secondEntered, isFalse);
      await expectLater(receiver.restoreBackupZip(fixture.zip, merge: false),
          throwsA(isA<StateError>().having((e) => e.message, 'message', 'backup_restore_in_progress')));
      releaseFirst.complete();
      await first;
      await second;
      expect(secondEntered, isTrue);
      await reopened.load();
      expect(reopened.journal(firstDate).blocks.single.mediaAssetId, firstId);
      expect(reopened.journal(secondDate).blocks.single.mediaAssetId, secondId);
      expect(await MediaAssetStore.instance.listStoredAssetIds(), containsAll([fixture.assetId, firstId, secondId]));
      expect(await MediaAssetStore.instance.read(firstId), orderedEquals(firstBytes));
      expect(await MediaAssetStore.instance.read(secondId), orderedEquals(secondBytes));
    } finally {
      if (!releaseGc.isCompleted) releaseGc.complete();
      if (!releaseFirst.isCompleted) releaseFirst.complete();
      try {
        if (maintenance != null) await maintenance;
        if (restore != null) await restore;
        if (first != null) await first;
        if (second != null) await second;
      } finally {
        AgendaStore.beforeMediaPruneForTesting = null;
        stale.dispose(); receiver.dispose(); reopened.dispose();
      }
    }
  });

  test('invalid backup is rejected before restore', () {
    final store = AgendaStore();

    expect(
      () => store.inspectBackup('{"format":"something_else"}'),
      throwsA(isA<FormatException>()),
    );
  });

  test('ZIP backup separates media from JSON and restores it', () async {
    final photoBytes = Uint8List.fromList(
      List<int>.generate(128, (index) => (index * 13) % 251),
    );
    final encoded = base64Encode(photoBytes);
    final assetId = await MediaAssetStore.instance.put(photoBytes);

    final source = AgendaStore();
    source.journals['2026-09-23'] = DayJournal(
      beautiful: 'Backup ZIP',
      blocks: [
        DiaryBlock(
          id: 'photo-zip',
          type: DiaryBlockType.photo,
          createdAt: DateTime(2026, 9, 23, 12),
          text: 'Foto separata',
          mediaAssetId: assetId,
          mediaThumbnailAssetId: assetId,
        ),
      ],
    );

    final zip = await source.createBackupZip();
    final decoded = BackupFileService.instance.decodeZipBackup(zip);
    final summary = source.inspectBackupZip(zip);

    expect(summary.journalCount, 1);
    expect(decoded.media.keys, contains(assetId));
    expect(decoded.dataJson, isNot(contains(encoded)));
    expect(decoded.dataJson, contains(assetId));

    await MediaAssetStore.instance.resetForTesting();
    expect(await MediaAssetStore.instance.read(assetId), isNull);

    final restored = AgendaStore();
    await restored.restoreBackupZip(zip, merge: false);

    final block =
        restored.journal(DateTime(2026, 9, 23)).blocks.single;
    expect(block.mediaAssetId, assetId);
    expect(
      await MediaAssetStore.instance.read(assetId),
      orderedEquals(photoBytes),
    );

    source.dispose();
    restored.dispose();
  });

  test('ZIP backup rejects missing or inconsistent manifest data', () {
    final invalid = BackupFileService.instance.buildZipBackup(
      manifestJson: jsonEncode({
        'format': 'wrong_format',
        'bundleVersion': 1,
        'dataSha256': 'invalid',
        'media': <Object>[],
      }),
      dataJson: jsonEncode({
        'format': 'agenda_per_anna_backup',
        'schemaVersion': 1,
        'appVersion': 'test',
        'exportedAt': DateTime(2026, 9, 23).toIso8601String(),
        'data': <String, Object>{},
      }),
      media: const <String, Uint8List>{},
    );

    final store = AgendaStore();
    expect(
      () => store.inspectBackupZip(invalid),
      throwsA(isA<FormatException>()),
    );
    store.dispose();
  });

}
