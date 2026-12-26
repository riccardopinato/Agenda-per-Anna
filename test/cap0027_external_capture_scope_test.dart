import 'dart:async';
import 'dart:io';

import 'package:agenda_per_anna/local_state_store.dart';
import 'package:agenda_per_anna/main.dart';
import 'package:agenda_per_anna/media_asset_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

  test('external Inbox capture rejects stale A to B to A scope', () async {
    final store = AgendaStore();
    addTearDown(store.dispose);
    await store.load();
    await store.activateCloudAccount('account-A');
    await store.addInboxEntry('Existing private Inbox record');
    final staleGuard = Cap0160TagEditGuard(store);
    expect(staleGuard.isCurrent, isTrue);

    await store.activateCloudAccount('account-B');
    expect(store.inbox, isEmpty);
    await store.activateCloudAccount('account-A');
    expect(staleGuard.isCurrent, isFalse);
    await expectLater(
      store.addInboxEntry('Rejected capture', scopeGuard: staleGuard),
      throwsA(isA<Cap0160ScopeChanged>()),
    );
    expect(store.inbox.map((entry) => entry.text), ['Existing private Inbox record']);

    final currentGuard = Cap0160TagEditGuard(store);
    await store.addInboxEntry('New intentional capture', scopeGuard: currentGuard);
    expect(store.inbox.map((entry) => entry.text),
      ['New intentional capture', 'Existing private Inbox record']);
    await store.activateCloudAccount('account-B');
    expect(store.inbox, isEmpty);
    await store.activateCloudAccount('account-A');
    expect(store.inbox.map((entry) => entry.text),
      ['New intentional capture', 'Existing private Inbox record']);
  });

  test('queued external Inbox write rolls back before account switch', () async {
    final store = AgendaStore();
    addTearDown(store.dispose);
    await store.load();
    await store.continueWithoutAccount();
    await store.addInboxEntry('Existing guest Inbox entry');
    final guard = Cap0160TagEditGuard(store);

    // Reuse the real serialized mutation barrier. The write below is queued
    // behind a preceding ordinary write and must be rejected before the
    // account-transition snapshot includes its optimistic projection.
    final preceding = store.upsert(
      AgendaItem(
        id: 'existing-other-mutation',
        title: 'Unrelated',
        note: '',
        date: DateTime(2027, 1, 1),
        type: ItemType.task,
      ),
      synchronizeReminders: false,
    );
    final capture = store.addInboxEntry(
      'Rejected guest share',
      scopeGuard: guard,
    );
    final rejected = expectLater(capture, throwsA(isA<Cap0160ScopeChanged>()));
    final transition = store.activateCloudAccount('account-B');
    await Future.wait([preceding, rejected, transition]);
    expect(store.inbox, isEmpty);

    await store.activateCloudAccount(null);
    expect(store.inbox.map((entry) => entry.text), ['Existing guest Inbox entry']);
    expect(store.items.any((item) => item.id == 'existing-other-mutation'), isTrue);
  });

  for (final toInbox in [true, false]) {
    test('generic failed capture batch rolls back before profile transition '
        '(inbox=$toInbox)', () async {
      final store = AgendaStore();
      addTearDown(store.dispose);
      await store.load();
      await store.continueWithoutAccount();
      final day = DateTime(2026, 12, 26);
      final original = DiaryBlock(
        id: 'existing-diary',
        type: DiaryBlockType.note,
        createdAt: day,
        text: 'Original diary text',
      );
      await store.addInboxEntry('Existing guest Inbox entry');
      await store.saveJournal(day, DayJournal(blocks: [original]));
      final guard = Cap0160TagEditGuard(store);
      final entered = Completer<void>();
      final release = Completer<void>();
      LocalStateStore.instance.failNextBatchForTesting(
        beforeFailure: () async {
          entered.complete();
          await release.future;
        },
      );
      final write = toInbox
          ? store.addInboxEntry('Failed external share', scopeGuard: guard)
          : store.saveJournal(
              day,
              DayJournal(blocks: [
                original,
                DiaryBlock(
                  id: 'failed-diary-capture',
                  type: DiaryBlockType.note,
                  createdAt: day,
                  text: 'Failed diary share',
                ),
              ]),
              scopeGuard: guard,
            );
      final rejected = expectLater(
        write,
        throwsA(isA<StateError>().having(
          (error) => error.message,
          'message',
          'injected_local_batch_failure',
        )),
      );
      await entered.future; // Guard was current and the batch already began.
      final transition = store.activateCloudAccount('account-B');
      try {
        for (var attempt = 0; attempt < 100 && guard.isCurrent; attempt++) {
          await Future<void>.delayed(Duration.zero);
        }
        expect(guard.isCurrent, isFalse);
      } finally {
        release.complete();
      }
      await Future.wait([rejected, transition]);
      expect(store.inbox, isEmpty);
      expect(store.journal(day).blocks, isEmpty);

      // The failed optimistic projection must not be captured in the archived
      // guest scope when the account transition drains the mutation queue.
      await store.activateCloudAccount(null);
      expect(store.inbox.map((entry) => entry.text), ['Existing guest Inbox entry']);
      expect(store.journal(day).blocks.map((block) => block.id), ['existing-diary']);
    }, timeout: const Timeout(Duration(seconds: 30)));
  }

  test('private capture is rejected for shared-only visibility', () async {
    final store = AgendaStore();
    addTearDown(store.dispose);
    await store.load();
    await store.continueWithoutAccount();
    store.setAgendaContentFilter(AgendaContentFilter.sharedOnly);
    final guard = Cap0160TagEditGuard(store);
    expect(guard.isCurrent, isFalse);
    await expectLater(
      store.addInboxEntry('Must not cross visibility boundary', scopeGuard: guard),
      throwsA(isA<Cap0160ScopeChanged>()),
    );
    expect(store.inbox, isEmpty);
  });

  test('external diary capture rejects a stale scope via the canonical writer', () async {
    final store = AgendaStore();
    addTearDown(store.dispose);
    await store.load();
    await store.activateCloudAccount('account-A');
    final day = DateTime(2026, 12, 26);
    final original = DiaryBlock(
      id: 'original',
      type: DiaryBlockType.note,
      createdAt: day,
      text: 'Original diary text',
    );
    await store.saveJournal(day, DayJournal(blocks: [original]));
    final guard = Cap0160TagEditGuard(store);
    await store.activateCloudAccount('account-B');
    await store.activateCloudAccount('account-A');
    await expectLater(
      store.saveJournal(
        day,
        DayJournal(blocks: [
          original,
          DiaryBlock(
            id: 'unwanted-share',
            type: DiaryBlockType.note,
            createdAt: day,
            text: 'Rejected diary share',
          ),
        ]),
        scopeGuard: guard,
      ),
      throwsA(isA<Cap0160ScopeChanged>()),
    );
    expect(store.journal(day).blocks.map((block) => block.id), ['original']);
  });

  test('external text and photo flow wires the scoped canonical writers', () {
    final screen = File('lib/src/screens/home_inbox_search.dart').readAsStringSync();
    final helpers = File('lib/src/unified_capture.dart').readAsStringSync();
    final external = screen.substring(
      screen.indexOf('Future<void> _handleIncomingShareCapture('),
      screen.indexOf('Future<void> _showQuickCapture('),
    );
    expect(external, contains('final scopeGuard = Cap0160TagEditGuard(store)'));
    expect(external, contains('_ensureUnifiedCaptureScope(scopeGuard)'));
    expect(external, contains('scopeGuard: scopeGuard'));
    expect(external, contains('context.mounted && scopeGuard.isCurrent'));
    expect(external, contains('finally'));
    expect(external, contains('discardImage(capture.imageToken)'));
    expect(helpers, contains('store.addInboxEntry(value, scopeGuard: scopeGuard)'));
    expect(helpers, contains('store.withDiaryMediaTransaction((put) async'));
    expect(helpers, contains('scopeGuard: scopeGuard'));
  });

  test('capture failure feedback is localized in all supported languages', () {
    for (final language in ['it', 'en', 'es', 'fr', 'pt']) {
      final strings = AnnaStrings(language);
      expect(strings.v100ShareScopeChanged, isNotEmpty);
      expect(strings.v100ShareSaveUnconfirmed, isNotEmpty);
      expect(strings.v100ShareScopeChanged, isNot(strings.v100ShareSaveUnconfirmed));
    }
  });
}
