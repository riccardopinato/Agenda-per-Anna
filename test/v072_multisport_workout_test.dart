import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

  test('multisport sessions calculate pace and speed without gym assumptions',
      () async {
    final store = AgendaStore();
    await store.load();

    final run = await store.addWorkoutSession(
      sport: WorkoutSport.running,
      date: DateTime(2026, 9, 28),
      title: 'Lungo',
      distanceKm: 15,
      durationSeconds: 3600,
    );
    final bike = await store.addWorkoutSession(
      sport: WorkoutSport.cycling,
      date: DateTime(2026, 9, 27),
      title: 'Giro bici',
      distanceKm: 50,
      durationSeconds: 7200,
    );

    expect(store.workoutPerformanceLabel(run), '4:00 /km');
    expect(store.workoutPerformanceLabel(bike), '25.0 km/h');
    expect(store.workoutHistory.map((session) => session.title),
        ['Lungo', 'Giro bici']);
    store.dispose();
  });

  test('workout plans parse structured rows and preserve free text', () async {
    final store = AgendaStore();
    await store.load();

    final parsed = store.parseWorkoutPlanText(
      'Panca 4x8 @ 60kg\n'
      'Squat | 5 | 5 | 80kg\n'
      'Corsa facile 30 min',
    );

    expect(parsed, hasLength(3));
    expect(parsed[0].name, 'Panca');
    expect(parsed[0].sets, 4);
    expect(parsed[0].reps, '8');
    expect(parsed[0].loadKg, 60);
    expect(parsed[1].sets, 5);
    expect(parsed[1].loadKg, 80);
    expect(parsed[2].name, 'Corsa facile 30 min');

    final plan = await store.addWorkoutPlan(
      name: 'Forza A',
      sport: WorkoutSport.gym,
      exercises: parsed,
    );
    final session = await store.addWorkoutSession(
      sport: plan.sport,
      date: DateTime(2026, 9, 28),
      plan: plan,
    );

    expect(session.planName, 'Forza A');
    expect(session.exercises, hasLength(3));
    store.dispose();
  });

  testWidgets('plan title edit preserves structured exercise values',
      (tester) async {
    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = AgendaStore();
    await tester.runAsync(store.load);
    final plan = WorkoutPlan(
      id: 'existing-plan',
      name: 'Strength',
      sport: WorkoutSport.gym,
      exercises: [
        const WorkoutExercise(
          id: 'exact-exercise',
          name: 'Squat',
          sets: 5,
          reps: '5',
          loadKg: 80.125,
          note: 'Pause at bottom',
        ),
        const WorkoutExercise(id: 'warmup', name: 'Warmup', reps: '10'),
      ],
      createdAt: DateTime(2026, 9, 28),
      updatedAt: DateTime(2026, 9, 28),
    );
    WorkoutPlan? result;
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      home: Scaffold(
        body: Builder(builder: (context) {
          return TextButton(
            onPressed: () async {
              result = await showWorkoutPlanEditor(context,
                  store: store, existing: plan);
            },
            child: const Text('Open plan'),
          );
        }),
      ),
    ));
    final save = find.byIcon(Icons.save_outlined);
    await tester.tap(find.text('Open plan'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'Strength revised');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(result!.name, 'Strength revised');
    expect(result!.exercises.map((v) => v.toJson()).toList(),
        plan.exercises.map((v) => v.toJson()).toList());

    result = null;
    await tester.tap(find.text('Open plan'));
    await tester.pumpAndSettle();
    final editor = find.byType(TextField).last;
    final originalText = tester.widget<TextField>(editor).controller!.text;
    await tester.enterText(editor, originalText.replaceFirst('Squat', 'Press'));
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(result, isNull);
    expect(editor, findsOneWidget);
    await tester.enterText(editor, '$originalText\nBench 3x8 @ 50kg');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(result!.exercises.take(2).map((v) => v.toJson()).toList(),
        plan.exercises.map((v) => v.toJson()).toList());
    expect(result!.exercises.last.name, 'Bench');
    expect(result!.exercises.last.sets, 3);
    expect(result!.exercises.last.loadKg, 50);
    await tester.pumpWidget(const SizedBox.shrink());
    store.dispose();
  });

  for (final scenario in ['multiline', 'overflow']) {
    testWidgets('plan editor rejects unsafe $scenario text change',
        (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = AgendaStore();
      await tester.runAsync(store.load);
      final exercises = scenario == 'multiline'
          ? [
              const WorkoutExercise(
                  id: 'multi', name: 'Squat', note: 'Pause\nThen press')
            ]
          : List.generate(
              80, (index) => WorkoutExercise(id: '$index', name: 'Exercise $index'));
      final plan = WorkoutPlan(
        id: 'plan',
        name: 'Strength',
        sport: WorkoutSport.gym,
        exercises: exercises,
        createdAt: DateTime(2026, 9, 28),
        updatedAt: DateTime(2026, 9, 28),
      );
      bool closed = false;
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        home: Scaffold(body: Builder(builder: (context) {
          return TextButton(
            onPressed: () async {
              await showWorkoutPlanEditor(context, store: store, existing: plan);
              closed = true;
            },
            child: const Text('Open plan'),
          );
        })),
      ));
      await tester.tap(find.text('Open plan'));
      await tester.pumpAndSettle();
      final editor = find.byType(TextField).last;
      final originalText = tester.widget<TextField>(editor).controller!.text;
      await tester.enterText(editor, 'Bench 3x8 @ 50kg\n$originalText');
      final save = find.byIcon(Icons.save_outlined);
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(closed, isFalse);
      expect(editor, findsOneWidget);
      await tester.enterText(editor, originalText);
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(closed, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      store.dispose();
    });
  }

  test('guarded plan save rejects stale plans and rolls back failed writes',
      () async {
    final store = AgendaStore();
    await store.load();
    await store.continueWithoutAccount();
    final original = await store.addWorkoutPlan(
        name: 'Plan', sport: WorkoutSport.gym);
    final guard = Cap0160TagEditGuard(store);
    expect(guard.isCurrent, isTrue);
    final newer = await store.saveWorkoutPlan(original.copyWith(name: 'Newer'));
    await expectLater(
      store.saveWorkoutPlan(original.copyWith(name: 'Stale'),
          guard: guard, expected: original),
      throwsStateError,
    );
    expect(store.workoutPlans.single.name, 'Newer');
    LocalStateStore.instance.failNextBatchForTesting();
    await expectLater(
      store.saveWorkoutPlan(newer.copyWith(name: 'Failed'),
          guard: guard, expected: newer),
      throwsStateError,
    );
    expect(store.workoutPlans.single.name, 'Newer');
    store.dispose();
    final restored = AgendaStore();
    await restored.load();
    expect(restored.workoutPlans.single.name, 'Newer');
    restored.dispose();
  });

  test('queued guarded plan save rejects a profile switch before snapshot',
      () async {
    final store = AgendaStore();
    await store.load();
    await store.activateCloudAccount('workout-queued-a');
    final original = await store.addWorkoutPlan(
        name: 'Plan A', sport: WorkoutSport.gym);
    final guard = Cap0160TagEditGuard(store);
    expect(guard.isCurrent, isTrue);
    final earlier = store.addShoppingItem('Unrelated');
    final edit = store.saveWorkoutPlan(original.copyWith(name: 'Stale'),
        guard: guard, expected: original);
    final rejected = expectLater(edit, throwsA(isA<Cap0160ScopeChanged>()));
    final switching = store.activateCloudAccount('workout-queued-b');
    await earlier;
    await rejected;
    await switching;
    expect(store.workoutPlans, isEmpty);
    await store.activateCloudAccount('workout-queued-a');
    expect(store.workoutPlans.single.name, 'Plan A');
    store.dispose();
  });

  test('workout sessions and plans persist across restart', () async {
    final first = AgendaStore();
    await first.load();
    final plan = await first.addWorkoutPlan(
      name: 'Preparazione 10 km',
      sport: WorkoutSport.running,
      exercises: first.parseWorkoutPlanText(
        'Riscaldamento 15 min\n6x1000m\nDefaticamento 10 min',
      ),
    );
    await first.addWorkoutSession(
      sport: WorkoutSport.running,
      date: DateTime(2026, 9, 28),
      title: 'Ripetute',
      distanceKm: 10.5,
      durationSeconds: 3150,
      effort: 8,
      note: 'Buone sensazioni',
      plan: plan,
    );
    first.dispose();

    final second = AgendaStore();
    await second.load();
    expect(second.workoutPlans.single.name, 'Preparazione 10 km');
    expect(second.workoutSessions.single.title, 'Ripetute');
    expect(second.workoutSessions.single.distanceKm, 10.5);
    expect(second.workoutSessions.single.effort, 8);
    expect(second.workoutSessions.single.planName, 'Preparazione 10 km');
    second.dispose();
  });

  test('workouts use existing Trash and restore losslessly', () async {
    final store = AgendaStore();
    await store.load();
    final plan = await store.addWorkoutPlan(
      name: 'Palestra A',
      sport: WorkoutSport.gym,
      exercises: store.parseWorkoutPlanText('Panca 4x8 @ 60kg'),
    );
    final session = await store.addWorkoutSession(
      sport: WorkoutSport.cycling,
      date: DateTime(2026, 9, 28),
      title: 'Bici',
      distanceKm: 50,
      durationSeconds: 7200,
    );

    expect(await store.moveWorkoutPlanToTrash(plan.id), isTrue);
    expect(await store.moveWorkoutSessionToTrash(session.id), isTrue);
    expect(store.workoutPlans, isEmpty);
    expect(store.workoutSessions, isEmpty);

    final sessionTrash = store.trash
        .firstWhere((entry) => entry.kind == TrashEntityKind.workoutSession);
    final planTrash = store.trash
        .firstWhere((entry) => entry.kind == TrashEntityKind.workoutPlan);

    expect(await store.restoreTrashEntry(sessionTrash.id), isTrue);
    expect(await store.restoreTrashEntry(planTrash.id), isTrue);
    expect(store.workoutSessions.single.distanceKm, 50);
    expect(store.workoutPlans.single.exercises.single.loadKg, 60);
    store.dispose();
  });

  test('workouts survive existing backup restore pipeline', () async {
    final source = AgendaStore();
    await source.load();
    await source.addWorkoutPlan(
      name: 'Nuoto',
      sport: WorkoutSport.swimming,
      exercises: source.parseWorkoutPlanText('Riscaldamento 400m\n8x100m'),
    );
    await source.addWorkoutSession(
      sport: WorkoutSport.swimming,
      date: DateTime(2026, 9, 28),
      title: 'Piscina',
      distanceKm: 2,
      durationSeconds: 2700,
    );
    final backup = await source.createBackupJson();
    source.dispose();

    await LocalStateStore.instance.resetForTesting();
    SharedPreferences.setMockInitialValues({});

    final restored = AgendaStore();
    await restored.load();
    await restored.restoreBackup(backup, merge: false);
    expect(restored.workoutPlans.single.name, 'Nuoto');
    expect(restored.workoutSessions.single.distanceKm, 2);
    restored.dispose();
  });

  test('workouts remain isolated across account profiles', () async {
    final store = AgendaStore();
    await store.load();

    await store.activateCloudAccount('workout-a');
    await store.addWorkoutSession(
      sport: WorkoutSport.running,
      date: DateTime(2026, 9, 28),
      title: 'Account A',
    );

    await store.activateCloudAccount('workout-b');
    expect(store.workoutSessions, isEmpty);
    expect(store.workoutPlans, isEmpty);
    await store.addWorkoutPlan(
      name: 'Account B',
      sport: WorkoutSport.gym,
    );

    await store.activateCloudAccount('workout-a');
    expect(store.workoutSessions.single.title, 'Account A');
    expect(store.workoutPlans, isEmpty);
    store.dispose();
  });

  test('v0.72 reuses private agenda_records and adds no workout backend table',
      () {
    final storeSource = File('lib/src/agenda_store.dart').readAsStringSync();
    final domainSource = File('lib/src/workout_domain.dart').readAsStringSync();
    final migrations = Directory('supabase/migrations')
        .listSync()
        .whereType<File>()
        .map((file) => file.readAsStringSync())
        .join('\n')
        .toLowerCase();

    expect(storeSource, contains("static const _workoutsKey = 'workouts_v1'"));
    expect(domainSource, contains("type: 'workout_session'"));
    expect(domainSource, contains("type: 'workout_plan'"));
    expect(migrations, isNot(contains('create table workout')));
    expect(migrations, isNot(contains('create table public.workout')));
  });

}
