import 'dart:async';
import 'dart:io';

import 'package:agenda_per_anna/main.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a disable cannot be overtaken by an in-flight enabled schedule',
      () async {
    final queue = WeeklyReviewReminderQueue();
    final scheduleStarted = Completer<void>();
    final allowSchedule = Completer<void>();
    final operations = <String>[];
    final pending = <String>{};
    bool enabled = true;

    Future<void> reconcile() async {
      final currentEnabled = enabled;
      pending.clear();
      operations.add('cancel');
      if (!currentEnabled) return;
      scheduleStarted.complete();
      await allowSchedule.future;
      pending.add('wr:week:2026-12-28');
      operations.add('schedule');
    }

    final oldRun = queue.run(reconcile);
    await scheduleStarted.future;
    enabled = false;
    final disabledRun = queue.run(reconcile);
    // Let the newer request try to run while the old scheduling is blocked.
    await Future<void>.delayed(Duration.zero);
    expect(operations, ['cancel']);
    allowSchedule.complete();
    await oldRun;
    await disabledRun;
    expect(operations, ['cancel', 'schedule', 'cancel']);
    expect(pending, isEmpty);
  });

  test('queued turns observe current state and leave one stable ID', () async {
    final queue = WeeklyReviewReminderQueue();
    final entered = Completer<void>();
    final release = Completer<void>();
    final observed = <bool>[];
    final pending = <String>{};
    bool enabled = false;
    final blocking = queue.run(() async {
      entered.complete();
      await release.future;
    });
    await entered.future;

    Future<void> reconcile() async {
      observed.add(enabled);
      pending.clear();
      if (enabled) pending.add('wr:week:2026-12-28');
    }

    final first = queue.run(reconcile);
    enabled = true;
    final second = queue.run(reconcile);
    release.complete();
    await blocking;
    await first;
    await second;
    expect(observed, [true, true]);
    expect(pending, {'wr:week:2026-12-28'});
  });

  test('a failed turn reports the error and does not poison the tail', () async {
    final queue = WeeklyReviewReminderQueue();
    final failureGate = Completer<void>();
    final entered = Completer<void>();
    final first = queue.run(() async {
      entered.complete();
      await failureGate.future;
    });
    final failure = expectLater(first, throwsStateError);
    await entered.future;
    bool nextRan = false;
    final next = queue.run(() async {
      nextRan = true;
    });
    failureGate.completeError(StateError('simulated scheduler failure'));
    await failure;
    await next;
    expect(nextRan, isTrue);
  });

  test('canonical weekly reminder owner uses the queue before reading state', () {
    final source = File('lib/src/weekly_review.dart').readAsStringSync();
    final wrapper = source.indexOf('static Future<void> reconcile(AgendaStore store)');
    final queued = source.indexOf('await _queue.run(() => _reconcile(store));', wrapper);
    final read = source.indexOf('final prefs=store.preferences', queued);
    expect(wrapper, greaterThanOrEqualTo(0));
    expect(queued, greaterThan(wrapper));
    expect(read, greaterThan(queued));
    expect(source.substring(wrapper, queued), contains('if(kIsWeb)return;'));
    expect(source, contains('requestPermission:false'));
  });
}
