import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:de_nest/app/router.dart';
import 'package:de_nest/data/local/app_database.dart';
import 'package:de_nest/data/local/auth_repository.dart';
import 'package:de_nest/data/local/database_provider.dart';

void main() {
  testWidgets('a fresh install lands on login and the default owner signs into the dashboard', (tester) async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
        child: Consumer(builder: (context, ref, _) => MaterialApp.router(routerConfig: ref.watch(routerProvider))),
      ),
    );
    // bcrypt hashing of the seeded password runs for real here.
    await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 2)));
    await tester.pumpAndSettle();

    expect(find.widgetWithText(ElevatedButton, 'Sign in'), findsOneWidget);

    await tester.enterText(find.widgetWithText(TextField, 'Username'), defaultOwnerUsername);
    await tester.enterText(find.widgetWithText(TextField, 'Password'), defaultOwnerPassword);
    await tester.tap(find.widgetWithText(ElevatedButton, 'Sign in'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 2)));
    await tester.pumpAndSettle();

    expect(find.text('Dashboard'), findsOneWidget);

    // The 800px-wide test window is phone layout: navigation is in a drawer,
    // which must close itself once an item is tapped.
    final shell = tester.firstState<ScaffoldState>(find.byType(Scaffold));
    shell.openDrawer();
    await tester.pumpAndSettle();
    expect(shell.isDrawerOpen, isTrue);
    await tester.tap(find.text('Customers'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
    expect(shell.isDrawerOpen, isFalse);

    // The dashboard holds Drift .watch() stream subscriptions whose teardown
    // schedules a zero-duration timer; dispose the tree here and pump once
    // so flutter_test's post-test pending-timer check doesn't trip on it.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });
}
