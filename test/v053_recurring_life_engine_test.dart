import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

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

  test('recurrence dates are civil-calendar safe', () {
    expect(
      recurrenceDateForRule(
        DateTime(2024, 2, 29),
        RecurrenceRule.yearly,
        1,
      ),
      DateTime(2025, 2, 28),
    );
    expect(
      recurrenceDateForRule(
        DateTime(2027, 1, 31),
        RecurrenceRule.monthly,
        1,
      ),
      DateTime(2027, 2, 28),
    );
    expect(
      recurrenceDateForRule(
        DateTime(2026, 9, 26),
        RecurrenceRule.weekly,
        2,
      ),
      DateTime(2026, 10, 10),
    );
  });

  test('agenda item recurrence metadata is backward compatible', () {
    final legacy = AgendaItem.fromJson({
      'id': 'legacy',
      'title': 'Legacy',
      'note': '',
      'date': DateTime(2026, 9, 26).toIso8601String(),
      'type': ItemType.task.name,
      'category': AgendaCategory.personal.name,
    });
    expect(legacy.isRecurring, isFalse);
    expect(legacy.recurrenceRule, RecurrenceRule.none);
    expect(legacy.recurrenceCount, 1);

    final recurring = AgendaItem(
      id: 'recurring',
      title: 'Corso',
      note: '',
      date: DateTime(2026, 9, 26),
      type: ItemType.appointment,
      recurrenceRule: RecurrenceRule.weekly,
      recurrenceSeriesId: 'series-1',
      recurrenceIndex: 2,
      recurrenceCount: 6,
    );
    final restored = AgendaItem.fromJson(recurring.toJson());
    expect(restored.isRecurring, isTrue);
    expect(restored.recurrenceSeriesId, 'series-1');
    expect(restored.recurrenceIndex, 2);
    expect(restored.recurrenceCount, 6);
  });

  test('series creation persists linked ordinary agenda items', () async {
    final store = AgendaStore();
    await store.load();

    await store.createRecurringSeries(
      template: AgendaItem(
        id: 'first',
        title: 'Controllo mensile',
        note: '',
        date: DateTime(2027, 1, 31),
        type: ItemType.task,
      ),
      rule: RecurrenceRule.monthly,
      count: 4,
    );

    expect(store.items, hasLength(4));
    final seriesId = store.items.first.recurrenceSeriesId;
    expect(seriesId, isNotNull);
    expect(
      store.items.every((item) => item.recurrenceSeriesId == seriesId),
      isTrue,
    );
    expect(
      store.items.map((item) => item.date).toList(),
      [
        DateTime(2027, 1, 31),
        DateTime(2027, 2, 28),
        DateTime(2027, 3, 31),
        DateTime(2027, 4, 30),
      ],
    );

    store.dispose();

    final reloaded = AgendaStore();
    await reloaded.load();
    expect(reloaded.items, hasLength(4));
    expect(
      reloaded.items.every((item) => item.recurrenceSeriesId == seriesId),
      isTrue,
    );
    reloaded.dispose();
  });

  test('creating a series never exposes a partially committed schedule',
      () async {
    final store = AgendaStore();
    await store.load();
    final observed = <int>[];
    void listener() {
      observed.add(store.items.length);
      // Old per-occurrence writer: first event is already durable here.
      // Inject the next write failure, which previously left that event saved.
      if (store.items.length == 1) {
        LocalStateStore.instance.failNextBatchForTesting();
      }
    }

    store.addListener(listener);
    await store.createRecurringSeries(
      template: AgendaItem(
        id: 'first',
        title: 'Monthly',
        note: '',
        date: DateTime(2027, 1, 31),
        type: ItemType.task,
      ),
      rule: RecurrenceRule.monthly,
      count: 4,
    );
    store.removeListener(listener);
    expect(observed, isNotEmpty);
    expect(observed, everyElement(4));
    store.dispose();

    final reloaded = AgendaStore();
    await reloaded.load();
    expect(reloaded.items, hasLength(4));
    expect(reloaded.recurrenceSeriesFor(reloaded.items.first), hasLength(4));
    reloaded.dispose();
  });

  test('failed recurring batch rolls back and retry persists one series',
      () async {
    final store = AgendaStore();
    await store.load();
    final unrelated = AgendaItem(
      id: 'unrelated',
      title: 'Existing task',
      note: '',
      date: DateTime(2027, 1, 1),
      type: ItemType.task,
    );
    await store.upsert(unrelated);
    final newTemplate = AgendaItem(
      id: 'first',
      title: 'New monthly',
      note: '',
      date: DateTime(2027, 1, 31),
      type: ItemType.task,
    );
    Future<void> create(AgendaStore candidate) =>
        candidate.createRecurringSeries(
          template: newTemplate,
          rule: RecurrenceRule.monthly,
          count: 4,
        );

    LocalStateStore.instance.failNextBatchForTesting();
    await expectLater(create(store), throwsStateError);
    expect(store.items.map((item) => item.id), ['unrelated']);
    store.dispose();

    final reloaded = AgendaStore();
    await reloaded.load();
    expect(reloaded.items.map((item) => item.id), ['unrelated']);
    await create(reloaded);
    expect(reloaded.items, hasLength(5));
    reloaded.dispose();

    final finalStore = AgendaStore();
    await finalStore.load();
    final first = finalStore.items.singleWhere((item) => item.id == 'first');
    expect(finalStore.items, hasLength(5));
    expect(finalStore.recurrenceSeriesFor(first), hasLength(4));
    expect(finalStore.items.singleWhere((item) => item.id == 'unrelated').title,
        'Existing task');
    finalStore.dispose();
  });

  test('this-and-future edit leaves earlier occurrence untouched', () async {
    final store = AgendaStore();
    await store.load();

    await store.createRecurringSeries(
      template: AgendaItem(
        id: 'first',
        title: 'Allenamento',
        note: '',
        date: DateTime(2026, 10, 1),
        type: ItemType.appointment,
        start: const TimeOfDay(hour: 18, minute: 0),
      ),
      rule: RecurrenceRule.weekly,
      count: 4,
    );

    final series = store.recurrenceSeriesFor(store.items.first);
    final second = series[1];
    await store.updateRecurringOccurrence(
      second.copyWith(
        title: 'Allenamento serale',
        date: DateTime(2026, 10, 9),
      ),
      scope: RecurringEditScope.thisAndFuture,
    );

    final updated = store.recurrenceSeriesFor(store.items.first);
    expect(updated.first.title, 'Allenamento');
    expect(updated.first.date, DateTime(2026, 10, 1));
    expect(updated[1].title, 'Allenamento serale');
    expect(updated[1].date, DateTime(2026, 10, 9));
    expect(updated[2].date, DateTime(2026, 10, 16));
    expect(updated[3].date, DateTime(2026, 10, 23));
    store.dispose();
  });

  for (final shift in [1, -1]) {
    test('whole-series move by $shift civil day across spring DST', () async {
      tzdata.initializeTimeZones();
      final rome = tz.getLocation('Europe/Rome');
      final store = AgendaStore();
      await store.load();
      const seriesId = 'synthetic-dst-series';
      for (var index = 0; index < 3; index++) {
        await store.upsert(
          AgendaItem(
            id: 'dst-$index',
            title: 'Synthetic task',
            note: '',
            date: tz.TZDateTime(rome, 2027, 3, 27 + index),
            type: ItemType.task,
            done: index == 1,
            recurrenceRule: RecurrenceRule.daily,
            recurrenceSeriesId: seriesId,
            recurrenceIndex: index,
            recurrenceCount: 3,
          ),
          synchronizeReminders: false,
        );
      }
      final series = store.recurrenceSeriesFor(store.items.first);
      final selected = series[shift > 0 ? 1 : 2];
      final moved = tz.TZDateTime(rome, 2027, 3, selected.date.day + shift);
      // Explicit named timezone makes this deterministic even on UTC CI.
      expect(moved.difference(selected.date).inHours, shift * 23);
      await store.updateRecurringOccurrence(
        selected.copyWith(date: moved),
        scope: RecurringEditScope.wholeSeries,
      );
      void verify(AgendaStore candidate) {
        final updated = candidate.recurrenceSeriesFor(candidate.items.first);
        expect(updated.map((item) => item.date).toList(), [
          for (var i = 0; i < 3; i++) DateTime(2027, 3, 27 + i + shift),
        ]);
        expect(
          updated.map((item) => item.id).toList(),
          ['dst-0', 'dst-1', 'dst-2'],
        );
        expect(updated.map((item) => item.done).toList(), [false, true, false]);
        expect(updated.map((item) => item.recurrenceIndex).toList(), [0, 1, 2]);
        expect(
          updated.every(
            (item) =>
                item.recurrenceSeriesId == seriesId &&
                item.recurrenceCount == 3 &&
                item.recurrenceRule == RecurrenceRule.daily,
          ),
          isTrue,
        );
      }
      verify(store);
      store.dispose();
      final reloaded = AgendaStore();
      await reloaded.load();
      verify(reloaded);
      reloaded.dispose();
    });
  }

  for (final scope in [
    RecurringEditScope.thisAndFuture,
    RecurringEditScope.wholeSeries,
  ]) {
    test('metadata-only $scope preserves materialized dates', () async {
      final store = AgendaStore();
      await store.load();

      await store.createRecurringSeries(
        template: AgendaItem(
          id: 'first',
          title: 'Monthly',
          note: '',
          date: DateTime(2027, 1, 31),
          type: ItemType.task,
        ),
        rule: RecurrenceRule.monthly,
        count: 4,
      );
      final initial = store.recurrenceSeriesFor(store.items.first);
      if (scope == RecurringEditScope.wholeSeries) {
        // A prior scoped move can make the earlier and later anchors differ.
        await store.updateRecurringOccurrence(
          initial[2].copyWith(date: DateTime(2027, 3, 29)),
          scope: RecurringEditScope.thisAndFuture,
        );
      }
      final before = store.recurrenceSeriesFor(store.items.first);
      final dates = before.map((item) => item.date).toList();
      final ids = before.map((item) => item.id).toList();
      final done = before.map((item) => item.done).toList();
      await store.updateRecurringOccurrence(
        before[1].copyWith(title: 'New title'),
        scope: scope,
      );

      void verify(AgendaStore candidate) {
        final series = candidate.recurrenceSeriesFor(candidate.items.first);
        expect(series.map((item) => item.date), dates);
        expect(series.map((item) => item.id), ids);
        expect(series.map((item) => item.done), done);
        expect(series.first.title,
            scope == RecurringEditScope.wholeSeries ? 'New title' : 'Monthly');
        expect(series.skip(1).every((item) => item.title == 'New title'), isTrue);
      }

      verify(store);
      store.dispose();
      final reloaded = AgendaStore();
      await reloaded.load();
      verify(reloaded);
      reloaded.dispose();
    });
  }

  for (final scope in [
    RecurringEditScope.thisAndFuture,
    RecurringEditScope.wholeSeries,
  ]) {
    test('scoped edit $scope is durable as one batch and retry is safe',
        () async {
      final store = AgendaStore();
      await store.load();
      await store.createRecurringSeries(
        template: AgendaItem(
          id: 'first',
          title: 'Monthly',
          note: '',
          date: DateTime(2027, 1, 31),
          type: ItemType.task,
          done: true,
        ),
        rule: RecurrenceRule.monthly,
        count: 4,
      );
      final initial = store.recurrenceSeriesFor(store.items.first);
      final before = initial.map((item) => item.toJson()).toList();
      final firstChangedIndex =
          scope == RecurringEditScope.wholeSeries ? 0 : 1;
      final expectedChanged = initial.length - firstChangedIndex;

      // A failed canonical local commit must not leave newer dates or titles.
      LocalStateStore.instance.failNextBatchForTesting();
      await expectLater(
        store.updateRecurringOccurrence(
          initial[1].copyWith(title: 'New monthly'),
          scope: scope,
        ),
        throwsStateError,
      );
      expect(
        store.recurrenceSeriesFor(store.items.first)
            .map((item) => item.toJson()).toList(),
        before,
      );
      store.dispose();

      final reloaded = AgendaStore();
      await reloaded.load();
      final persisted = reloaded.recurrenceSeriesFor(reloaded.items.first);
      expect(persisted.map((item) => item.toJson()).toList(), before);

      // In the old per-occurrence writer a listener observes the first
      // modified occurrence, then a later persistence failure splits the
      // series. The new writer publishes only the complete projection.
      final observed = <int>[];
      void listener() {
        final count =
            reloaded.items.where((item) => item.title == 'New monthly').length;
        observed.add(count);
        if (count > 0 && count < expectedChanged) {
          LocalStateStore.instance.failNextBatchForTesting();
        }
      }

      reloaded.addListener(listener);
      await reloaded.updateRecurringOccurrence(
        persisted[1].copyWith(title: 'New monthly'),
        scope: scope,
      );
      reloaded.removeListener(listener);
      expect(observed, isNotEmpty);
      expect(observed, everyElement(expectedChanged));
      reloaded.dispose();

      final finalStore = AgendaStore();
      await finalStore.load();
      final after = finalStore.recurrenceSeriesFor(finalStore.items.first);
      expect(after.map((item) => item.id), initial.map((item) => item.id));
      expect(after.map((item) => item.date), initial.map((item) => item.date));
      expect(after.map((item) => item.done), initial.map((item) => item.done));
      expect(after.map((item) => item.title), [
        for (var index = 0; index < initial.length; index++)
          if (index < firstChangedIndex) 'Monthly' else 'New monthly',
      ]);
      finalStore.dispose();
    });
  }

  test('queued recurring edit rolls back before switching account scope',
      () async {
    final store = AgendaStore();
    await store.load();
    await store.continueWithoutAccount();
    await store.createRecurringSeries(
      template: AgendaItem(
        id: 'first',
        title: 'Private monthly',
        note: '',
        date: DateTime(2027, 1, 31),
        type: ItemType.task,
      ),
      rule: RecurrenceRule.monthly,
      count: 4,
    );
    final initial = store.recurrenceSeriesFor(store.items.first);
    final before = initial.map((item) => item.toJson()).toList();

    // Hold the serial mutation queue with a real preceding write, then
    // request a profile transition while the scoped edit is queued.
    final preceding = store.upsert(
      AgendaItem(
        id: 'unrelated',
        title: 'Unrelated',
        note: '',
        date: DateTime(2027, 1, 1),
        type: ItemType.task,
      ),
      synchronizeReminders: false,
    );
    final edit = store.updateRecurringOccurrence(
      initial[1].copyWith(title: 'Rejected private edit'),
      scope: RecurringEditScope.wholeSeries,
    );
    final rejected = expectLater(edit, throwsA(isA<Cap0160ScopeChanged>()));
    final transition = store.activateCloudAccount('account-B');
    await Future.wait([preceding, rejected, transition]);
    expect(store.items, isEmpty);

    // Rejected optimistic projections must not be captured in guest storage
    // by the profile transition after it drains the mutation queue.
    await store.activateCloudAccount(null);
    final restored = store.recurrenceSeriesFor(
      store.items.firstWhere((item) => item.id == initial.first.id),
    );
    expect(restored.map((item) => item.toJson()).toList(), before);
    expect(store.items.any((item) => item.id == 'unrelated'), isTrue);
    store.dispose();
  });

  test('committed reminder reconciliation continues after a failed occurrence',
      () async {
    final occurrences = List.generate(3, (index) => AgendaItem(
      id: 'r$index', title: 'Monthly', note: '',
      date: DateTime(2027, 1, index + 1), type: ItemType.task,
    ));
    final calls = <String>[];
    await reconcileCommittedRecurringReminders(
      occurrences: occurrences,
      isCurrent: () => true,
      synchronize: (item) async {
        calls.add(item.id);
        if (item.id == 'r0') throw StateError('synthetic reminder failure');
      },
    );
    expect(calls, ['r0', 'r1', 'r2']);
  });

  test('committed reminder loop does not start more work after scope changes',
      () async {
    final occurrences = List.generate(3, (index) => AgendaItem(
      id: 'r$index', title: 'Monthly', note: '',
      date: DateTime(2027, 1, index + 1), type: ItemType.task,
    ));
    final calls = <String>[];
    var current = true;
    await reconcileCommittedRecurringReminders(
      occurrences: occurrences,
      isCurrent: () => current,
      synchronize: (item) async {
        calls.add(item.id);
        current = false;
      },
    );
    expect(calls, ['r0']);
  });

  test('future-series delete reuses Trash lifecycle', () async {
    final store = AgendaStore();
    await store.load();

    await store.createRecurringSeries(
      template: AgendaItem(
        id: 'first',
        title: 'Pagamento',
        note: '',
        date: DateTime(2026, 10, 5),
        type: ItemType.task,
      ),
      rule: RecurrenceRule.monthly,
      count: 4,
    );

    final series = store.recurrenceSeriesFor(store.items.first);
    await store.deleteRecurringOccurrence(
      series[2],
      scope: RecurringEditScope.thisAndFuture,
    );

    expect(store.items, hasLength(2));
    expect(store.trash, hasLength(2));
    expect(
      store.trash.every((entry) => entry.kind == TrashEntityKind.item),
      isTrue,
    );
    store.dispose();
  });
}
