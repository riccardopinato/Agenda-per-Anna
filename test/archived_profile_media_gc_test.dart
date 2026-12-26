import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:agenda_per_anna/local_state_store.dart';
import 'package:agenda_per_anna/main.dart';
import 'package:agenda_per_anna/media_asset_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const profilesKey = 'account_profiles_v1';
final day = DateTime(2026, 12, 26);

Future<String> saveVoice(AgendaStore store, Uint8List bytes) async {
  late String id;
  await store.withDiaryMediaTransaction((put) async {
    id = await put(bytes);
    await store.saveJournal(
      day,
      DayJournal(
        blocks: [
          DiaryBlock(
            id: 'private-media',
            type: DiaryBlockType.voice,
            createdAt: day,
            mediaAssetId: id,
          ),
        ],
      ),
    );
  });
  return id;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    await LocalStateStore.instance.resetForTesting();
    await MediaAssetStore.instance.resetForTesting();
    SharedPreferences.setMockInitialValues({});
    AgendaStore.beforeMediaPruneForTesting = null;
  });

  tearDown(() async {
    AgendaStore.beforeMediaPruneForTesting = null;
    await LocalStateStore.instance.resetForTesting();
    await MediaAssetStore.instance.resetForTesting();
  });

  test('single profile still prunes unreferenced media', () async {
    final store = AgendaStore();
    addTearDown(store.dispose);
    await store.load();
    await store.continueWithoutAccount();
    final bytes = Uint8List.fromList([1, 2, 3, 4]);
    final retained = await saveVoice(store, bytes);
    final orphan = await MediaAssetStore.instance.put(
      Uint8List.fromList([8, 7, 6, 5]),
    );
    expect(LocalStateStore.instance.getString(profilesKey), isNull);

    await store.runMediaMaintenanceForTesting();

    expect(await MediaAssetStore.instance.read(retained), orderedEquals(bytes));
    expect(await MediaAssetStore.instance.read(orphan), isNull);
  });

  test(
    'A to B maintenance to A preserves the archived content digest',
    () async {
      final store = AgendaStore();
      addTearDown(store.dispose);
      await store.load();
      await store.activateCloudAccount('account-A');
      final bytes = Uint8List.fromList([11, 12, 13, 14]);
      final retained = await saveVoice(store, bytes);
      final orphan = await MediaAssetStore.instance.put(
        Uint8List.fromList([19, 18, 17, 16]),
      );

      await store.activateCloudAccount('account-B');
      expect(store.journal(day).blocks, isEmpty);
      final archive =
          jsonDecode(LocalStateStore.instance.getString(profilesKey)!) as Map;
      final archivedA = archive['user:account-A'] as Map;
      expect(archivedA['journals_v1'], contains(retained));
      var pruneEntered = false;
      AgendaStore.beforeMediaPruneForTesting = () async {
        pruneEntered = true;
      };
      await store.runMediaMaintenanceForTesting();

      expect(pruneEntered, isFalse);
      expect(
        await MediaAssetStore.instance.read(retained),
        orderedEquals(bytes),
      );
      // Intentional conservative retention until cross-profile GC is qualified.
      expect(await MediaAssetStore.instance.read(orphan), isNotNull);
      await store.activateCloudAccount('account-A');
      expect(store.journal(day).blocks.single.mediaAssetId, retained);
      expect(
        await MediaAssetStore.instance.read(retained),
        orderedEquals(bytes),
      );
    },
  );

  for (final raw in ['not-json', '[]', '{"guest":{"unknown":"value"}}']) {
    test(
      'malformed or unknown archived envelope prevents prune: $raw',
      () async {
        final store = AgendaStore();
        addTearDown(store.dispose);
        await store.load();
        await LocalStateStore.instance.setString(profilesKey, raw);
        final orphan = await MediaAssetStore.instance.put(
          Uint8List.fromList([21, 22, 23, 24]),
        );
        var pruneEntered = false;
        AgendaStore.beforeMediaPruneForTesting = () async {
          pruneEntered = true;
        };
        await store.runMediaMaintenanceForTesting();
        expect(pruneEntered, isFalse);
        expect(await MediaAssetStore.instance.read(orphan), isNotNull);
      },
    );
  }

  test(
    'recovered empty archive cannot establish complete media references',
    () async {
      final store = AgendaStore();
      addTearDown(store.dispose);
      await store.load();
      final state = LocalStateStore.instance;
      await state.setString(profilesKey, '{}');
      await state.setString(profilesKey, '{"guest":{"journals_v1":"{}"}}');
      await state.corruptRecordChecksumForTesting(profilesKey);
      await state.reloadValidatedRecordsForTesting();
      expect(state.getString(profilesKey), '{}');
      expect(state.recoveredKeys, contains(profilesKey));
      final orphan = await MediaAssetStore.instance.put(
        Uint8List.fromList([25, 26, 27, 28]),
      );
      var pruneEntered = false;
      AgendaStore.beforeMediaPruneForTesting = () async {
        pruneEntered = true;
      };
      await store.runMediaMaintenanceForTesting();
      expect(pruneEntered, isFalse);
      expect(await MediaAssetStore.instance.read(orphan), isNotNull);
    },
  );

  test('profile transition fences an already-running GC snapshot', () async {
    final store = AgendaStore();
    addTearDown(store.dispose);
    await store.load();
    await store.continueWithoutAccount();
    final orphan = await MediaAssetStore.instance.put(
      Uint8List.fromList([31, 32, 33, 34]),
    );
    final entered = Completer<void>();
    final release = Completer<void>();
    AgendaStore.beforeMediaPruneForTesting = () async {
      entered.complete();
      await release.future;
    };
    final maintenance = store.runMediaMaintenanceForTesting();
    Future<void>? transition;
    try {
      await entered.future.timeout(const Duration(seconds: 10));
      final epoch = store.accountScopeEpoch;
      var completed = false;
      final switching = store.activateCloudAccount('account-B').whenComplete(
        () {
          completed = true;
        },
      );
      transition = switching;
      for (var i = 0; i < 100 && store.accountScopeEpoch == epoch; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(store.accountScopeEpoch, epoch + 1);
      expect(completed, isFalse);
      expect(store.activeAccountId, isNull);
      release.complete();
      await Future.wait([maintenance, switching]);
      expect(store.activeAccountId, 'account-B');
      // The snapshot was abandoned before deletion and archived scope retained.
      expect(await MediaAssetStore.instance.read(orphan), isNotNull);
      // Synthetic test only: remove the empty guest archive to establish a
      // single-profile reference scope and prove both guards were released.
      AgendaStore.beforeMediaPruneForTesting = null;
      await LocalStateStore.instance.setString(profilesKey, '{}');
      await store.runMediaMaintenanceForTesting();
      expect(await MediaAssetStore.instance.read(orphan), isNull);
    } finally {
      if (!release.isCompleted) release.complete();
      await maintenance;
      if (transition != null) await transition;
    }
  });
}
