import 'package:flutter_test/flutter_test.dart';

import 'package:de_nest/data/local/app_database.dart';
import 'package:de_nest/data/local/derived_totals.dart';

import 'support/synced_test_database.dart';

void main() {
  late AppDatabase db;
  setUp(() => db = openSyncedTestDatabase());
  tearDown(() => db.close());

  test('two devices each using a wash from one package: the synced usages win over the stored count', () async {
    await db.into(db.localPrepaidPackages).insert(LocalPrepaidPackagesCompanion.insert(
          id: 'pk', name: '10 washes', eligibleTiers: '', washCount: 10, price: 1, validityDays: 30, applicableScope: 'ANY_VEHICLE_OF_CUSTOMER'));
    // Each device decremented 10 -> 9 offline and uploaded "9".
    await db.into(db.localPrepaidPackagePurchases).insert(LocalPrepaidPackagePurchasesCompanion.insert(
          id: 'p1', packageId: 'pk', customerId: 'c1', expiresAt: DateTime(2030), remainingCount: 9));
    for (final device in ['a', 'b']) {
      await db.into(db.localPrepaidPackageUsage).insert(LocalPrepaidPackageUsageCompanion.insert(
            id: 'usage:$device', purchaseId: 'p1', washOrderId: 'w$device', vehicleId: 'v1', usedById: 'u', clientEntryId: device));
    }

    await rebuildDerivedTotals(db);

    final purchase = await db.select(db.localPrepaidPackagePurchases).getSingle();
    expect(purchase.remainingCount, 8);
  });

  test('wallet balances are rebuilt from the synced ledger', () async {
    for (final (id, amount) in [('l1', 10000), ('l2', -2500), ('l3', -2500)]) {
      await db.into(db.localPrepaidWalletLedger).insert(LocalPrepaidWalletLedgerCompanion.insert(
            id: id, customerId: 'c1', entryType: amount > 0 ? 'DEPOSIT' : 'DEBIT', amount: amount, balanceAfter: 0, createdById: 'u', clientEntryId: id));
    }
    // This device's cache only knew about its own debit.
    await db.into(db.localPrepaidWallets).insert(LocalPrepaidWalletsCompanion.insert(customerId: 'c1', balance: 7500, asOf: DateTime.now()));

    await rebuildDerivedTotals(db);

    expect((await db.select(db.localPrepaidWallets).getSingle()).balance, 5000);
  });

  test('nothing is rewritten (so nothing uploads) when the counts already agree', () async {
    await db.into(db.localPrepaidPackages).insert(LocalPrepaidPackagesCompanion.insert(
          id: 'pk', name: '10 washes', eligibleTiers: '', washCount: 10, price: 1, validityDays: 30, applicableScope: 'ANY_VEHICLE_OF_CUSTOMER'));
    await db.into(db.localPrepaidPackagePurchases).insert(LocalPrepaidPackagePurchasesCompanion.insert(
          id: 'p1', packageId: 'pk', customerId: 'c1', expiresAt: DateTime(2030), remainingCount: 10));
    final before = (await db.customSelect('SELECT COUNT(*) AS n FROM ps_crud').getSingle()).read<int>('n');

    await rebuildDerivedTotals(db);

    final after = (await db.customSelect('SELECT COUNT(*) AS n FROM ps_crud').getSingle()).read<int>('n');
    expect(after, before);
  });
}
