import 'package:agenda_per_anna/local_state_store.dart';
import 'package:agenda_per_anna/main.dart';
import 'package:agenda_per_anna/media_asset_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AgendaStore store;
  late AgendaItem existing;
  setUp(() async {
    await LocalStateStore.instance.resetForTesting();
    await MediaAssetStore.instance.resetForTesting();
    SharedPreferences.setMockInitialValues({});
    // Bootstrap the store and its mutation tail outside Flutter FakeAsync,
    // just as together_detail_account_epoch_test.dart does for profile switches.
    store = AgendaStore();
    await store.load();
    await store.continueWithoutAccount();
    await store.createRecurringSeries(
      template: AgendaItem(
        id: 'same-id',
        title: 'Guest monthly',
        note: '',
        date: DateTime(2027, 1, 31),
        type: ItemType.task,
      ),
      rule: RecurrenceRule.monthly,
      count: 3,
    );
    existing = store.items.first;
    expect(existing.isRecurring, isTrue);
    expect(store.items, hasLength(3));
  });

  tearDown(() async {
    store.dispose();
    await LocalStateStore.instance.resetForTesting();
    await MediaAssetStore.instance.resetForTesting();
  });

  for (final returnToOriginal in [false, true]) {
    testWidgets(
      'stale recurring editor cannot delete after profile switch '
      '(return to original: $returnToOriginal)',
      (tester) async {
        await tester.pumpWidget(MaterialApp(
          locale: const Locale('en'),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  await openItemEditor(
                    context,
                    store,
                    existing.date,
                    existing: existing,
                  );
                },
                child: const Text('Open editor'),
              ),
            ),
          ),
        ));
        await tester.tap(find.text('Open editor'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        final delete = find.byKey(const ValueKey('agenda-editor-delete'));
        expect(delete, findsOneWidget);

        await tester.runAsync(() async {
          await store.activateCloudAccount('different-owner');
          // A separately imported profile can have the same item identity.
          await store.upsert(existing.copyWith(title: 'Other profile'));
          if (returnToOriginal) await store.activateCloudAccount(null);
        });
        await tester.pump();
        final before = store.items.map((item) => item.toJson()).toList();
        expect(before, isNotEmpty);
        expect(store.trash, isEmpty);
        await tester.ensureVisible(delete);
        await tester.pump();
        await tester.tap(delete);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(store.items.map((item) => item.toJson()).toList(), before);
        expect(store.trash, isEmpty);
        // A stale private editor closes and shows the scope-change warning.
        expect(delete, findsNothing);
        expect(
          find.text(const AnnaStrings('en').v100ShareScopeChanged),
          findsOneWidget,
        );

        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
      timeout: const Timeout(Duration(seconds: 100)),
    );
  }
}
