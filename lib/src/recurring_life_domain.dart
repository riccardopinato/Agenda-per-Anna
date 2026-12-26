part of '../main.dart';

enum RecurringEditScope { single, thisAndFuture, wholeSeries }

DateTime recurrenceDateForRule(
  DateTime start,
  RecurrenceRule rule,
  int offset,
) {
  switch (rule) {
    case RecurrenceRule.none:
      return DateTime(start.year, start.month, start.day);
    case RecurrenceRule.daily:
      return addCivilDays(start, offset);
    case RecurrenceRule.weekly:
      return addCivilDays(start, 7 * offset);
    case RecurrenceRule.monthly:
      final target = DateTime(start.year, start.month + offset, 1);
      final lastDay = DateTime(target.year, target.month + 1, 0).day;
      return DateTime(
        target.year,
        target.month,
        start.day.clamp(1, lastDay).toInt(),
      );
    case RecurrenceRule.yearly:
      final year = start.year + offset;
      final lastDay = DateTime(year, start.month + 1, 0).day;
      return DateTime(
        year,
        start.month,
        start.day.clamp(1, lastDay).toInt(),
      );
  }
}

// Persistence is already committed before reminder reconciliation starts.
Future<void> reconcileCommittedRecurringReminders({
  required Iterable<AgendaItem> occurrences,
  required bool Function() isCurrent,
  required Future<void> Function(AgendaItem) synchronize,
}) async {
  for (final occurrence in occurrences) {
    if (!isCurrent()) return;
    try {
      await synchronize(occurrence);
    } catch (error) {
      debugPrint('Recurring reminder reconciliation unavailable: ${error.runtimeType}');
    }
  }
}

// Reuse the canonical queued mutation guard without imposing tag-editor-only
// entry or UI filter restrictions on existing agenda persistence callers.
class _RecurringAccountGuard extends Cap0160TagEditGuard {
  _RecurringAccountGuard(super.store);

  @override
  bool get isCurrent =>
      store.activeAccountId == accountId &&
      store.accountScopeEpoch == epoch &&
      !store._accountScopeTransitioning;
}

extension RecurringLifeAgendaStore on AgendaStore {
  List<AgendaItem> recurrenceSeriesFor(AgendaItem item) {
    final seriesId = item.recurrenceSeriesId;
    if (!item.isRecurring || seriesId == null) {
      return <AgendaItem>[item];
    }
    final result = items
        .where((entry) => entry.recurrenceSeriesId == seriesId)
        .toList()
      ..sort((a, b) => a.recurrenceIndex.compareTo(b.recurrenceIndex));
    return result;
  }

  Future<void> createRecurringSeries({
    required AgendaItem template,
    required RecurrenceRule rule,
    required int count,
  }) async {
    if (rule == RecurrenceRule.none || count <= 1) {
      await upsert(template.copyWith(clearRecurrence: true));
      return;
    }

    final safeCount = count.clamp(2, 60).toInt();
    final seriesId = template.recurrenceSeriesId ?? const Uuid().v4();

    final occurrences = <AgendaItem>[];
    for (var index = 0; index < safeCount; index++) {
      final occurrence = template.copyWith(
        date: recurrenceDateForRule(template.date, rule, index),
        recurrenceRule: rule,
        recurrenceSeriesId: seriesId,
        recurrenceIndex: index,
        recurrenceCount: safeCount,
        done: index == 0 ? template.done : false,
      );
      final withIdentity = index == 0
          ? occurrence
          : AgendaItem(
              id: const Uuid().v4(),
              title: occurrence.title,
              note: occurrence.note,
              date: occurrence.date,
              type: occurrence.type,
              category: occurrence.category,
              reminderMinutesBefore: occurrence.reminderMinutesBefore,
              secondaryReminderMinutesBefore:
                  occurrence.secondaryReminderMinutesBefore,
              start: occurrence.start,
              end: occurrence.end,
              done: false,
              pinned: occurrence.pinned,
              recurrenceRule: occurrence.recurrenceRule,
              recurrenceSeriesId: occurrence.recurrenceSeriesId,
              recurrenceIndex: occurrence.recurrenceIndex,
              recurrenceCount: occurrence.recurrenceCount,
            );
      occurrences.add(withIdentity);
    }

    await _persistRecurringBatch(occurrences);
  }

  /// Materialized creation and scoped updates share the canonical batch
  /// transaction. A later per-item failure cannot leave a split series.
  Future<void> _persistRecurringBatch(List<AgendaItem> occurrences) async {
    if (occurrences.isEmpty) return;
    if (_accountScopeTransitioning ||
        _unreadableStorageKeys.contains(AgendaStore._itemsKey)) {
      throw StateError('recurring_agenda_storage_unavailable');
    }
    final guard = _RecurringAccountGuard(this);
    bool sameScope() => guard.isCurrent;
    final previous = <String, AgendaItem?>{};
    for (final occurrence in occurrences) {
      final index = items.indexWhere((item) => item.id == occurrence.id);
      previous[occurrence.id] = index < 0 ? null : items[index];
      if (index < 0) {
        items.add(occurrence);
      } else {
        items[index] = occurrence;
      }
    }
    _invalidateDayIndex();
    void rollbackProjection() {
      // Match the canonical single-item rollback: preserve newer edits.
      // Scope rejection invokes this before releasing the mutation queue.
      var changed = false;
      for (final occurrence in occurrences) {
        final index = items.indexWhere((item) => item.id == occurrence.id);
        if (index < 0 || !identical(items[index], occurrence)) continue;
        final prior = previous[occurrence.id];
        if (prior == null) {
          items.removeAt(index);
        } else {
          items[index] = prior;
        }
        changed = true;
      }
      if (changed) {
        _invalidateDayIndex();
        if (sameScope()) _notifyAgendaChanged();
      }
    }

    try {
      await _persistEntityMutations([
        for (final occurrence in occurrences)
          (
            type: 'item',
            id: occurrence.id,
            payload: occurrence.toJson(),
            deleted: false,
          ),
      ], scopeGuard: guard, onScopeRejected: rollbackProjection);
    } catch (_) {
      rollbackProjection();
      rethrow;
    }
    // A provider or local reminder bookkeeping failure must not make
    // a committed series appear unsaved and invite a duplicate retry.
    await reconcileCommittedRecurringReminders(
      occurrences: occurrences,
      isCurrent: sameScope,
      synchronize: (item) => _syncReminders(item),
    );
    if (sameScope()) _notifyAgendaChanged();
  }

  Future<void> updateRecurringOccurrence(
    AgendaItem edited, {
    RecurringEditScope scope = RecurringEditScope.single,
  }) async {
    if (!edited.isRecurring) {
      await upsert(edited);
      return;
    }

    final series = recurrenceSeriesFor(edited);
    if (series.length <= 1) {
      await upsert(edited.copyWith(clearRecurrence: true));
      return;
    }

    AgendaItem? current;
    for (final entry in series) {
      if (entry.id == edited.id) {
        current = entry;
        break;
      }
    }
    final selected = current ?? edited;

    if (scope == RecurringEditScope.single) {
      await upsert(edited.copyWith(clearRecurrence: true));
      return;
    }

    final targets = scope == RecurringEditScope.wholeSeries
        ? series
        : series
            .where(
              (entry) => entry.recurrenceIndex >= selected.recurrenceIndex,
            )
            .toList();

    final baseIndex = scope == RecurringEditScope.wholeSeries
        ? series.first.recurrenceIndex
        : selected.recurrenceIndex;
    // Agenda dates are civil days, not elapsed 24-hour durations.
    final selectedDay = DateTime.utc(
      selected.date.year,
      selected.date.month,
      selected.date.day,
    );
    final editedDay = DateTime.utc(
      edited.date.year,
      edited.date.month,
      edited.date.day,
    );
    final scheduleChanged = editedDay != selectedDay ||
        edited.recurrenceRule != selected.recurrenceRule;
    final baseDate = scope == RecurringEditScope.wholeSeries
        ? addCivilDays(
            series.first.date,
            editedDay.difference(selectedDay).inDays,
          )
        : edited.date;

    final occurrences = <AgendaItem>[];
    for (final target in targets) {
      final relativeIndex = target.recurrenceIndex - baseIndex;
      // A metadata-only edit must not re-anchor materialized occurrences
      // (e.g. Jan 31 -> Feb 28 -> Mar 31) or undo a prior scoped move.
      final targetDate = scheduleChanged
          ? recurrenceDateForRule(
              baseDate,
              edited.recurrenceRule,
              relativeIndex,
            )
          : target.date;
      occurrences.add(
        target.copyWith(
          title: edited.title,
          note: edited.note,
          date: targetDate,
          type: edited.type,
          category: edited.category,
          reminderMinutesBefore: edited.reminderMinutesBefore,
          secondaryReminderMinutesBefore:
              edited.secondaryReminderMinutesBefore,
          start: edited.start,
          end: edited.end,
          clearTime: edited.start == null,
          clearReminder: edited.reminderMinutesBefore == null,
          clearSecondaryReminder:
              edited.secondaryReminderMinutesBefore == null,
          pinned: edited.pinned,
        ),
      );
    }
    await _persistRecurringBatch(occurrences);
  }

  Future<void> deleteRecurringOccurrence(
    AgendaItem item, {
    RecurringEditScope scope = RecurringEditScope.single,
  }) async {
    if (!item.isRecurring || scope == RecurringEditScope.single) {
      await deleteItem(item.id);
      return;
    }

    final series = recurrenceSeriesFor(item);
    final targets = scope == RecurringEditScope.wholeSeries
        ? series
        : series
            .where(
              (entry) => entry.recurrenceIndex >= item.recurrenceIndex,
            )
            .toList();

    for (final target in targets.reversed) {
      await deleteItem(target.id);
    }
  }
}
